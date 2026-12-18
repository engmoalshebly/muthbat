import 'package:flutter/material.dart';
import '../../app/theme/app_colors.dart';

enum ButtonVariant { primary, secondary, gold, outline, text }

/// زر تفاعلي فاخر متعدد الأنماط لمنظومة «مُثبَت | MUTHBAT»
class CustomButton extends StatelessWidget {
  final String text;
  final VoidCallback? onPressed;
  final ButtonVariant variant;
  final bool isLoading;
  final IconData? icon;
  final double? width;
  final double height;
  final BorderRadius? borderRadius;

  const CustomButton({
    super.key,
    required this.text,
    required this.onPressed,
    this.variant = ButtonVariant.primary,
    this.isLoading = false,
    this.icon,
    this.width,
    this.height = 46.0,
    this.borderRadius,
  });

  const CustomButton.gold({
    super.key,
    required this.text,
    required this.onPressed,
    this.isLoading = false,
    this.icon,
    this.width,
    this.height = 46.0,
    this.borderRadius,
  }) : variant = ButtonVariant.gold;

  const CustomButton.secondary({
    super.key,
    required this.text,
    required this.onPressed,
    this.isLoading = false,
    this.icon,
    this.width,
    this.height = 46.0,
    this.borderRadius,
  }) : variant = ButtonVariant.secondary;

  const CustomButton.outline({
    super.key,
    required this.text,
    required this.onPressed,
    this.isLoading = false,
    this.icon,
    this.width,
    this.height = 46.0,
    this.borderRadius,
  }) : variant = ButtonVariant.outline;

  @override
  Widget build(BuildContext context) {
    final enabled = isLoading ? null : onPressed;
    final content = Semantics(
      liveRegion: isLoading,
      child: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 4,
        children: [
          if (isLoading)
            const SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                semanticsLabel: 'جارٍ التنفيذ',
              ),
            )
          else if (icon != null)
            Icon(icon, size: 20),
          Text(text, textAlign: TextAlign.center),
        ],
      ),
    );
    final style = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(48, height)),
      shape: borderRadius == null
          ? null
          : WidgetStatePropertyAll(
              RoundedRectangleBorder(borderRadius: borderRadius!),
            ),
    );
    final button = switch (variant) {
      ButtonVariant.text => TextButton(onPressed: enabled, child: content),
      ButtonVariant.outline => OutlinedButton(
        onPressed: enabled,
        style: style,
        child: content,
      ),
      ButtonVariant.secondary => FilledButton.tonal(
        onPressed: enabled,
        style: style,
        child: content,
      ),
      ButtonVariant.gold => FilledButton(
        onPressed: enabled,
        style: style.copyWith(
          backgroundColor: enabled == null
              ? null
              : const WidgetStatePropertyAll(AppColors.accentGoldLight),
          foregroundColor: enabled == null
              ? null
              : const WidgetStatePropertyAll(AppColors.goldInk),
        ),
        child: content,
      ),
      ButtonVariant.primary => FilledButton(
        onPressed: enabled,
        style: style,
        child: content,
      ),
    };
    return SizedBox(
      width: width ?? (variant == ButtonVariant.text ? null : double.infinity),
      child: button,
    );
  }
}
