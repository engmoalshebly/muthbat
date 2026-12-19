import 'package:flutter/material.dart';

import '../../app/theme/app_colors.dart';
import '../../app/theme/app_decorations.dart';
import '../../app/theme/app_scale.dart';
import '../../app/theme/app_typography.dart';

/// A titled white card used by the reports of the merchant workspace and
/// the device notebook.
class AnalyticsCard extends StatelessWidget {
  const AnalyticsCard({
    super.key,
    required this.title,
    required this.subtitle,
    required this.child,
  });

  final String title;
  final String subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(AppSpace.lg),
    decoration: BoxDecoration(
      color: AppColors.white,
      borderRadius: AppDecorations.roundedMedium,
      border: Border.all(color: AppColors.borderLight),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            color: AppColors.textPrimary,
            fontWeight: FontWeight.w500,
            fontSize: AppTypeSize.label,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          subtitle,
          style: const TextStyle(
            color: AppColors.textMuted,
            fontSize: AppTypeSize.caption,
          ),
        ),
        const SizedBox(height: 14),
        child,
      ],
    ),
  );
}

/// The largest debtors with a bar relative to the first one.
class TopDebtorsList extends StatelessWidget {
  const TopDebtorsList({
    super.key,
    required this.items,
    this.emptyText = 'لا توجد أرصدة مدينة بهذه العملة',
  });

  /// (name, formatted amount, value, on tap), largest first.
  final List<(String, String, double, VoidCallback?)> items;
  final String emptyText;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 18),
        child: Center(child: Text(emptyText)),
      );
    }
    final maxDebt = items.first.$3;
    return Column(
      children: [
        for (final (name, amount, value, onTap) in items.take(5))
          InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                children: [
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Wrap(
                      spacing: 12,
                      runSpacing: 4,
                      children: [
                        Text(name, style: AppTypography.titleSmall()),
                        Text(
                          amount,
                          style: AppTypography.titleSmall(
                            color: AppColors.debtRed,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 5),
                  LinearProgressIndicator(
                    value: maxDebt == 0 ? 0 : value / maxDebt,
                    minHeight: 5,
                    color: AppColors.debtRed,
                    backgroundColor: AppColors.debtRed.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(
                      AppDecorations.radiusTiny,
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
