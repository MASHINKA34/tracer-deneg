import 'dart:async';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:shared/logging.dart';
import 'package:shared/shared.dart' show consentVersion;
import 'package:shelf/shelf_io.dart' as shelf_io;

import 'admin/admin_panel.dart';
import 'auth/auth_service.dart';
import 'auth/password_hasher.dart';
import 'auth/tokens.dart';
import 'budgets/budget_service.dart';
import 'config/config.dart';
import 'config/dotenv.dart';
import 'config/whats_new_file.dart';
import 'db/database.dart';
import 'db/migrator.dart';
import 'http/app_version.dart';
import 'http/router.dart';
import 'jobs/daily_job_list.dart';
import 'jobs/daily_jobs.dart';
import 'limits/request_limits.dart';
import 'version.dart';
import 'web/consent_page.dart';
import 'web/privacy_page.dart';
import 'web/web_page.dart';
import 'ws/ws_hub.dart';
import 'ws/ws_protocol.dart';

final _log = Logger('server');

/// Запущенный сервер: HTTP и пул БД. [shutdown] закрывает всё по порядку.
class RunningServer {
  RunningServer._(this.http, this.db, this.ws, this.jobs);

  final HttpServer http;
  final Database db;
  final WsHub ws;
  final DailyJobs jobs;

  int get port => http.port;

  /// Корректная остановка: HTTP (ждём активные запросы до 10 с) → пул БД.
  Future<void> shutdown(String reason) async {
    final total = Stopwatch()..start();
    _log.info('shutting down: $reason');

    await ws.closeAll(reason);

    final httpSw = Stopwatch()..start();
    final active = http.connectionsInfo().active;
    _log.info('closing HTTP server (active connections=$active)');
    try {
      await http.close().timeout(const Duration(seconds: 10));
    } on TimeoutException {
      _log.warning(
        'HTTP server close timed out after 10s '
        '(active connections=${http.connectionsInfo().active}), forcing',
      );
      await http.close(force: true);
    }
    _log.info('HTTP server closed in ${httpSw.elapsedMilliseconds}ms');

    await jobs.stop(reason);

    final dbSw = Stopwatch()..start();
    _log.info('closing Postgres pool');
    await db.close();
    _log.info('Postgres pool closed in ${dbSw.elapsedMilliseconds}ms');

    _log.info('shutdown complete in ${total.elapsedMilliseconds}ms');
  }
}

