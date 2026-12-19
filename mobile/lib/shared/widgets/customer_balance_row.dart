import 'package:flutter/material.dart';

import '../../app/theme/app_colors.dart';
import '../../app/theme/app_decorations.dart';
import '../../app/theme/app_scale.dart';
import '../../app/theme/app_typography.dart';
import '../../core/finance/currency_info.dart';

/// One customer in a customers list: initial, name, phone, the main open
/// balance and quick debt / payment buttons.
///
/// Shared by the merchant workspace and the device notebook so both lists
/// look and behave the same.
class CustomerBalanceRow extends StatelessWidget {
  const CustomerBalanceRow({
    super.key,
    required this.name,
    required this.phone,
    required this.balances,
    required this.onTap,
    this.onDebt,
    this.onPayment,
    this.footer,
  });

  final String name;
  final String? phone;

  /// Balance per currency in major units; positive means the customer owes.
  /// The first open currency is shown, the rest are counted.
  final Map<String, double> balances;
  final VoidCallback onTap;
  final VoidCallback? onDebt;
  final VoidCallback? onPayment;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final trimmed = name.trim();
    final open = balances.entries.where((e) => e.value != 0).toList();
    final main = open.isEmpty ? null : open.first;
    Widget quick(String label, IconData icon, Color color, VoidCallback? tap) =>
        InkWell(
          onTap: tap,
          borderRadius: BorderRadius.circular(AppDecorations.radiusPill),
          child: Container(
            height: 26,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              color: color.withValues(alpha: .08),
              borderRadius: BorderRadius.circular(AppDecorations.radiusPill),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 13, color: color),
                const SizedBox(width: 3),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: AppTypeSize.caption - 1,
                    fontWeight: FontWeight.w600,
                    color: color,
                  ),
                ),
              ],
            ),
          ),
        );
    return Material(
      color: AppColors.white,
      borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
            border: Border.all(color: AppColors.borderLight),
          ),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppColors.primaryContainer,
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusControl,
                  ),
                ),
                child: Text(
                  trimmed.isEmpty ? 'ع' : trimmed.characters.first,
                  style: AppTypography.titleSmall(color: AppColors.primaryDark),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodyMedium(
                        color: AppColors.textPrimary,
                      ).copyWith(fontWeight: FontWeight.w500),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      (phone ?? '').isEmpty
                          ? 'بدون رقم جوال'
                          : '\u2066$phone\u2069',
                      style: AppTypography.caption(),
                    ),
                    ?footer,
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    main == null
                        ? 'خالص'
                        : formatMoneyAmount(main.value.abs(), main.key),
                    style: AppTypography.bodySmall(
                      color: main == null
                          ? AppColors.textMuted
                          : AppColors.balanceColor(main.value),
                    ).copyWith(fontWeight: FontWeight.w700),
                  ),
                  if (main != null)
                    Text(
                      open.length > 1
                          ? '${main.value > 0 ? 'عليه' : 'له'} • +${open.length - 1} عملة'
                          : main.value > 0
                          ? 'عليه'
                          : 'له',
                      style: AppTypography.caption(),
                    ),
                  if (onDebt != null || onPayment != null) ...[
                    const SizedBox(height: 6),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        quick(
                          'دين',
                          Icons.add_rounded,
                          AppColors.debtRed,
                          onDebt,
                        ),
                        const SizedBox(width: 4),
                        quick(
                          'سداد',
                          Icons.check_rounded,
                          AppColors.paymentGreen,
                          onPayment,
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
