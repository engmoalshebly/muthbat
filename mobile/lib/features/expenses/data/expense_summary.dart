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

    const reserved = 0;
    final available = balance == null ? null : balance - reserved;
    final daysLeft = monthOf(today, startDay).end.difference(today).inDays;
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
    );
  }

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

  static int _roundDown(int minor, String currency) {
    var unit = Money.factor;
    for (var i = CurrencyCatalog.forCode(currency).decimalScale; i > 0; i--) {
      unit ~/= 10;
    }
    return minor - minor % unit;
  }
}

/// Every currency something was recorded in, the book's own first.
Set<String> currenciesUsed(BookMap book) => {
  book['currency'] as String,
  for (final op in ExpenseBook.ops(book)) ...[
    op['currency'] as String,
    if (op['to_currency'] != null) op['to_currency'] as String,
  ],
};
