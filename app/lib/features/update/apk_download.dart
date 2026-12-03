import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared/shared.dart';

import 'apk_size.dart';

final _log = Logger('update');

const String updateFolder = 'update';

const Duration apkConnectTimeout = Duration(seconds: 15);

const Duration apkReceiveTimeout = Duration(seconds: 30);

const int apkMaxRedirects = 5;

typedef UpdateDirectory = Future<Directory> Function();

typedef ApkProgress = void Function(int received, int? total);

Future<Directory> updateCacheDirectory() async {
  final cache = await getTemporaryDirectory();
  return Directory('${cache.path}${Platform.pathSeparator}$updateFolder');
}

String apkFileName(int versionCode) => 'milionchik-$versionCode.apk';

String apkPartName(int versionCode) => '${apkFileName(versionCode)}.part';

final RegExp _urlQuery = RegExp(r'(https?://[^\s?#]+)[?#][^\s,)]*');

String withoutUrlQuery(String text) =>
    text.replaceAllMapped(_urlQuery, (m) => '${m[1]}?…');

String megabytesForLog(int bytes) =>
    (bytes / bytesInMegabyte).toStringAsFixed(1);

enum ApkDownloadFailure { network, timeout, http, storage, file }

final class ApkDownloadCancelled implements Exception {
  const ApkDownloadCancelled({required this.received, required this.total});

  final int received;
  final int? total;

  @override
  String toString() =>
      'ApkDownloadCancelled: by the user at ${megabytesForLog(received)} MB';
}

final class ApkDownloadFailed implements Exception {
  const ApkDownloadFailed(
    this.kind,
    this.description, {
    required this.received,
    required this.total,
  });

  final ApkDownloadFailure kind;
  final String description;
  final int received;
  final int? total;

  bool get noSpace => kind == ApkDownloadFailure.storage;

  @override
  String toString() => 'ApkDownloadFailed(${kind.name}): $description';
}

final updateDirectoryProvider = Provider<UpdateDirectory>(
  (ref) => updateCacheDirectory,
  name: 'updateDirectory',
);

final apkDownloaderProvider = Provider<ApkDownloader>(
  (ref) => ApkDownloader(directory: ref.watch(updateDirectoryProvider)),
  name: 'apkDownloader',
);

bool _noSpace(Object? error) {
  Object? current = error;
  for (var i = 0; i < 5 && current != null; i++) {
    if (current is FileSystemException && current.osError?.errorCode == 28) {
      return true;
    }
    if (current is OSError && current.errorCode == 28) return true;
    current = current is DioException ? current.error : null;
  }
  return false;
}

ApkDownloadFailure _kindOf(Object error) {
  if (_noSpace(error)) return ApkDownloadFailure.storage;
  if (error is DioException) {
    return switch (error.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.receiveTimeout ||
      DioExceptionType.sendTimeout => ApkDownloadFailure.timeout,
      DioExceptionType.badResponse => ApkDownloadFailure.http,
      DioExceptionType.unknown when error.error is FileSystemException =>
        ApkDownloadFailure.file,
      _ => ApkDownloadFailure.network,
    };
  }
  if (error is FileSystemException) return ApkDownloadFailure.file;
  return ApkDownloadFailure.network;
}

String _describe(Object error) {
  if (error is DioException) {
    final status = error.response?.statusCode;
    final inner = error.error;
    return withoutUrlQuery(
      'DioException(${error.type.name})'
      '${status == null ? '' : ' status=$status'}'
      '${inner == null ? '' : ': ${describeError(inner)}'}',
    );
  }
  return withoutUrlQuery(describeError(error));
}

final class ApkDownloader {
  ApkDownloader({
    required this.directory,
    this.adapter,
    this.connectTimeout = apkConnectTimeout,
    this.receiveTimeout = apkReceiveTimeout,
  });

  final UpdateDirectory directory;
  final HttpClientAdapter? adapter;
  final Duration connectTimeout;
  final Duration receiveTimeout;

  Dio _client() {
    final dio = Dio(
      BaseOptions(
        connectTimeout: connectTimeout,
        receiveTimeout: receiveTimeout,
        followRedirects: true,
        maxRedirects: apkMaxRedirects,
      ),
    );
    final adapter = this.adapter;
    if (adapter != null) dio.httpClientAdapter = adapter;
    return dio;
  }

