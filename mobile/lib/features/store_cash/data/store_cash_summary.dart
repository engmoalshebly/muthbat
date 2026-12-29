/// Month totals, the comparison with the month before, search and filtering
/// for the store cash page. Pure functions; amounts stay [Money] minor units.
library;

import '../../../core/finance/money.dart';
import 'store_cash_entry.dart';

/// What the page shows of the entries.
class CashFilter {
  const CashFilter({
    required this.month,
    required this.currency,
    this.kind,
    this.category,
    this.paymentMethod,
    this.query = '',
    this.showCancelled = false,
  });

  /// Only the year and month are read.
  final DateTime month;
  final String currency;
  final CashEntryKind? kind;
  final String? category;
  final String? paymentMethod;
  final String query;

  /// Also show cancelled and amended entries.
  final bool showCancelled;

  CashFilter copyWith({
    DateTime? month,
    String? currency,
    CashEntryKind? kind,
    String? category,
    String? paymentMethod,
    String? query,
    bool? showCancelled,
    bool clearKind = false,
    bool clearCategory = false,
    bool clearPaymentMethod = false,
  }) => CashFilter(
    month: month ?? this.month,
    currency: currency ?? this.currency,
    kind: clearKind ? null : kind ?? this.kind,
    category: clearCategory ? null : category ?? this.category,
    paymentMethod: clearPaymentMethod
        ? null
        : paymentMethod ?? this.paymentMethod,
    query: query ?? this.query,
    showCancelled: showCancelled ?? this.showCancelled,
  );
}

/// The totals of one month in one currency.
class CashMonthSummary {
  const CashMonthSummary({
    required this.expenses,
    required this.income,
    required this.expensesChangePercent,
    required this.incomeChangePercent,
    required this.expenseCategories,
  });

  /// In [Money.factor] units.
  final int expenses, income;

  /// Against the month before; null when that month has nothing.
  final int? expensesChangePercent, incomeChangePercent;

  /// Largest first; the percents add up to 100.
  final List<(String category, int minor, int percent)> expenseCategories;
}

bool _inMonth(StoreCashEntry e, DateTime month) =>
    e.date.year == month.year && e.date.month == month.month;

/// The expenses and income among [entries] that count.
(int expenses, int income) _totals(Iterable<StoreCashEntry> entries) {
  var expenses = 0, income = 0;
  for (final e in entries) {
    if (!e.counts) continue;
    if (e.isExpense) {
      expenses += e.amountMinor;
    } else {
      income += e.amountMinor;
    }
  }
  return (expenses, income);
}

/// Rounded half away from zero and held within ±999.
int? _changePercent(int current, int previous) {
  if (previous == 0) return null;
  final change = (current - previous) * 100;
  final rounded = (change.abs() * 2 + previous) ~/ (previous * 2);
  final capped = rounded > 999 ? 999 : rounded;
  return change < 0 ? -capped : capped;
}

List<(String, int, int)> _expenseCategories(Iterable<StoreCashEntry> entries) {
  final sums = <String, int>{};
  var total = 0;
  for (final e in entries) {
    if (!e.counts || !e.isExpense) continue;
    sums[e.category] = (sums[e.category] ?? 0) + e.amountMinor;
    total += e.amountMinor;
  }
  if (total == 0) return const [];
  final sorted = sums.entries.toList()
    ..sort((a, b) {
      final bySize = b.value.compareTo(a.value);
      return bySize != 0 ? bySize : a.key.compareTo(b.key);
    });
  final percents = [for (final c in sorted) c.value * 100 ~/ total];
  // What rounding down left out goes to those that lost the most by it.
  final byLoss = [for (var i = 0; i < sorted.length; i++) i]
    ..sort((a, b) {
      final lost = (sorted[b].value * 100 % total).compareTo(
        sorted[a].value * 100 % total,
      );
      return lost != 0 ? lost : a.compareTo(b);
    });
  final missing = 100 - percents.fold<int>(0, (sum, p) => sum + p);
  for (final i in byLoss.take(missing)) {
    percents[i]++;
  }
  return [
    for (var i = 0; i < sorted.length; i++)
      (sorted[i].key, sorted[i].value, percents[i]),
  ];
}

