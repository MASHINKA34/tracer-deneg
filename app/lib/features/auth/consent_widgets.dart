import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/checkbox.dart';
import '../../ui/components/tap_target.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import '../../ui/tokens/tokens.g.dart';

class ConsentCheckboxRow extends StatefulWidget {
  const ConsentCheckboxRow({
    super.key,
    required this.value,
    required this.onToggle,
    required this.onOpenConsent,
  });

  final bool value;
  final VoidCallback onToggle;
  final VoidCallback onOpenConsent;

  @override
  State<ConsentCheckboxRow> createState() => _ConsentCheckboxRowState();
}

class _ConsentCheckboxRowState extends State<ConsentCheckboxRow> {
  late final TapGestureRecognizer _link = TapGestureRecognizer()
    ..onTap = () => widget.onOpenConsent();

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  List<InlineSpan> _spans(AppLocalizations l10n, TextStyle linkStyle) {
    final text = l10n.consentCheckbox;
    final word = l10n.consentCheckboxLink;
    final link = TextSpan(
      text: word,
      style: linkStyle,
      recognizer: _link,
      semanticsLabel: l10n.a11yWebLink(l10n.consentLinkTitle),
    );
    final at = text.indexOf(word);
    if (at < 0) {
      return [TextSpan(text: '$text ', semanticsLabel: ''), link];
    }
    return [
      if (at > 0) TextSpan(text: text.substring(0, at), semanticsLabel: ''),
      link,
      if (at + word.length < text.length)
        TextSpan(text: text.substring(at + word.length), semanticsLabel: ''),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final accent = context.mood.accentStrong;
    final style = AppText.bodyM.copyWith(color: colors.textPrimary);
    final linkStyle = style.copyWith(
      color: accent,
      decoration: TextDecoration.underline,
      decorationColor: accent,
    );
    return Semantics(
      container: true,
      checked: widget.value,
      label: l10n.consentCheckbox,
      child: InkWell(
        onTap: widget.onToggle,
        borderRadius: BorderRadius.circular(RadiusTokens.sm),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: kMinTapTarget),
          child: Row(
            children: [
              ExcludeSemantics(
                child: SizedBox.square(
                  dimension: 24,
                  child: AppCheckbox(
                    value: widget.value,
                    onChanged: (_) => widget.onToggle(),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text.rich(
                  TextSpan(style: style, children: _spans(l10n, linkStyle)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ConsentPolicyLink extends StatelessWidget {
  const ConsentPolicyLink({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Semantics(
      link: true,
      label: l10n.a11yWebLink(l10n.consentPolicyLink),
      excludeSemantics: true,
      onTap: onTap,
      child: AppButton(
        label: l10n.consentPolicyLink,
        type: AppButtonType.text,
        size: AppButtonSize.m,
        expand: true,
        onPressed: onTap,
      ),
    );
  }
}