/// Подключается к базе и начинает слушать порт. Ошибка любого шага
/// пишется в лог и пробрасывается (уже открытое закрывается).
Future<RunningServer> startServer(
  ServerConfig config, {
  int dbConnectAttempts = 5,
  List<Duration>? dbRetryDelays,
}) async {
  final policyFile = config.privacyPolicyFile;
  final publication = policyFile == null
      ? null
      : PublishedPrivacyPolicy.load(policyFile);
  final db = dbRetryDelays == null
      ? await Database.connect(config.database, attempts: dbConnectAttempts)
      : await Database.connect(
          config.database,
          attempts: dbConnectAttempts,
          delays: dbRetryDelays,
        );

  try {
    await Migrator(db, directory: Directory(config.migrationsDir)).run();
  } catch (e) {
    _log.severe('migrations failed → HTTP server not started');
    await db.close(reason: 'migrations failed');
    rethrow;
  }

  final hasher = PasswordHasher();
  final auth = AuthService(
    db: db,
    hasher: hasher,
    accessTokens: AccessTokens(config.jwtSecret),
  );
  _log.info('auth: warming up argon2id ${hasher.params.phc}');
  final Duration warmUp;
  try {
    warmUp = await hasher.warmUp();
  } catch (e, st) {
    _log.severe(
      'auth: argon2id warm-up failed ${hasher.params.phc}: ${describeError(e)}',
      e,
      st,
    );
    await db.close(reason: 'auth warm-up failed');
    rethrow;
  }
  _log.info(
    'auth ready: argon2id ${hasher.params.phc} hash in '
    '${warmUp.inMilliseconds}ms maxConcurrent=${hasher.maxConcurrent} '
    'access=${accessTokenTtl.inMinutes}m refresh=${refreshTokenTtl.inDays}d',
  );

  final limits = RequestLimits(trustedProxies: config.trustedProxies);
  _log.info('limits ready ${formatContext(limits.toLogContext())}');
  _log.info(
    'invites ready codeHash=hmac-sha256 ttl=${inviteTtl.inHours}h '
    'secret=${maskToken(config.inviteCodeSecret)}',
  );

  final ws = WsHub(db: db);
  _log.info(
    'realtime ready path=$wsPath '
    'clientPing=${wsClientPingInterval.inSeconds}s '
    'idleTimeout=${wsIdleTimeout.inSeconds}s '
    'closeCodes=${WsClose.values.map((c) => '${c.reason}:${c.code}').join(',')}',
  );

  final privacy = PrivacySettings(
    contact: config.privacyContact,
    operator: config.privacyOperator,
    storageLocation: config.privacyStorageLocation,
    logsRetention: config.privacyLogsRetention,
    backupRetention: config.privacyBackupRetention,
    transport: config.privacyTransport,
  );
  _log.info(
    'web pages ready paths=$privacyPath,$deleteAccountPath '
    '${formatContext(privacy.toLogContext())}',
  );
  String presence(String? value) => value == null ? 'missing' : 'set';
  String fallback(String? value) => value == null ? 'default' : 'set';
  _log.info(
    'privacy page version=${publication?.version ?? privacyVersion} '
    'date=${publication?.date ?? privacyDate} '
    'operator=${presence(privacy.operator)} '
    'contact=${presence(privacy.contact)} '
    'storage=${presence(privacy.storageLocation)} '
    'logsRetention=${fallback(privacy.logsRetention)} '
    'backupRetention=${fallback(privacy.backupRetention)} '
    'transport=${fallback(privacy.transport)}',
  );
  _log.info(
    'consent page path=$consentPath version=$consentVersion '
    'date=$consentDate operator=${presence(privacy.operator)} '
    'contact=${presence(privacy.contact)}',
  );
  for (final (name, value, pages, shown) in [
    (
      'PRIVACY_CONTACT',
      privacy.contact,
      '$privacyPath and $deleteAccountPath show',
      '«$notSpecified»',
    ),
    (
      'PRIVACY_OPERATOR',
      privacy.operator,
      '$privacyPath shows',
      '«$notSpecified»',
    ),
    (
      'PRIVACY_STORAGE_LOCATION',
      privacy.storageLocation,
      '$privacyPath shows',
      '«$notSpecifiedPlace»',
    ),
    (
      'PRIVACY_LOGS_RETENTION',
      privacy.logsRetention,
      '$privacyPath shows',
      'default «$defaultLogsRetention»',
    ),
    (
      'PRIVACY_BACKUP_RETENTION',
      privacy.backupRetention,
      '$privacyPath shows',
      'default «$defaultBackupRetention»',
    ),
    (
      'PRIVACY_TRANSPORT',
      privacy.transport,
      '$privacyPath shows',
      'default «$defaultTransport»',
    ),
  ]) {
    if (value != null) continue;
    _log.warning(
      '$name is empty → $pages $shown; '
      'set it in .env on the server before deploy',
    );
  }

  logAppVersionConfig(config.appVersion);
  await prepareAdmin(db, config.admin);

  final sw = Stopwatch()..start();
  _log.info('starting HTTP server on ${config.host}:${config.port}');
  try {
    final http = await shelf_io.serve(
      buildHandler(
        db: db,
        auth: auth,
        inviteCodeSecret: config.inviteCodeSecret,
        limits: limits,
        notifier: ws,
        ws: ws,
        privacy: privacy,
        publishedPrivacyPolicy: publication,
        appVersion: config.appVersion,
        admin: config.admin,
      ),
      config.host,
      config.port,
    );
    _log.info(
      'HTTP server listening on ${http.address.address}:${http.port} '
      'in ${sw.elapsedMilliseconds}ms',
    );
    final jobs = DailyJobs(dailyJobList(db));
    jobs.start();
    return RunningServer._(http, db, ws, jobs);
  } catch (e, st) {
    _log.severe(
      'HTTP server failed to bind ${config.host}:${config.port}: '
      '${describeError(e)}',
      e,
      st,
    );
    await db.close(reason: 'HTTP bind failed');
    rethrow;
  }
}

