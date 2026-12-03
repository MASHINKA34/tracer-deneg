import 'dart:math' as math;

import '../../l10n/app_localizations.dart';

const int bytesInMegabyte = 1000000;

int apkSizeMegabytes(int bytes) =>
    math.max(1, (bytes / bytesInMegabyte).round());

int apkReceivedMegabytes(int bytes) =>
    math.max(0, (bytes / bytesInMegabyte).round());

String updateButtonLabel(AppLocalizations l10n, int? downloadSize) =>
    downloadSize == null
    ? l10n.updateBannerUpdate
    : l10n.updateButtonWithSize(apkSizeMegabytes(downloadSize));

String updateRequiredButtonLabel(AppLocalizations l10n, int? downloadSize) =>
    downloadSize == null
    ? l10n.updateRequiredDownload
    : l10n.updateRequiredDownloadWithSize(apkSizeMegabytes(downloadSize));

String updateDownloadingCaption(
  AppLocalizations l10n, {
  required int received,
  required int? total,
}) => total == null || total <= 0
    ? l10n.updateDownloading(apkReceivedMegabytes(received))
    : l10n.updateDownloadingOf(
        apkReceivedMegabytes(received),
        apkSizeMegabytes(total),
      );
