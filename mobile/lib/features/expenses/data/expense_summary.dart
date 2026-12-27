import '../../../core/finance/currency_info.dart';
import '../../../core/finance/money.dart';
import 'expense_book.dart';

/// The numbers of one month in one currency.
class ExpenseSummary {
  const ExpenseSummary._({
    required this.spent,
    required this.income,
    required this.reserved,
    required this.balance,
    required this.available,
    required this.perDay,
    required this.daysLeft,
    required this.byCategory,
    required this.dues,
    required this.expected,
    required this.upcoming,
  });

  factory ExpenseSummary.of(
    BookMap book, {
    required String currency,
    required DateTime month,
    required DateTime today,
  }) {
    final startDay = book['month_start_day'] as int;
    final range = monthOf(month, startDay);
    final from = dayText(range.start), to = dayText(range.end);
    final ops = [...ExpenseBook.ops(book)]..sort(ExpenseBook.compareOps);

    var spent = 0, income = 0;
    int? balance;
    final byCategory = <String, int>{};
    for (final op in ops) {
      final minor = op['minor'] as int;
      final day = op['day'] as String;
      final mine = op['currency'] == currency;
      final inMonth = mine && day.compareTo(from) >= 0 && day.compareTo(to) < 0;
      switch (op['kind']) {
        case 'balance' when mine:
          balance = minor;
        case 'expense' when mine:
          if (balance != null) balance -= minor;
          if (inMonth) {
            spent += minor;
            byCategory.update(
              op['category'] as String,
              (v) => v + minor,
              ifAbsent: () => minor,
            );
          }
        case 'income' when mine:
          if (balance != null) balance += minor;
          if (inMonth) income += minor;
        case 'exchange':
          if (balance == null) break;
          if (mine) balance -= minor;
          if (op['to_currency'] == currency) {
            balance += op['to_minor'] as int;
          }
      }
    }

    final now = monthOf(today, startDay);
    final nowEnd = dayText(now.end);
    final current = range.start == now.start;
    var reserved = 0;
    final soon = dayText(today.add(const Duration(days: _soonDays)));
    final dues = <BookMap>[], expected = <BookMap>[], upcoming = <BookMap>[];
    for (final due in ExpenseBook.dues(book)) {
      if (due['currency'] != currency || due['cancelled'] == true) continue;
      final on = due['due_on'] as String;
      final left = ExpenseBook.remaining(book, due);
      final shown =
          (on.compareTo(from) >= 0 && on.compareTo(to) < 0) ||
          (current && left > 0 && on.compareTo(from) < 0);
      if (current && left > 0 && on.compareTo(nowEnd) >= 0) {
        final planned = ExpenseBook.dueDay(
          parseDay('${due['month']}-01'),
          ExpenseBook.plans(
                book,
              ).firstWhere((p) => p['id'] == due['plan_id'])['day']
              as int,
        );
        if (on.compareTo(soon) <= 0 || planned.isBefore(now.end)) {
          upcoming.add(due);
        }
      }
      if (due['kind'] == 'income') {
        if (shown && left > 0) expected.add(due);
      } else {
        if (on.compareTo(nowEnd) < 0) reserved += left;
        if (shown) dues.add(due);
      }
    }
    for (final list in [dues, expected, upcoming]) {
      list.sort(
        (a, b) => (a['due_on'] as String).compareTo(b['due_on'] as String),
      );
    }

    final available = balance == null ? null : balance - reserved;
    final daysLeft = now.end.difference(today).inDays;
    return ExpenseSummary._(
      spent: spent,
      income: income,
      reserved: reserved,
      balance: balance,
      available: available,
      perDay: available == null || available < 0
          ? null
          : _roundDown(available ~/ daysLeft, currency),
      daysLeft: daysLeft,
      byCategory: byCategory,
      dues: dues,
      expected: expected,
      upcoming: upcoming,
    );
  }

  /// How long before a new month its first bills can be paid from here.
  static const _soonDays = 7;

  final int spent, income;

  /// Unpaid bills up to the end of the current month, and older ones.
  final int reserved;

  /// Null until the person says what they have in this currency.
  final int? balance, available;

  /// Null as well when the bills are more than what they have.
  final int? perDay;

  /// Days to the end of the current month, today included.
  final int daysLeft;
  final Map<String, int> byCategory;

  /// Bills of the shown month, and in the current one the older unpaid
  /// ones. Earliest first.
  final List<BookMap> dues;

  /// Regular income that has not been received yet.
  final List<BookMap> expected;

  /// Unpaid bills and income after the current month that are near or were
  /// postponed out of it. Not part of [reserved].
  final List<BookMap> upcoming;

  static int _roundDown(int minor, String currency) {
    var unit = Money.factor;
    for (var i = CurrencyCatalog.forCode(currency).decimalScale; i > 0; i--) {
      unit ~/= 10;
    }
    return minor - minor % unit;
  }
}

/// The currency to open on: the one of the latest entry, then of the latest
/// bill, then the book's own.
String mainCurrency(BookMap book) {
  final ops = ExpenseBook.ops(book);
  if (ops.isNotEmpty) {
    return ops.reduce(
          (a, b) => (a['seq'] as int) > (b['seq'] as int) ? a : b,
        )['currency']
        as String;
  }
  return (ExpenseBook.plans(book).lastOrNull ?? book)['currency'] as String;
}

/// Every currency something was recorded in.
Set<String> currenciesUsed(BookMap book) => {
  for (final op in ExpenseBook.ops(book)) ...[
    op['currency'] as String,
    if (op['to_currency'] != null) op['to_currency'] as String,
  ],
  for (final plan in ExpenseBook.plans(book)) plan['currency'] as String,
};