/// Весь жизненный цикл процесса: конфиг → старт → ждём сигнал → остановка.
/// Возвращает код выхода. [stopSignal] по умолчанию — SIGINT/SIGTERM.
///
/// [environment] — переменные окружения, [envFile] — `.env` (если есть;
/// переменные окружения важнее), [setLogLevel] применяет `LOG_LEVEL`.
Future<int> runServerProcess({
  required Map<String, String> environment,
  File? envFile,
  required void Function(Level level) setLogLevel,
  Future<String>? stopSignal,
}) async {
  final total = Stopwatch()..start();
  _log.info(
    'milionchik server $serverVersion starting '
    'dart=${Platform.version.split(' ').first} '
    'os=${Platform.operatingSystem} pid=$pid',
  );

  // Шаг 1: конфиг.
  final ServerConfig loaded;
  try {
    final dotEnv = _readEnvFile(envFile);
    loaded = ServerConfig.load(environment: environment, dotEnv: dotEnv);
    final fromEnv = dotEnv.keys.where(environment.containsKey).toList();
    _log.info(
      'config loaded ${formatContext(loaded.toLogContext())}'
      '${fromEnv.isEmpty ? '' : ' overriddenByEnv=${fromEnv.join(',')}'}',
    );
  } on ConfigException catch (e) {
    _log.severe('config invalid: ${e.problems.join('; ')}');
    return 1;
  } catch (e, st) {
    _log.severe('config load failed: ${describeError(e)}', e, st);
    return 1;
  }
  setLogLevel(loaded.logLevel);

  final ServerConfig config;
  try {
    config = loaded.withAppVersion(loadWhatsNewFile(loaded.appVersion));
  } on WhatsNewFileException catch (e) {
    _log.severe(
      'config invalid: APP_WHATS_NEW_FILE ${e.path}: ${e.problems.join('; ')}',
    );
    return 1;
  } catch (e, st) {
    _log.severe(
      'whats new file load failed '
      'path=${loaded.appVersion.whatsNewFile}: ${describeError(e)}',
      e,
      st,
    );
    return 1;
  }

  // Шаг 2–3: база и HTTP.
  final RunningServer server;
  try {
    server = await startServer(config);
  } catch (e) {
    // Подробности (тип, стек) уже в логе шага, который упал.
    _log.severe(
      'server start failed after ${total.elapsedMilliseconds}ms → exit 1',
    );
    return 1;
  }
  _log.info(
    'server started in ${total.elapsedMilliseconds}ms '
    'url=http://${config.host}:${server.port}/api/v1/health',
  );

  // Шаг 4: ждём сигнал и останавливаемся.
  final signal = await (stopSignal ?? waitForShutdownSignal());
  try {
    await server.shutdown('received $signal');
    return 0;
  } catch (e, st) {
    _log.severe('shutdown failed: ${describeError(e)}', e, st);
    return 1;
  }
}

/// Первый SIGINT (Ctrl+C) или SIGTERM (docker stop) → имя сигнала.
/// Повторный сигнал во время остановки — немедленный выход с кодом 130.
/// SIGTERM на Windows Dart не поддерживает — там только SIGINT.
Future<String> waitForShutdownSignal() {
  final completer = Completer<String>();
  void onSignal(ProcessSignal signal) {
    if (!completer.isCompleted) {
      completer.complete(signal.toString());
      return;
    }
    _log.warning('second $signal during shutdown → forcing exit 130');
    unawaited(stdout.flush().whenComplete(() => exit(130)));
  }

  ProcessSignal.sigint.watch().listen(onSignal);
  if (!Platform.isWindows) ProcessSignal.sigterm.watch().listen(onSignal);
  _log.fine('waiting for ${Platform.isWindows ? 'SIGINT' : 'SIGINT/SIGTERM'}');
  return completer.future;
}

Map<String, String> _readEnvFile(File? file) {
  if (file == null) return const {};
  if (!file.existsSync()) {
    _log.info(
      'env file ${file.absolute.path} not found → using environment only',
    );
    return const {};
  }
  final parsed = parseDotEnv(file.readAsStringSync());
  for (final warning in parsed.warnings) {
    _log.warning('env file ${file.absolute.path}: $warning (line skipped)');
  }
  _log.info(
    'env file ${file.absolute.path} read: ${parsed.values.length} keys '
    '(${parsed.values.keys.join(',')})',
  );
  return parsed.values;
}
