import '../../../core/finance/money.dart';
import '../../merchant/data/local_statement_totals.dart';
import '../../merchant/data/models/ledger_entry_model.dart';
import 'store_cash_entry.dart';

class ProfitBucket {
  ProfitBucket(this.start, this.end);
  final DateTime start, end;

  /// Earned and spent, in [Money.factor] units.
  int income = 0, expenses = 0;
}

/// What a store earned in a period, from what it recorded itself.
///
/// An estimate on purpose: goods count as an expense when bought, not when
/// sold, so a big purchase lowers the period it falls in.
class StoreProfit {
  StoreProfit._(this.buckets);

  factory StoreProfit.calculate({
    required Iterable<LedgerEntryModel> ledger,
    required Iterable<StoreCashEntry> cash,
    required String currency,
    required DateTime start,
    required DateTime now,
    required Iterable<(DateTime, DateTime)> periods,
  }) {
    final result = StoreProfit._([
      for (final (from, to) in periods) ProfitBucket(from, to),
    ]);
    ProfitBucket? bucket(DateTime at) {
      for (final b in result.buckets) {
        if (!at.isBefore(b.start) && at.isBefore(b.end)) return b;
      }
      return null;
    }

    final code = currency.toUpperCase();
    for (final row in ledger) {
      if (row.currencyCode.toUpperCase() != code ||
          row.isReversed ||
          !LocalStatementTotals.countsInStatement(row.syncStatus)) {
        continue;
      }
      final at = DateTime.tryParse(row.occurredAt)?.toLocal();
      if (at == null || at.isBefore(start) || at.isAfter(now)) continue;
      final amount = Money.fromNum(row.amount).minorUnits;
      switch (row.entryType) {
        // Money lent or transferred to a customer is not a sale.
        case 'debt' when loanCategories.contains(row.category):
          result.loans += amount;
        case 'debt':
          result.creditSales += amount;
          bucket(at)?.income += amount;
        case 'discount':
          result.discounts += amount;
          bucket(at)?.income -= amount;
        case 'payment':
          result.collected += amount;
      }
    }
    // Entries carry a day without a time: the whole of today counts.
    final end = DateTime(now.year, now.month, now.day + 1);
    for (final entry in cash) {
      if (entry.currency != code || !entry.counts) continue;
      if (entry.date.isBefore(start) || !entry.date.isBefore(end)) continue;
      if (entry.isExpense) {
        result.expenses += entry.amountMinor;
        result.byCategory.update(
          entry.category,
          (v) => v + entry.amountMinor,
          ifAbsent: () => entry.amountMinor,
        );
        bucket(entry.date)?.expenses += entry.amountMinor;
      } else {
        result.cashIncome += entry.amountMinor;
        bucket(entry.date)?.income += entry.amountMinor;
      }
    }
    return result;
  }

  static const loanCategories = {'cash', 'transfer'};

  final List<ProfitBucket> buckets;
  int creditSales = 0;
  int cashIncome = 0;
  int discounts = 0;
  int expenses = 0;
  int collected = 0;
  int loans = 0;

  /// Expenses by category code.
  final Map<String, int> byCategory = {};

  int get profit => creditSales + cashIncome - discounts - expenses;

  /// Money that came in less money that went out.
  int get netCash => collected + cashIncome - expenses - loans;

  bool get isEmpty =>
      creditSales == 0 &&
      cashIncome == 0 &&
      discounts == 0 &&
      expenses == 0 &&
      collected == 0 &&
      loans == 0;

  List<MapEntry<String, int>> get categoriesBySize =>
      byCategory.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
}
