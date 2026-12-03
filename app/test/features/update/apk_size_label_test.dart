import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/features/update/apk_size.dart';
import 'package:milionchik/l10n/app_localizations_ru.dart';

void main() {
  final l10n = AppLocalizationsRu();

  test('размер в МБ по 10^6 байт, округление до целого, минимум 1', () {
    expect(apkSizeMegabytes(84860417), 85);
    expect(apkSizeMegabytes(84499999), 84);
    expect(apkSizeMegabytes(1), 1);
    expect(apkSizeMegabytes(499999), 1);
    expect(apkSizeMegabytes(1500000), 2);
  });

  test('кнопка «Обновить · 85 МБ» с неразрывным пробелом перед МБ', () {
    expect(updateButtonLabel(l10n, 84860417), 'Обновить · 85 МБ');
    expect(updateButtonLabel(l10n, 1), 'Обновить · 1 МБ');
    expect(updateButtonLabel(l10n, null), 'Обновить');
  });

  test('экран обязательного обновления - тот же размер', () {
    expect(
      updateRequiredButtonLabel(l10n, 84860417),
      'Скачать обновление · 85 МБ',
    );
    expect(updateRequiredButtonLabel(l10n, null), 'Скачать обновление');
  });

  test('подпись прогресса «Скачиваем… 34 из 85 МБ» на 40 %', () {
    expect(
      updateDownloadingCaption(l10n, received: 33944166, total: 84860417),
      'Скачиваем… 34 из 85 МБ',
    );
    expect(
      updateDownloadingCaption(l10n, received: 0, total: 84860417),
      'Скачиваем… 0 из 85 МБ',
    );
    expect(
      updateDownloadingCaption(l10n, received: 12345678, total: null),
      'Скачиваем… 12 МБ',
    );
    expect(apkReceivedMegabytes(499999), 0);
    expect(apkReceivedMegabytes(999999), 1);
  });
}
