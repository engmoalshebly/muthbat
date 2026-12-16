import 'package:flutter/material.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_typography.dart';

/// حقل إدخال مخصص لشاشات الحسابات والمصادقة
class AuthTextField extends StatelessWidget {
  final String? label;
  final String hintText;
  final TextEditingController? controller;
  final TextInputType keyboardType;
  final Widget? prefixWidget;
  final Widget? suffixIcon;
  final String? errorText;
  final bool obscureText;
  final TextDirection? textDirection;
  final ValueChanged<String>? onChanged;
  final bool autofocus;

  const AuthTextField({
    super.key,
    this.label,
    required this.hintText,
    this.controller,
    this.keyboardType = TextInputType.text,
    this.prefixWidget,
    this.suffixIcon,
    this.errorText,
    this.obscureText = false,
    this.textDirection,
    this.onChanged,
    this.autofocus = false,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (label != null) ...[
          Text(
            label!,
            style: AppTypography.titleSmall(
              color: AppColors.textPrimary,
            ).copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
        ],
        TextFormField(
          controller: controller,
          keyboardType: keyboardType,
          obscureText: obscureText,
          autofocus: autofocus,
          textDirection: textDirection,
          onChanged: onChanged,
          style: AppTypography.bodyLarge(
            color: AppColors.textPrimary,
          ).copyWith(fontWeight: FontWeight.w700),
          decoration: InputDecoration(
            hintText: hintText,
            hintStyle: AppTypography.bodyMedium(color: AppColors.textMuted),
            prefixIcon: prefixWidget != null
                ? Padding(
                    padding: const EdgeInsets.only(left: 12, right: 8),
                    child: prefixWidget,
                  )
                : null,
            prefixIconConstraints: const BoxConstraints(
              minWidth: 0,
              minHeight: 0,
            ),
            suffixIcon: suffixIcon,
            errorText: errorText,
            errorMaxLines: 4,
          ),
        ),
      ],
    );
  }
}