  Future<File> download({
    required Uri url,
    required int versionCode,
    int? expectedSize,
    CancelToken? cancelToken,
    ApkProgress? onProgress,
  }) async {
    final sw = Stopwatch()..start();
    final Directory dir;
    try {
      dir = await directory();
      await dir.create(recursive: true);
    } catch (e, st) {
      _log.severe(
        'update cache folder unavailable → download not started '
        'version=$versionCode after ${sw.elapsedMilliseconds}ms: '
        '${describeError(e)}',
        e,
        st,
      );
      throw ApkDownloadFailed(
        _noSpace(e) ? ApkDownloadFailure.storage : ApkDownloadFailure.file,
        describeError(e),
        received: 0,
        total: expectedSize,
      );
    }
    final part = File(
      '${dir.path}${Platform.pathSeparator}${apkPartName(versionCode)}',
    );
    final apk = File(
      '${dir.path}${Platform.pathSeparator}${apkFileName(versionCode)}',
    );
    await deleteUpdateFile(part, 'previous unfinished download');
    await deleteUpdateFile(apk, 'previous download of the same version');

    _log.info(
      'download started host=${url.host} version=$versionCode '
      'expected=${expectedSize ?? 'unknown'} bytes → ${part.path}',
    );
    var received = 0;
    var total = expectedSize;
    var nextStep = 10;
    final dio = _client();
    RandomAccessFile? output;
    try {
      final response = await dio.getUri<ResponseBody>(
        url,
        options: Options(responseType: ResponseType.stream),
        cancelToken: cancelToken,
      );
      for (final redirect in response.redirects) {
        _log.fine(
          'download redirect ${redirect.statusCode} → '
          'host=${redirect.location.host.isEmpty ? url.host : redirect.location.host}',
        );
      }
      final length = int.tryParse(
        response.headers.value(Headers.contentLengthHeader) ?? '',
      );
      if (length != null && length > 0) total = length;
      _log.fine(
        'download response ${response.statusCode} from '
        'host=${response.realUri.host} length=${length ?? 'unknown'}',
      );
      final file = output = await part.open(mode: FileMode.write);
      await for (final chunk in response.data!.stream) {
        await file.writeFrom(chunk);
        received += chunk.length;
        final size = total;
        if (size != null && size > 0) {
          final percent = received * 100 ~/ size;
          if (percent >= nextStep) {
            _log.fine(
              'download $percent% ${megabytesForLog(received)}/'
              '${megabytesForLog(size)} MB in ${sw.elapsedMilliseconds}ms',
            );
            nextStep = (percent ~/ 10 + 1) * 10;
          }
        }
        onProgress?.call(received, size);
      }
      await file.flush();
      await file.close();
      output = null;
    } catch (e, st) {
      await _close(output, part);
      await deleteUpdateFile(part, 'download stopped');
      final size = total;
      if (e is DioException && CancelToken.isCancel(e)) {
        final percent = size == null || size <= 0
            ? '${megabytesForLog(received)} MB'
            : '${received * 100 ~/ size}%';
        _log.warning(
          'download cancelled by the user at $percent → .part deleted',
        );
        throw ApkDownloadCancelled(received: received, total: size);
      }
      final kind = _kindOf(e);
      final description = _describe(e);
      _log.warning(
        'download failed at ${megabytesForLog(received)}/'
        '${size == null ? '?' : megabytesForLog(size)} MB after '
        '${sw.elapsedMilliseconds}ms: $description → retry or browser',
        null,
        st,
      );
      throw ApkDownloadFailed(
        kind,
        description,
        received: received,
        total: size,
      );
    } finally {
      dio.close();
    }

    try {
      await part.rename(apk.path);
    } catch (e, st) {
      _log.severe(
        'downloaded file not renamed ${part.path} → ${apk.path}: '
        '${describeError(e)}',
        e,
        st,
      );
      await deleteUpdateFile(part, 'rename failed');
      throw ApkDownloadFailed(
        _noSpace(e) ? ApkDownloadFailure.storage : ApkDownloadFailure.file,
        describeError(e),
        received: received,
        total: total,
      );
    }
    final bytes = await apk.length();
    final ms = sw.elapsedMilliseconds;
    final speed = ms == 0 ? 0 : bytes / bytesInMegabyte / (ms / 1000);
    _log.info(
      'download done bytes=$bytes in ${ms}ms '
      '(${speed.toStringAsFixed(1)} MB/s)',
    );
    return apk;
  }
}

Future<void> _close(RandomAccessFile? output, File part) async {
  if (output == null) return;
  try {
    await output.close();
  } catch (e, st) {
    _log.warning(
      'unfinished download not closed ${part.path}: ${describeError(e)}',
      e,
      st,
    );
  }
}

Future<bool> deleteUpdateFile(File file, String reason) async {
  try {
    if (!await file.exists()) return false;
    final size = await file.length();
    await file.delete();
    _log.fine('update file deleted ${file.path} size=$size: $reason');
    return true;
  } catch (e, st) {
    _log.warning(
      'update file not deleted ${file.path} ($reason): ${describeError(e)}',
      e,
      st,
    );
    return false;
  }
}
