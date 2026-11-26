import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:milionchik/features/auth/consent_widgets.dart';
import 'package:milionchik/ui/components/checkbox.dart';

const String consentLabel = 'Даю согласие на обработку персональных данных';

const String policyLinkTitle = 'Политика обработки персональных данных';

Finder get consentCheckbox => find.descendant(
  of: find.byType(ConsentCheckboxRow),
  matching: find.byType(AppCheckbox),
);

bool consentChecked(WidgetTester tester) =>
    tester.widget<AppCheckbox>(consentCheckbox).value;

Future<void> agreeToConsent(WidgetTester tester) async {
  if (consentChecked(tester)) return;
  await tester.ensureVisible(consentCheckbox);
  await tester.pumpAndSettle();
  await tester.tap(consentCheckbox);
  await tester.pumpAndSettle();
}

Future<void> tapConsentText(WidgetTester tester, String part) async {
  final rich = find.descendant(
    of: find.byType(ConsentCheckboxRow),
    matching: find.byType(RichText),
  );
  await tester.ensureVisible(rich);
  await tester.pumpAndSettle();
  final paragraph = tester.renderObject<RenderParagraph>(rich);
  final text = paragraph.text.toPlainText(includeSemanticsLabels: false);
  final start = text.indexOf(part);
  expect(start, isNonNegative, reason: '«$part» in «$text»');
  final box = paragraph
      .getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: start + part.length),
      )
      .first
      .toRect();
  await tester.tapAt(paragraph.localToGlobal(box.center));
  await tester.pumpAndSettle();
}
