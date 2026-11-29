import 'dart:io';

import 'package:test/test.dart';

String _read(String path) => File('../deploy/$path').readAsStringSync();

Map<String, List<String>> _blocks(String text, String parent) {
  final lines = text.replaceAll('\r\n', '\n').split('\n');
  final start = lines.indexOf('$parent:');
  if (start < 0) return const {};
  final blocks = <String, List<String>>{};
  String? current;
  for (final line in lines.skip(start + 1)) {
    if (line.isNotEmpty && !line.startsWith(' ')) break;
    final header = RegExp(r'^  ([A-Za-z0-9_-]+):\s*$').firstMatch(line);
    if (header != null) {
      current = header.group(1);
      blocks[current!] = [];
    } else if (current != null && line.trim().isNotEmpty) {
      blocks[current]!.add(line);
    }
  }
  return blocks;
}

List<String> _list(List<String> block, String key) {
  final start = block.indexOf('    $key:');
  if (start < 0) return const [];
  final items = <String>[];
  for (final line in block.skip(start + 1)) {
    if (!line.startsWith('      ')) break;
    items.add(line.trim());
  }
  return items;
}

Set<String> _environmentKeys(List<String> service) => {
  for (final line in _list(service, 'environment'))
    if (RegExp(r'^([A-Z_]+):').firstMatch(line) case final match?)
      match.group(1)!,
};

String? _environmentValue(List<String> service, String key) {
  for (final line in _list(service, 'environment')) {
    if (line.startsWith('$key:')) return line.substring(key.length + 1).trim();
  }
  return null;
}

String? _subnet(List<String> network) {
  for (final line in network) {
    final match = RegExp(r'^\s+- subnet: (\S+)$').firstMatch(line);
    if (match != null) return match.group(1);
  }
  return null;
}

void main() {
  final home = _read('docker-compose.home.yml');
  final services = _blocks(home, 'services');
  final networks = _blocks(home, 'networks');

  group('deploy/docker-compose.home.yml', () {
    test('тот же проект milionchik и тот же том базы, что в '
        'docker-compose.yml: backup.sh и restore.sh находят базу', () {
      final main = _read('docker-compose.yml');
      expect(
        RegExp(r'^name: (\S+)$', multiLine: true).firstMatch(home)?.group(1),
        RegExp(r'^name: (\S+)$', multiLine: true).firstMatch(main)?.group(1),
      );
      expect(_list(services['db']!, 'volumes'), [
        '- pgdata:/var/lib/postgresql',
      ]);
      expect(_list(_blocks(main, 'services')['db']!, 'volumes'), [
        '- pgdata:/var/lib/postgresql',
      ]);
    });

    test('только база и сервер, без Caddy: TLS даёт Tailscale Funnel', () {
      expect(services.keys.toSet(), {'db', 'server'});
      expect(home, isNot(contains('caddy')));
      expect(home, isNot(contains('DOMAIN')));
    });

    test('каждая настройка из .env.example, кроме DOMAIN, доходит до '
        'контейнеров', () {
      final names = RegExp(r'^([A-Z_]+)=', multiLine: true)
          .allMatches(_read('.env.example'))
          .map((m) => m.group(1)!)
          .where((name) => name != 'DOMAIN')
          .toList();
      expect(names, isNotEmpty);
      for (final name in names) {
        expect(home, contains('\${$name'), reason: name);
      }
    });

    test('серверу передаётся всё, что передаёт docker-compose.yml, плюс '
        'пять APP_*', () {
      final mainServer = _blocks(_read('docker-compose.yml'), 'services')['server']!;
      final homeKeys = _environmentKeys(services['server']!);
      expect(homeKeys, containsAll(_environmentKeys(mainServer)));
      expect(
        homeKeys,
        containsAll([
          'APP_LATEST_VERSION_CODE',
          'APP_LATEST_VERSION_NAME',
          'APP_MIN_VERSION_CODE',
          'APP_DOWNLOAD_URL',
          'APP_RELEASE_NOTES',
        ]),
      );
      for (final key in homeKeys.where((k) => k.startsWith('APP_'))) {
        expect(
          _environmentValue(services['server']!, key),
          '\${$key:-}',
          reason: key,
        );
      }
    });

    test('cookie админки остаётся Secure: ADMIN_COOKIE_SECURE не задан', () {
      expect(home, isNot(contains('ADMIN_COOKIE_SECURE')));
    });

    test('порт открыт только на 127.0.0.1 и только у сервера', () {
      expect(_list(services['db']!, 'ports'), isEmpty);
      final ports = _list(services['server']!, 'ports');
      expect(ports, isNotEmpty);
      for (final port in ports) {
        expect(port, matches(RegExp(r'^- "127\.0\.0\.1:\d+:8080"$')));
      }
    });

    test('TRUSTED_PROXIES - подсеть сети edge, через которую приходят '
        'запросы с 127.0.0.1; база - только во внутренней сети', () {
      expect(_list(services['server']!, 'networks'), [
        '- backend',
        '- edge',
      ]);
      expect(_list(services['db']!, 'networks'), ['- backend']);
      expect(networks['backend'], contains('    internal: true'));
      expect(networks['edge'], isNot(contains('    internal: true')));
      final edge = _subnet(networks['edge']!);
      expect(edge, isNotNull);
      expect(_environmentValue(services['server']!, 'TRUSTED_PROXIES'), edge);
      expect(_subnet(networks['backend']!), isNot(edge));
    });

    test('часовой пояс сервера - Москва строкой POSIX (образ без tzdata)', () {
      expect(_environmentValue(services['server']!, 'TZ'), 'MSK-3');
    });

    test('логи обоих контейнеров - json-file 10 МБ × 5, как в '
        'docker-compose.yml', () {
      expect(home, contains('max-size: "10m"'));
      expect(home, contains('max-file: "5"'));
      for (final service in ['db', 'server']) {
        expect(
          services[service],
          contains('    logging: *logging'),
          reason: service,
        );
      }
    });
  });

  group('deploy/home', () {
    test('порт задачи автозапуска совпадает с портом в compose', () {
      final port = RegExp(r'"127\.0\.0\.1:(\d+):8080"')
          .firstMatch(home)!
          .group(1);
      final keeper = _read('home/milionchik-host.ps1');
      expect(keeper, contains('[int]\$Port = $port,'));
      expect(keeper, contains('/deploy/docker-compose.home.yml'));
    });

    test('копии на диске Windows живут столько же, сколько бэкапы '
        '(KEEP_DAYS)', () {
      final keep = RegExp(r'^KEEP_DAYS=(\d+)$', multiLine: true);
      expect(
        keep.firstMatch(_read('home/backup-home.sh'))?.group(1),
        keep.firstMatch(_read('backup.sh'))?.group(1),
      );
    });

    test('таймер бэкапа - каждый день в 03:30, служба запускает '
        'backup-home.sh из /opt/milionchik', () {
      expect(
        _read('home/milionchik-backup.timer'),
        contains('OnCalendar=*-*-* 03:30:00'),
      );
      final service = _read('home/milionchik-backup.service');
      expect(
        service,
        contains('ExecStart=/opt/milionchik/deploy/home/backup-home.sh'),
      );
      expect(service, contains('SyslogIdentifier=milionchik-backup'));
      expect(File('../deploy/home/backup-home.sh').existsSync(), isTrue);
    });
  });
}
