import 'package:flutter/material.dart';

import '../../core/finance/currency_info.dart';
import '../../core/finance/money.dart';
import '../../shared/widgets/home_components.dart';
import 'local_ledger_store.dart';
import 'local_reports.dart';

class LocalAnalytics extends StatelessWidget {
  const LocalAnalytics({
    super.key,
    required this.document,
    this.summaryOnly = false,
  });
  final JsonMap document;
  final bool summaryOnly;
  @override
  Widget build(BuildContext context) {
    if (!summaryOnly) return LocalReports(document: document);
    final balances = <String, int>{};
    final entries = document['entries'] as List;
    for (final e in entries) {
      final amount = e['minor'] as int;
      balances.update(
        e['customer_id'],
        (v) => v + (e['direction'] == 'debit' ? amount : -amount),
        ifAbsent: () => e['direction'] == 'debit' ? amount : -amount,
      );
    }
    final receivables = balances.values
        .where((v) => v > 0)
        .fold<int>(0, (a, b) => a + b);
    final credit = balances.values
        .where((v) => v < 0)
        .fold<int>(0, (a, b) => a - b);
    double amount(int minor) => Money.fromMinorUnits(minor).toDouble();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: BalanceHeroCarousel(
        // The header already names the notebook.
        title: 'ملخص الدفتر',
        icon: Icons.menu_book_rounded,
        pages: [
          BalanceHeroPage(
            currencyCode: document['currency'] as String,
            label: 'إجمالي المستحق لك',
            amount: amount(receivables),
            stats: [
              (
                'أرصدة للعملاء',
                formatMoneyAmount(
                  amount(credit),
                  document['currency'] as String,
                ),
              ),
              ('العملاء', '${(document['customers'] as List).length}'),
            ],
          ),
        ],
      ),
    );
  }
}
