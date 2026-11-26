import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/data/db/app_database.dart';
import 'package:milionchik/data/repositories/prefs_repository.dart';
import 'package:milionchik/features/auth/consent_state.dart';

import '../../data/api/fake_api_adapter.dart';

const _record = ConsentRecord(userId: 'user-c1', version: '1', sent: false);

void main() {
  group('запись согласия на телефоне', () {
    test('JSON туда и обратно без потерь', () {
      for (final record in [_record, _record.withSent(true)]) {
        expect(decodeConsentRecord(encodeConsentRecord(record)), record);
      }
      expect(
        encodeConsentRecord(_record),
        '{"userId":"user-c1","version":"1","sent":false}',
      );
    });

    test('не JSON или без полей - FormatException', () {
      for (final text in ['', '{', '[]', '{"userId":"u","version":"1"}']) {
        expect(
          () => decodeConsentRecord(text),
          throwsFormatException,
          reason: text,
        );
      }
    });
  });

  group('экран согласия нужен', () {
    test('известно, что этот аккаунт ничего не принимал или принимал старую '
        'версию', () {
      expect(const ConsentStatus.of('u', null).pendingFor('u'), isTrue);
      expect(
        const ConsentStatus.of(
          'u',
          ConsentRecord(userId: 'u', version: '0', sent: true),
        ).pendingFor('u'),
        isTrue,
      );
    });

    test('новая версия согласия: принятая прежняя (даже отправленная) снова '
        'требует экран', () {
      const accepted = ConsentStatus.of(
        'u',
        ConsentRecord(userId: 'u', version: '1', sent: true),
      );
      expect(accepted.pendingFor('u'), isFalse);
      expect(accepted.pendingFor('u', current: '2'), isTrue);
      expect(
        const ConsentStatus.of(
          'u',
          ConsentRecord(userId: 'u', version: '2', sent: false),
        ).pendingFor('u', current: '2'),
        isFalse,
      );
    });

    test('не нужен: текущая или новее (в том числе не отправленная), '
        'неизвестно, другой аккаунт', () {
      expect(
        const ConsentStatus.of(
          'u',
          ConsentRecord(userId: 'u', version: '1', sent: false),
        ).pendingFor('u'),
        isFalse,
      );
      expect(
        const ConsentStatus.of(
          'u',
          ConsentRecord(userId: 'u', version: '2', sent: true),
        ).pendingFor('u'),
        isFalse,
      );
      expect(const ConsentStatus.unknown().pendingFor('u'), isFalse);
      expect(const ConsentStatus.of('other', null).pendingFor('u'), isFalse);
    });
  });

  group('чтение при старте', () {
    late LogCapture logs;
    late AppDatabase db;

    setUp(() {
      logs = LogCapture();
      db = AppDatabase.memory();
    });

    tearDown(() async {
      await logs.dispose();
      await db.close();
    });

    Future<void> store(String text) =>
        DriftPrefsRepository(db).setString(PrefKeys.consent, text);

    test('без сессии - неизвестно', () async {
      expect(
        await loadConsent(DriftPrefsRepository(db), userId: null),
        const ConsentStatus.unknown(),
      );
    });

    test('записи нет (обновились с 1.0.1) - известно, что не принято, info '
        'про экран согласия', () async {
      final status = await loadConsent(DriftPrefsRepository(db), userId: 'u');

      expect(status, const ConsentStatus.of('u', null));
      expect(status.pendingFor('u'), isTrue);
      expect(
        logs.linesOf('auth', Level.INFO).single,
        matches(
          r'INFO  \[auth\] consent not accepted on this phone userId=u '
          r'current=1 \(read in \d+ms\) → consent screen until accepted or '
          r'GET /me says so$',
        ),
      );
    });

    test('принятая и не отправленная - экрана нет, info про отправку после '
        'синхронизации', () async {
      await store(
        encodeConsentRecord(
          const ConsentRecord(userId: 'u', version: '1', sent: false),
        ),
      );

      final status = await loadConsent(DriftPrefsRepository(db), userId: 'u');

      expect(
        status,
        const ConsentStatus.of(
          'u',
          ConsentRecord(userId: 'u', version: '1', sent: false),
        ),
      );
      expect(status.pendingFor('u'), isFalse);
      expect(
        logs.linesOf('auth', Level.INFO).single,
        contains('→ POST /me/consent after the startup sync'),
      );
    });

    test(
      'запись другого аккаунта или испорченная - как не принято, warn',
      () async {
        await store(
          encodeConsentRecord(
            const ConsentRecord(userId: 'other', version: '1', sent: true),
          ),
        );
        expect(
          await loadConsent(DriftPrefsRepository(db), userId: 'u'),
          const ConsentStatus.of('u', null),
        );

        await store('{"userId":');
        expect(
          await loadConsent(DriftPrefsRepository(db), userId: 'u'),
          const ConsentStatus.of('u', null),
        );
        expect(logs.linesOf('auth', Level.WARNING), [
          endsWith(
            'consent record ignored: saved for userId=other, session userId=u '
            '→ treated as not accepted',
          ),
          contains('consent record ignored: key=consent is not valid'),
        ]);
      },
    );

    test('принятая версия не закрывает текущую - экран для новой', () async {
      await store(
        encodeConsentRecord(
          const ConsentRecord(userId: 'u', version: '0', sent: true),
        ),
      );

      final status = await loadConsent(DriftPrefsRepository(db), userId: 'u');

      expect(status.pendingFor('u'), isTrue);
      expect(
        logs.linesOf('auth', Level.INFO).single,
        endsWith('→ consent screen for the new version'),
      );
    });
  });
}
