import 'package:muthbat/core/finance/money.dart';
import 'package:muthbat/core/finance/currency_info.dart';
import 'package:muthbat/shared/widgets/home_components.dart';
import 'package:flutter/material.dart';
import '../../data/models/customer_summary_model.dart';

/// The customer's balance card: the same card as the merchant home, one
/// page per currency, so unlike currencies are never added together.
class CustomerBalanceOverview extends StatelessWidget {
  const CustomerBalanceOverview({super.key, required this.summaries});

  final List<CustomerBusinessSummary> summaries;

  @override
  Widget build(BuildContext context) {
    final totals = <String, List<int>>{};
    final shops = <String, Set<String>>{};
    for (final account in summaries) {
      final values = totals.putIfAbsent(account.currencyCode, () => [0, 0]);
      shops.putIfAbsent(account.currencyCode, () => {}).add(account.businessId);
      if (account.currentBalance > 0) {
        values[0] += Money.fromNum(account.currentBalance).minorUnits;
      } else if (account.currentBalance < 0) {
        values[1] += Money.fromNum(account.currentBalance.abs()).minorUnits;
      }
    }
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: BalanceHeroCarousel(
        title: 'أرصدتك لدى المتاجر',
        icon: Icons.account_balance_wallet_outlined,
        emptyMessage: 'ستظهر أرصدتك هنا بعد ربط حسابك بالمتاجر.',
        pages: [
          for (final total in totals.entries)
            BalanceHeroPage(
              currencyCode: total.key,
              label: 'إجمالي ما عليك',
              amount: Money.fromMinorUnits(total.value[0]).toDouble(),
              stats: [
                (
                  'لك لدى المتاجر',
                  formatMoneyAmount(
                    Money.fromMinorUnits(total.value[1]).toDouble(),
                    total.key,
                  ),
                ),
                ('المتاجر', '${shops[total.key]!.length}'),
              ],
            ),
        ],
      ),
    );
  }
}
