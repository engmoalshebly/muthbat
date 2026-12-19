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
    this.onOpenCustomer,
  });
  final JsonMap document;
  final bool summaryOnly;
  final ValueChanged<String>? onOpenCustomer;
  @override
  Widget build(BuildContext context) {
    if (!summaryOnly) {
      return LocalReports(document: document, onOpenCustomer: onOpenCustomer);
    }
    final customers = document['customers'] as List;
    double amount(int minor) => Money.fromMinorUnits(minor).toDouble();
    BalanceHeroPage page(String code) {
      // Balances in different currencies are never added together.
      final balances = [
        for (final c in customers)
          LocalLedgerStore.balance(document, c['id'] as String, currency: code),
      ];
      final receivables = balances
          .where((v) => v > 0)
          .fold<int>(0, (a, b) => a + b);
      final credit = balances.where((v) => v < 0).fold<int>(0, (a, b) => a - b);
      return BalanceHeroPage(
        currencyCode: code,
        label: 'إجمالي المستحق لك',
        amount: amount(receivables),
        stats: [
          ('أرصدة للعملاء', formatMoneyAmount(amount(credit), code)),
          ('عملاء مدينون', '${balances.where((v) => v > 0).length}'),
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: BalanceHeroCarousel(
        // The header already names the notebook.
        title: 'ملخص الدفتر',
        icon: Icons.menu_book_rounded,
        pages: [
          for (final code in LocalLedgerStore.currenciesIn(document))
            page(code),
        ],
      ),
    );
  }
}
