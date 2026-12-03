import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:milionchik/features/update/apk_download.dart';

import '../../data/api/fake_api_adapter.dart' show LogCapture;
import 'in_app_update_fixture.dart';

final Uri _url = Uri.parse(
  'https://github.com/MASHINKA34/tracer-deneg/releases/download/v1.1.3/milionchik.apk',
);

void main() {
  late LogCapture logs;
  late InAppRig rig;

  setUp(() {
    logs = LogCapture(level: Level.ALL);
    rig = InAppRig();
  });
  tearDown(() => logs.dispose());

  ApkDownloader downloader({Duration receive = apkReceiveTimeout}) =>
      ApkDownloader(
        directory: () async => rig.directory,
        adapter: rig.host,
        receiveTimeout: receive,
      );

  List<String> lines([Level from = Level.INFO]) => logs.linesOf('update', from);

  test('скачивание в <кэш>/update/milionchik-<versionCode>.apk.part и '
      'переименование в .apk, байт в байт', () async {
    final progress = <int>[];

    final file = await downloader().download(
      url: _url,
      versionCode: 6,
      expectedSize: testApkSize,
      onProgress: (received, total) {
        expect(total, testApkSize);
        progress.add(received);
      },
    );

    expect(updateFolder, 'update');
    expect(apkFileName(6), 'milionchik-6.apk');
    expect(apkPartName(6), 'milionchik-6.apk.part');
    expect(file.path, endsWith('${Platform.pathSeparator}milionchik-6.apk'));
    expect(file.parent.path, rig.directory.path);
    expect(await file.readAsBytes(), testApkBytes());
    expect(rig.files, ['milionchik-6.apk']);
    expect(progress.last, testApkSize);
    expect(progress, orderedEquals([...progress]..sort()));
    expect(
      lines(),
      contains(
        endsWith(
          'download started host=github.com version=6 expected=300000 bytes → '
          '${rig.directory.path}${Platform.pathSeparator}milionchik-6.apk.part',
        ),
      ),
    );
  });

  test('без Content-Length - итог из размера с сервера, без размера - '
      'неизвестен', () async {
    rig.host.sendLength = false;
    final totals = <int?>[];

    await downloader().download(
      url: _url,
      versionCode: 6,
      onProgress: (received, total) => totals.add(total),
    );

    expect(totals.toSet(), {null});
    expect(lines(Level.FINE), contains(contains('length=unknown')));
  });

  test(
    'прежние .part и .apk той же версии удаляются перед скачиванием',
    () async {
      rig.directory.createSync(recursive: true);
      File('${rig.directory.path}/milionchik-6.apk.part')
          .writeAsStringSync('x');
      File('${rig.directory.path}/milionchik-6.apk').writeAsStringSync('old');

      final file = await downloader().download(url: _url, versionCode: 6);

      expect(await file.length(), testApkSize);
      expect(lines(Level.FINE), contains(contains('update file deleted')));
    },
  );

  test(
    'отмена: ApkDownloadCancelled, .part удалён, warn с процентом',
    () async {
      rig.host
        ..chunk = 30000
        ..delay = const Duration(milliseconds: 30);
      final token = CancelToken();
      final future = downloader().download(
        url: _url,
        versionCode: 6,
        expectedSize: testApkSize,
        cancelToken: token,
      );
      await waitFor(
        () => File('${rig.directory.path}/milionchik-6.apk.part').existsSync(),
      );
      await Future<void>.delayed(const Duration(milliseconds: 70));

      token.cancel('test');

      await expectLater(future, throwsA(isA<ApkDownloadCancelled>()));
      expect(rig.files, isEmpty);
      expect(
        lines(Level.WARNING),
        contains(
          matches(
            RegExp(r'download cancelled by the user at \d+% → \.part deleted$'),
          ),
        ),
      );
    },
  );

  test('обрыв: ApkDownloadFailed(network), .part удалён', () async {
    rig.host.failAfter = 60000;

    await expectLater(
      downloader().download(
        url: _url,
        versionCode: 6,
        expectedSize: testApkSize,
      ),
      throwsA(
        isA<ApkDownloadFailed>()
            .having((e) => e.kind, 'kind', ApkDownloadFailure.network)
            .having((e) => e.received, 'received', 65536)
            .having((e) => e.noSpace, 'noSpace', isFalse),
      ),
    );
    expect(rig.files, isEmpty);
  });

  test(
    'тишина в приёме дольше receiveTimeout - ApkDownloadFailed(timeout)',
    () async {
      rig.host
        ..chunk = 100000
        ..delay = const Duration(milliseconds: 600);

      await expectLater(
        downloader(receive: const Duration(milliseconds: 150))
            .download(url: _url, versionCode: 6, expectedSize: testApkSize),
        throwsA(
          isA<ApkDownloadFailed>().having(
            (e) => e.kind,
            'kind',
            ApkDownloadFailure.timeout,
          ),
        ),
      );
      expect(rig.files, isEmpty);
      expect(
        lines(Level.WARNING),
        contains(contains('DioException(receiveTimeout)')),
      );
    },
  );

  test('сервер 404 - ApkDownloadFailed(http) со статусом', () async {
    rig.host.status = 404;

    await expectLater(
      downloader().download(url: _url, versionCode: 6),
      throwsA(
        isA<ApkDownloadFailed>()
            .having((e) => e.kind, 'kind', ApkDownloadFailure.http)
            .having((e) => e.description, 'description', contains('404')),
      ),
    );
    expect(rig.files, isEmpty);
  });

  test('в описаниях ошибок и логах адреса без query', () {
    expect(
      withoutUrlQuery(
        'HttpException: Connection closed while receiving data, uri = '
        'https://objects.githubusercontent.com/a/b?X-Amz-Signature=abc&x=1',
      ),
      'HttpException: Connection closed while receiving data, uri = '
      'https://objects.githubusercontent.com/a/b?…',
    );
    expect(withoutUrlQuery('host=github.com'), 'host=github.com');
    expect(megabytesForLog(84860417), '84.9');
    expect(megabytesForLog(12300000), '12.3');
  });

  test(
    'сбой папки кэша - ApkDownloadFailed(file) и severe со стеком',
    () async {
      final broken = ApkDownloader(
        directory: () async => throw const FileSystemException('no cache dir'),
        adapter: rig.host,
      );

      await expectLater(
        broken.download(url: _url, versionCode: 6),
        throwsA(
          isA<ApkDownloadFailed>().having(
            (e) => e.kind,
            'kind',
            ApkDownloadFailure.file,
          ),
        ),
      );
      expect(
        lines(Level.SEVERE),
        contains(contains('update cache folder unavailable')),
      );
      expect(rig.host.requests, isEmpty);
    },
  );
}