CashMonthSummary summarizeMonth(
  Iterable<StoreCashEntry> all,
  DateTime month,
  String currency,
) {
  final previousMonth = DateTime(month.year, month.month - 1);
  final ofCurrency = all.where((e) => e.currency == currency).toList();
  final current = ofCurrency.where((e) => _inMonth(e, month)).toList();
  final (expenses, income) = _totals(current);
  final (previousExpenses, previousIncome) = _totals(
    ofCurrency.where((e) => _inMonth(e, previousMonth)),
  );
  return CashMonthSummary(
    expenses: expenses,
    income: income,
    expensesChangePercent: _changePercent(expenses, previousExpenses),
    incomeChangePercent: _changePercent(income, previousIncome),
    expenseCategories: _expenseCategories(current),
  );
}

/// An unsent entry is shown even when cancelled or amended, but still only
/// when it passes the other filters.
List<StoreCashEntry> filterEntries(
  Iterable<StoreCashEntry> all,
  CashFilter filter,
) => [
  for (final e in all)
    if (_inMonth(e, filter.month) &&
        e.currency == filter.currency &&
        (filter.kind == null || e.kind == filter.kind) &&
        (filter.category == null || e.category == filter.category) &&
        (filter.paymentMethod == null ||
            e.paymentMethod == filter.paymentMethod) &&
        (filter.showCancelled || e.unsent || !(e.voided || e.amended)) &&
        matchesQuery(e, filter.query))
      e,
];

/// Tashkeel and tatweel.
final _marks = RegExp('[\u064B-\u0652\u0670\u0640]');
final _alefWithHamza = RegExp('[\u0623\u0625\u0622]');
final _arabicDigit = RegExp('[\u0660-\u0669\u06F0-\u06F9]');
final _amountSeparators = RegExp('[\\s,\u060C\u066C]');
final _plainAmount = RegExp(r'^(\d+\.?\d*|\.\d+)$');

/// Text as it is compared: without case, marks or the hamza on alef, and with
/// Latin digits.
String _fold(String text) => text
    .toLowerCase()
    .replaceAll(_marks, '')
    .replaceAll(_alefWithHamza, '\u0627')
    .replaceAllMapped(_arabicDigit, (m) {
      final code = m[0]!.codeUnitAt(0);
      return '${code - (code >= 0x06F0 ? 0x06F0 : 0x0660)}';
    });

/// Looks in the note, the payee, the category's name and the amount.
bool matchesQuery(StoreCashEntry e, String query) {
  final wanted = _fold(query.trim());
  if (wanted.isEmpty) return true;
  if ([
    e.note,
    e.payee,
    e.categoryLabel,
  ].any((text) => _fold(text).contains(wanted))) {
    return true;
  }
  // U+066B is the Arabic decimal separator.
  final number = wanted
      .replaceAll(_amountSeparators, '')
      .replaceAll('\u066B', '.');
  if (!_plainAmount.hasMatch(number)) return false;
  final amount = Money.fromMinorUnits(e.amountMinor);
  // With a point typed, "12.50" also finds 12.5.
  return amount.toCompactString().contains(number) ||
      (number.contains('.') && amount.toDisplayString().contains(number));
}

/// The newest day first, each day's entries in the order given. The totals
/// leave out what does not count, even when it is shown.
List<(DateTime day, int expenses, int income, List<StoreCashEntry> entries)>
groupByDay(List<StoreCashEntry> shown) {
  final days = <DateTime, List<StoreCashEntry>>{};
  for (final e in shown) {
    final day = DateTime(e.date.year, e.date.month, e.date.day);
    days.putIfAbsent(day, () => []).add(e);
  }
  final newestFirst = days.keys.toList()..sort((a, b) => b.compareTo(a));
  return [
    for (final day in newestFirst)
      () {
        final entries = days[day]!;
        final (expenses, income) = _totals(entries);
        return (day, expenses, income, entries);
      }(),
  ];
}
