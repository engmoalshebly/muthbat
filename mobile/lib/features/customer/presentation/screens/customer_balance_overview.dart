import 'package:muthbat/core/finance/money.dart';
import 'package:muthbat/core/finance/currency_info.dart';
import 'package:muthbat/shared/widgets/summary_card.dart';
import 'package:muthbat/app/theme/app_scale.dart';
import 'package:flutter/material.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_decorations.dart';
import '../../data/models/customer_summary_model.dart';

/// Compact customer portfolio header. Currency totals stay separate to avoid
/// presenting unlike currencies as one misleading amount.
class CustomerBalanceOverview extends StatelessWidget {
  const CustomerBalanceOverview({super.key, required this.summaries});

  final List<CustomerBusinessSummary> summaries;

  @override
  Widget build(BuildContext context) {
    final totals = <String, List<int>>{};
    for (final account in summaries) {
      final values = totals.putIfAbsent(account.currencyCode, () => [0, 0]);
      if (account.currentBalance > 0) {
        values[0] += Money.fromNum(account.currentBalance).minorUnits;
      } else if (account.currentBalance < 0) {
        values[1] += Money.fromNum(account.currentBalance.abs()).minorUnits;
      }
    }
    final shopsCount = summaries.map((s) => s.businessId).toSet().length;

    return SummaryCard(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'أرصدتك لدى المتاجر',
                      style: TextStyle(
                        color: AppColors.white,
                        fontSize: AppTypeSize.body,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'ملخص الحساب',
                      style: TextStyle(
                        color: AppColors.onSummary,
                        fontSize: AppTypeSize.caption,
                      ),
                    ),
                  ],
                ),
              ),
              Text(
                '$shopsCount بقالات',
                style: const TextStyle(
                  color: AppColors.onSummary,
                  fontSize: AppTypeSize.caption,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (totals.isEmpty)
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.summaryTile,
                borderRadius: BorderRadius.circular(AppDecorations.radiusSmall),
              ),
              child: const Text(
                'ستظهر أرصدتك هنا بعد ربط حسابك بالمتاجر.',
                style: TextStyle(color: AppColors.white),
                textAlign: TextAlign.center,
              ),
            )
          else
            for (final total in totals.entries)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final amounts = total.value
                        .map(
                          (v) =>
                              formatAmountNumber(
                                Money.fromMinorUnits(v).toDouble(),
                                total.key,
                              ),
                        )
                        .toList();
                    final longest = amounts
                        .map((a) => a.length + total.key.length + 1)
                        .reduce((a, b) => a > b ? a : b);
                    final needed =
                        MediaQuery.textScalerOf(
                              context,
                            ).scale(AppTypeSize.action) *
                            longest *
                            .6 +
                        48;
                    final stack =
                        constraints.maxWidth < 2 * needed + AppSpace.sm;
                    return Wrap(
                      spacing: AppSpace.sm,
                      runSpacing: AppSpace.sm,
                      children: [
                        for (int i = 0; i < 2; i++)
                          SizedBox(
                            width: stack
                                ? constraints.maxWidth
                                : (constraints.maxWidth - AppSpace.sm) / 2,
                            child: _BalanceTile(
                              label: i == 0 ? 'عليك' : 'لك',
                              amount: amounts[i],
                              currency: total.key,
                              icon: i == 0
                                  ? Icons.arrow_upward_rounded
                                  : Icons.arrow_downward_rounded,
                              tint: i == 0
                                  ? AppColors.summaryPayable
                                  : AppColors.summaryReceivable,
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
          if (totals.length > 1)
            Text(
              'الأرصدة مفصولة حسب العملة',
              style: TextStyle(
                color: AppColors.onSummary,
                fontSize: AppTypeSize.caption,
              ),
              textAlign: TextAlign.center,
            ),
        ],
      ),
    );
  }
}

class _BalanceTile extends StatelessWidget {
  const _BalanceTile({
    required this.label,
    required this.amount,
    required this.currency,
    required this.icon,
    required this.tint,
  });

  final String label;
  final String amount;
  final String currency;
  final IconData icon;
  final Color tint;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.summaryTile,
        borderRadius: BorderRadius.circular(AppDecorations.radiusSmall),
        border: Border.all(color: AppColors.white24),
      ),
      child: Row(
        children: [
          Icon(icon, color: tint, size: 16),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: const TextStyle(
                    color: AppColors.onSummary,
                    fontSize: AppTypeSize.detail,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '\u2066$amount\u2069 ${CurrencyCatalog.forCode(currency).symbol}',
                  style: TextStyle(
                    color: tint,
                    fontSize: AppTypeSize.action,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
