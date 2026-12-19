import 'package:flutter/material.dart';

import '../../app/theme/app_colors.dart';
import '../../app/theme/app_decorations.dart';
import '../../app/theme/app_scale.dart';
import '../../app/theme/app_typography.dart';

/// A bottom sheet laid out as a form: a header, a scrolling body and an
/// action area that stays above the keyboard.
class FormSheet extends StatelessWidget {
  const FormSheet({
    super.key,
    required this.title,
    required this.children,
    required this.actions,
    this.subtitle,
    this.icon,
    this.accent = AppColors.primary,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final Color accent;
  final List<Widget> children;

  /// Buttons shown at the bottom, the main one first.
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return Container(
      constraints: BoxConstraints(maxHeight: media.size.height * .92),
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      decoration: const BoxDecoration(
        color: AppColors.white,
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppDecorations.radiusSheet),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 10),
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: AppColors.borderMedium,
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusLine,
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
              child: Row(
                children: [
                  if (icon != null) ...[
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: .1),
                        borderRadius: BorderRadius.circular(
                          AppDecorations.radiusControl,
                        ),
                      ),
                      child: Icon(icon, color: accent, size: 22),
                    ),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: AppTypography.titleMedium(
                            color: AppColors.textPrimary,
                          ),
                        ),
                        if (subtitle != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            subtitle!,
                            style: AppTypography.caption(
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 14),
              decoration: const BoxDecoration(
                border: Border(top: BorderSide(color: AppColors.borderLight)),
              ),
              child: Row(
                children: [
                  for (var i = 0; i < actions.length; i++) ...[
                    if (i > 0) const SizedBox(width: 10),
                    i == 0
                        ? Expanded(flex: 3, child: actions[i])
                        : Expanded(flex: 2, child: actions[i]),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The label above a group of fields in a [FormSheet].
class SheetSectionLabel extends StatelessWidget {
  const SheetSectionLabel(this.text, {super.key, this.trailing});
  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 6, bottom: 8),
    child: Row(
      children: [
        Expanded(
          child: Text(
            text,
            style: AppTypography.titleSmall(color: AppColors.textPrimary),
          ),
        ),
        ?trailing,
      ],
    ),
  );
}

/// Pills that pick one value; selected pills take [color].
class ChoicePills<T> extends StatelessWidget {
  const ChoicePills({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
    this.color = AppColors.primary,
    this.enabled = true,
  });

  final List<(T value, String label, IconData icon)> options;
  final T? selected;
  final ValueChanged<T> onSelected;
  final Color color;
  final bool enabled;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final option in options)
        _pill(option.$1, option.$2, option.$3, option.$1 == selected),
    ],
  );

  Widget _pill(T value, String label, IconData icon, bool on) => Semantics(
    selected: on,
    button: true,
    child: Material(
      color: on ? color.withValues(alpha: .1) : AppColors.backgroundLight,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppDecorations.radiusPill),
        side: BorderSide(
          color: on ? color : AppColors.borderLight,
          width: on ? 1.5 : 1,
        ),
      ),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: enabled ? () => onSelected(value) : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                on ? Icons.check_circle_rounded : icon,
                size: 17,
                color: on ? color : AppColors.textSecondary,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: AppTypeSize.detail,
                  fontWeight: on ? FontWeight.w600 : FontWeight.w400,
                  color: on ? color : AppColors.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// A large option card with an icon, a title and a short explanation.
class ChoiceCard extends StatelessWidget {
  const ChoiceCard({
    super.key,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final Color color;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    selected: selected,
    button: true,
    child: Material(
      color: selected ? color.withValues(alpha: .07) : AppColors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        side: BorderSide(
          color: selected ? color : AppColors.borderLight,
          width: selected ? 1.6 : 1,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: .12),
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusControl,
                  ),
                ),
                child: Icon(icon, color: color, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: AppTypeSize.detail,
                        color: selected ? color : AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: AppTypography.caption(
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                selected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_off_rounded,
                color: selected ? color : AppColors.borderMedium,
                size: 22,
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// A soft card summarising the entry or request a form is about.
class SubjectSummaryCard extends StatelessWidget {
  const SubjectSummaryCard({
    super.key,
    required this.label,
    required this.title,
    this.amount,
    this.amountColor = AppColors.textPrimary,
    this.lines = const [],
  });

  final String label;
  final String title;
  final String? amount;
  final Color amountColor;
  final List<String> lines;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: AppColors.backgroundLight,
      borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
      border: Border.all(color: AppColors.borderLight),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: AppTypography.caption(color: AppColors.textMuted),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    title,
                    style: AppTypography.titleSmall(
                      color: AppColors.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
            if (amount != null) ...[
              const SizedBox(width: 10),
              Flexible(
                child: Text(
                  amount!,
                  textAlign: TextAlign.end,
                  style: TextStyle(
                    fontSize: AppTypeSize.amount,
                    fontWeight: FontWeight.w700,
                    color: amountColor,
                  ),
                ),
              ),
            ],
          ],
        ),
        for (final line in lines.where((l) => l.trim().isNotEmpty)) ...[
          const SizedBox(height: 4),
          Text(
            line,
            style: AppTypography.caption(color: AppColors.textSecondary),
          ),
        ],
      ],
    ),
  );
}

/// A short explanatory note with an icon.
class FormNote extends StatelessWidget {
  const FormNote({
    super.key,
    required this.text,
    this.icon = Icons.info_outline_rounded,
    this.color = AppColors.primary,
  });

  final String text;
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    decoration: BoxDecoration(
      color: color.withValues(alpha: .06),
      borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: color),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(
              fontSize: AppTypeSize.caption,
              height: 1.6,
              color: AppColors.textSecondary,
            ),
          ),
        ),
      ],
    ),
  );
}

