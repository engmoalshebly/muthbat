import '../../../core/finance/money.dart';
import 'local_statement_totals.dart';
import 'models/ledger_entry_model.dart';

class ActivityBucket {
  final DateTime start, end;
  int debit = 0, credit = 0;
  ActivityBucket(this.start, this.end);
}

/// Period turnover includes counter-entries, like a statement. Active
/// debt/payment totals exclude cancelled originals and counter-entries.
class PeriodActivity {
  final DateTime start;
  final List<ActivityBucket> buckets;
  int issued = 0, paid = 0, discounts = 0, net = 0, count = 0;
  double? get paymentRatio => issued == 0 ? null : paid * 100 / issued;
  PeriodActivity._(this.start, this.buckets);

  factory PeriodActivity.calculate(
    Iterable<LedgerEntryModel> rows, {
    required String currency,
    required int days,
    required DateTime now,
  }) {
    final today = now.toLocal();
    DateTime day(int offset) =>
        DateTime(today.year, today.month, today.day + offset);
    final start = day(1 - days);
    final buckets = <ActivityBucket>[];
    if (days == 365) {
      var cursor = start;
      while (!cursor.isAfter(today)) {
        final next = DateTime(cursor.year, cursor.month + 1);
        buckets.add(
          ActivityBucket(cursor, next.isAfter(today) ? day(1) : next),
        );
        cursor = next;
      }
    } else {
      final step = days == 7 ? 1 : 5;
      for (var i = 0; i < days; i += step) {
        buckets.add(
          ActivityBucket(day(1 - days + i), day(1 - days + i + step)),
        );
      }
    }
    final result = PeriodActivity._(start, buckets);
    for (final row in rows) {
      if (row.currencyCode.toUpperCase() != currency.toUpperCase() ||
          !LocalStatementTotals.countsInStatement(row.syncStatus))
        continue;
      final date = DateTime.tryParse(row.occurredAt)?.toLocal();
      if (date == null || date.isBefore(start) || date.isAfter(now)) continue;
      final amount = Money.fromNum(row.amount).minorUnits;
      final bucket = buckets.firstWhere((b) => date.isBefore(b.end));
      result.count++;
      if (row.direction == 'credit') {
        bucket.credit += amount;
        result.net -= amount;
      } else {
        bucket.debit += amount;
        result.net += amount;
      }
      if (row.isReversed) continue;
      if (row.entryType == 'debt') result.issued += amount;
      if (row.entryType == 'payment') result.paid += amount;
      if (row.entryType == 'discount') result.discounts += amount;
    }
    return result;
  }
}
