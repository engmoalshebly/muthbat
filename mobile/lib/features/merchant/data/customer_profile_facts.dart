import '../../../core/finance/money.dart';
import 'local_statement_totals.dart';
import 'models/dispute_model.dart';
import 'models/ledger_entry_model.dart';

/// What a store knows about how a customer pays, worked out from the entries
/// on this device.
///
/// Overdue mirrors the server's `business_customer_balances`: every credit
/// settles the oldest debt first, and what is left of the debts due before
/// [today] is overdue. Currencies are never added together.
class CustomerProfileFacts {
  /// By currency, only amounts above zero.
  final Map<String, Money> overdue;
  final LedgerEntryModel? lastPayment;
  final int openDisputes;
  final int closedDisputes;

  const CustomerProfileFacts({
    required this.overdue,
    required this.lastPayment,
    required this.openDisputes,
    required this.closedDisputes,
  });

  /// [disputes] may be the whole store's; only this customer's are counted.
  factory CustomerProfileFacts.from({
    required Iterable<LedgerEntryModel> entries,
    required Iterable<DisputeModel> disputes,
    required DateTime today,
  }) {
    final own = entries.toList();
    final active = [
      for (final entry in own)
        if (!entry.isReversed &&
            entry.entryType != 'reversal' &&
            LocalStatementTotals.countsInStatement(entry.syncStatus))
          entry,
    ]..sort(_oldestFirst);

    final credits = <String, int>{};
    LedgerEntryModel? lastPayment;
    for (final entry in active) {
      if (entry.direction != 'credit') continue;
      credits.update(
        entry.currencyCode,
        (sum) => sum + Money.fromNum(entry.amount).minorUnits,
        ifAbsent: () => Money.fromNum(entry.amount).minorUnits,
      );
      if (entry.entryType == 'payment') lastPayment = entry;
    }

    final startOfToday = DateTime(today.year, today.month, today.day);
    final overdue = <String, int>{};
    for (final entry in active) {
      if (entry.direction != 'debit') continue;
      final amount = Money.fromNum(entry.amount).minorUnits;
      final available = credits[entry.currencyCode] ?? 0;
      final paid = available < amount ? available : amount;
      credits[entry.currencyCode] = available - paid;
      final due = _day(entry.dueDate);
      if (paid == amount || due == null || !due.isBefore(startOfToday)) {
        continue;
      }
      overdue.update(
        entry.currencyCode,
        (sum) => sum + amount - paid,
        ifAbsent: () => amount - paid,
      );
    }

    final ids = {for (final entry in own) entry.id};
    final ownDisputes = disputes.where((d) => ids.contains(d.entryId));
    final open = ownDisputes.where((d) => d.isOpen).length;
    return CustomerProfileFacts(
      overdue: overdue.map((c, v) => MapEntry(c, Money.fromMinorUnits(v))),
      lastPayment: lastPayment,
      openDisputes: open,
      closedDisputes: ownDisputes.length - open,
    );
  }

  static int _oldestFirst(LedgerEntryModel a, LedgerEntryModel b) {
    final first = DateTime.tryParse(a.occurredAt);
    final second = DateTime.tryParse(b.occurredAt);
    final byTime = first == null || second == null
        ? a.occurredAt.compareTo(b.occurredAt)
        : first.compareTo(second);
    return byTime != 0 ? byTime : a.id.compareTo(b.id);
  }

  /// A due date is a calendar day, whatever time a device stored beside it.
  static DateTime? _day(String? value) {
    final parsed = value == null ? null : DateTime.tryParse(value);
    return parsed == null
        ? null
        : DateTime(parsed.year, parsed.month, parsed.day);
  }
}