/// The filled, rounded look shared by text fields in forms.
InputDecoration formFieldDecoration({
  String? label,
  String? hint,
  String? helper,
  String? suffixText,
  Widget? prefixIcon,
}) => InputDecoration(
  labelText: label,
  hintText: hint,
  helperText: helper,
  helperMaxLines: 2,
  suffixText: suffixText,
  prefixIcon: prefixIcon,
  alignLabelWithHint: true,
  filled: true,
  fillColor: AppColors.backgroundLight,
  contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
  border: OutlineInputBorder(
    borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
    borderSide: const BorderSide(color: AppColors.borderLight),
  ),
  enabledBorder: OutlineInputBorder(
    borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
    borderSide: const BorderSide(color: AppColors.borderLight),
  ),
  focusedBorder: OutlineInputBorder(
    borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
    borderSide: const BorderSide(color: AppColors.primary, width: 1.5),
  ),
);

/// The main button of a [FormSheet].
Widget sheetPrimaryButton({
  Key? key,
  required String label,
  required VoidCallback? onPressed,
  IconData? icon,
  Color color = AppColors.primary,
  bool busy = false,
}) => FilledButton(
  key: key,
  onPressed: busy ? null : onPressed,
  style: FilledButton.styleFrom(
    backgroundColor: color,
    minimumSize: const Size.fromHeight(48),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
    ),
  ),
  child: busy
      ? const SizedBox.square(
          dimension: 20,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: AppColors.white,
          ),
        )
      : Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 19),
              const SizedBox(width: 6),
            ],
            Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
          ],
        ),
);

/// The secondary (cancel/back) button of a [FormSheet].
Widget sheetSecondaryButton({
  required String label,
  required VoidCallback? onPressed,
}) => OutlinedButton(
  onPressed: onPressed,
  style: OutlinedButton.styleFrom(
    minimumSize: const Size.fromHeight(48),
    foregroundColor: AppColors.textPrimary,
    side: const BorderSide(color: AppColors.borderLight),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
    ),
  ),
  child: Text(label),
);
