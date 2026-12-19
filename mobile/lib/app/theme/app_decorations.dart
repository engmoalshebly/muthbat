import 'package:flutter/material.dart';
import 'app_colors.dart';

/// تأثيرات الزينة، الظلال، وحواف البطاقات
class AppDecorations {
  AppDecorations._();

  static const double radiusLine = 2;
  static const double radiusTiny = 4;
  static const double radiusSheet = 24;
  static const double radiusHero = 32;
  static const double radiusSmall = 8.0;
  static const double radiusControl = 12.0;
  static const double radiusMedium = 16.0;
  static const double radiusLarge = 24.0;
  static const double radiusPill = 999.0;

  static final BorderRadius roundedSmall = BorderRadius.circular(radiusSmall);
  static final BorderRadius roundedMedium = BorderRadius.circular(radiusMedium);
  static final BorderRadius roundedLarge = BorderRadius.circular(radiusLarge);
  static final BorderRadius roundedPill = BorderRadius.circular(radiusPill);

  // ظلال ناعمة مالية (FinTech Subtle Shadows)
  static final List<BoxShadow> cardShadow = [
    BoxShadow(
      color: AppColors.primary.withValues(alpha: 0.06),
      blurRadius: 16,
      offset: const Offset(0, 4),
    ),
    BoxShadow(
      color: AppColors.primary.withValues(alpha: 0.02),
      blurRadius: 4,
      offset: const Offset(0, 1),
    ),
  ];

  static final List<BoxShadow> elevatedShadow = [
    BoxShadow(
      color: AppColors.primary.withValues(alpha: 0.12),
      blurRadius: 24,
      offset: const Offset(0, 8),
    ),
  ];

  static final List<BoxShadow> goldGlow = [
    BoxShadow(
      color: AppColors.accentGold.withValues(alpha: 0.35),
      blurRadius: 20,
      offset: const Offset(0, 4),
    ),
  ];

  static final List<BoxShadow> tealGlow = [
    BoxShadow(
      color: AppColors.secondary.withValues(alpha: 0.3),
      blurRadius: 20,
      offset: const Offset(0, 4),
    ),
  ];
}
