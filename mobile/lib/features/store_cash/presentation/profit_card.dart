import 'package:flutter/material.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_scale.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/finance/money.dart';
import '../../../shared/widgets/home_components.dart';
import '../../../shared/widgets/report_components.dart';
import '../data/store_cash_entry.dart';
import '../data/store_profit.dart';

/// Estimated profit of the period, how it was worked out, and where the
/// expenses went.
class ProfitSection extends StatelessWidget {
  const ProfitSection({
    super.key,
    required this.profit,
    required this.money,
    required this.plain,
    required this.labels,
    required this.onOpenEntries,
  });

  final StoreProfit profit;

  /// Amount with its currency symbol, and without it.
  final String Function(int minor) money;
  final String Function(int minor) plain;

  /// (full, short) label of each of [StoreProfit.buckets].
  final List<(String, String)> labels;
  final VoidCallback onOpenEntries;

  static const explanation =
      'تقدير من العمليات المسجلة: المبيعات الآجلة والدخل النقدي ناقص '
      'الخصومات والمصروفات. شراء البضاعة يُحسب يوم الشراء لا يوم البيع، '
      'والسلف والحوالات لا تُحسب مبيعات.';

  @override
  Widget build(BuildContext context) {
    final p = profit;
    final loss = p.profit < 0;
    Widget line(String label, int minor, {bool minus = false}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Expanded(child: Text(label, style: AppTypography.bodyMedium())),
          Text(
            // The sign stays on the right side of an amount in Arabic text.
            (minus && minor != 0) || minor < 0
                ? '− ${money(minor.abs())}'
                : money(minor),
            style: AppTypography.titleSmall(
              color: minus && minor != 0
                  ? AppColors.debtRed
                  : AppColors.textPrimary,
            ),
          ),
        ],
      ),
    );
    final sizes = p.categoriesBySize;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AnalyticsCard(
          title: loss ? 'خسارة تقديرية' : 'الربح التقديري',
          subtitle: 'عن الفترة المختارة وبعملتها فقط',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                money(p.profit.abs()),
                key: const Key('estimated-profit'),
                style: AppTypography.financialAmount(
                  color: loss ? AppColors.debtRed : AppColors.paymentGreen,
                ),
              ),
              const Divider(height: 24, color: AppColors.borderLight),
              line('مبيعات آجلة', p.creditSales),
              line('دخل نقدي', p.cashIncome),
              line('خصومات', p.discounts, minus: true),
              line('مصروفات', p.expenses, minus: true),
              const Divider(height: 24, color: AppColors.borderLight),
              line('صافي النقد خلال الفترة', p.netCash),
              Text(
                'السداد والدخل النقدي ناقص المصروفات والسلف',
                style: AppTypography.caption(color: AppColors.textMuted),
              ),
              const SizedBox(height: AppSpace.md),
              Text(
                explanation,
                style: AppTypography.caption(color: AppColors.textMuted),
              ),
              const SizedBox(height: AppSpace.md),
              OutlinedButton.icon(
                onPressed: onOpenEntries,
                icon: const Icon(Icons.receipt_long_outlined, size: 18),
                label: const Text('المصروفات والدخل'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        AnalyticsCard(
          title: 'الدخل مقابل المصروفات',
          subtitle: 'المبيعات الآجلة والدخل النقدي بعد الخصم',
          child: p.buckets.every((b) => b.income <= 0 && b.expenses == 0)
              ? const EmptyStateInline('لا يوجد دخل أو مصروف في هذه الفترة')
              : MovementColumnsChart(
                  format: plain,
                  labels: const ('مصروفات', 'دخل'),
                  rows: [
                    for (final (i, b) in p.buckets.indexed)
                      (
                        labels[i].$1,
                        labels[i].$2,
                        b.expenses,
                        // More discount than sales leaves no column to draw.
                        b.income < 0 ? 0 : b.income,
                      ),
                  ],
                ),
        ),
        const SizedBox(height: 14),
        AnalyticsCard(
          title: 'أين ذهبت المصروفات',
          subtitle: 'أكبر الأنواع خلال الفترة',
          child: TopDebtorsList(
            emptyText: 'لم تُسجَّل مصروفات في هذه الفترة',
            items: [
              for (final item in sizes)
                (
                  cashCategory(CashEntryKind.expense, item.key).$2,
                  money(item.value),
                  Money.fromMinorUnits(item.value).toDouble(),
                  onOpenEntries,
                ),
            ],
          ),
        ),
      ],
    );
  }
}
