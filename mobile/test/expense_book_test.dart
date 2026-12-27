import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/expenses/data/expense_book.dart';
import 'package:muthbat/features/expenses/data/expense_summary.dart';
import 'package:muthbat/features/local_ledger/local_ledger_store.dart';

int m(num v) => (v * 10000).round();
final today = DateTime.utc(2026, 12, 12);
var _next = 0;
String rid() =>
    '00000000-0000-4000-8000-${(_next++).toString().padLeft(12, '0')}';

void main() {
  late BookMap book;
  setUp(() => book = ExpenseBook.create(currency: 'YER', now: today));

  String spend(
    num amount, {
    DateTime? day,
    String category = 'food',
    String currency = 'YER',
    String? id,
  }) => ExpenseBook.addExpense(
    book,
    requestId: id ?? rid(),
    minor: m(amount),
    currency: currency,
    category: category,
    day: day ?? today,
    today: today,
  );
  String have(num amount, {DateTime? on, String currency = 'YER'}) =>
      ExpenseBook.setBalance(
        book,
        requestId: rid(),
        minor: m(amount),
        currency: currency,
        today: on ?? today,
      );
  ExpenseSummary sum([String currency = 'YER', DateTime? month]) {
    ExpenseBook.validate(book);
    return ExpenseSummary.of(
      book,
      currency: currency,
      month: month ?? today,
      today: today,
    );
  }

  test('works without any income or balance', () {
    spend(22000);
    spend(13000, category: 'transport');
    final s = sum();
    expect(s.spent, m(35000));
    expect(s.byCategory, {'food': m(22000), 'transport': m(13000)});
    expect([s.balance, s.available, s.perDay], [null, null, null]);
  });

  test('a balance starts the count from that moment', () {
    have(150000, on: DateTime.utc(2026, 12));
    spend(75000);
    expect(sum().balance, m(75000));
    expect(sum().daysLeft, 20);
  });

  test('an entry dated before the balance changes only its month', () {
    have(100000);
    spend(5000, day: DateTime.utc(2026, 12, 3));
    expect(sum().spent, m(5000));
    expect(sum().balance, m(100000));
  });

  test('on the balance day only later entries count', () {
    spend(1000);
    have(50000);
    spend(2000);
    expect(sum().balance, m(48000));
  });

  test('a second balance replaces the first', () {
    have(100000);
    final second = have(60000);
    expect(sum().balance, m(60000));
    ExpenseBook.deleteOp(book, second);
    expect(sum().balance, m(100000));
    have(0);
    expect(sum().balance, 0);
  });

  test('income adds to what the person has', () {
    have(1000);
    ExpenseBook.addIncome(
      book,
      requestId: rid(),
      minor: m(500),
      currency: 'YER',
      category: 'daily_work',
      day: today,
      today: today,
    );
    expect(sum().balance, m(1500));
    expect(sum().income, m(500));
  });

  test('each currency has its own numbers', () {
    have(1000);
    spend(10, currency: 'SAR');
    expect(sum().balance, m(1000));
    expect(sum('SAR').balance, isNull);
    expect(sum('SAR').spent, m(10));
    expect(currenciesUsed(book), {'YER', 'SAR'});
  });

  test('it opens on the currency of the latest entry', () {
    expect(mainCurrency(book), 'YER');
    spend(10);
    for (final code in ['SAR', 'USD', 'SAR']) {
      spend(10, currency: code);
      expect(mainCurrency(book), code);
    }
  });

  test('an exchange is neither spending nor income', () {
    have(1000, currency: 'SAR');
    final id = ExpenseBook.exchange(
      book,
      requestId: rid(),
      fromMinor: m(100),
      fromCurrency: 'SAR',
      toMinor: m(14000),
      toCurrency: 'YER',
      day: today,
      today: today,
    );
    expect(sum('SAR').balance, m(900));
    expect(sum().balance, isNull);
    for (final s in [sum(), sum('SAR')]) {
      expect([s.spent, s.income], [0, 0]);
    }
    ExpenseBook.editOp(
      book,
      id,
      minor: m(200),
      toMinor: m(28000),
      day: today,
      today: today,
      note: '',
    );
    expect(sum('SAR').balance, m(800));
  });

  test('the same request id is saved once', () {
    final id = rid();
    expect(spend(5, id: id), spend(5, id: id));
    expect(book['ops'], hasLength(1));
  });

  test('editing an old entry changes its month and the balance', () {
    have(1000);
    final id = spend(100);
    ExpenseBook.editOp(
      book,
      id,
      minor: m(300),
      category: 'home',
      day: today,
      today: today,
      note: 'x',
    );
    expect(sum().balance, m(700));
    ExpenseBook.editOp(
      book,
      id,
      minor: m(300),
      category: 'home',
      day: DateTime.utc(2026, 11, 5),
      today: today,
      note: '',
    );
    expect(sum().balance, m(1000));
    expect(sum().spent, 0);
    expect(sum('YER', DateTime.utc(2026, 11, 5)).spent, m(300));
  });

  test('dates are limited', () {
    expect(
      () => spend(1, day: DateTime.utc(2026, 12, 13)),
      throwsFormatException,
    );
    expect(
      () => spend(1, day: DateTime.utc(2024, 12, 11)),
      throwsFormatException,
    );
    spend(1, day: DateTime.utc(2024, 12, 12));
  });

  test('amounts are limited', () {
    expect(() => spend(0), throwsFormatException);
    expect(() => spend(1.555), throwsFormatException);
    spend(1.5, currency: 'SAR');
    expect(ExpenseBook.maxMinor, LocalLedgerStore.maxMinor);
    expect(
      () => ExpenseBook.addExpense(
        book,
        requestId: rid(),
        minor: ExpenseBook.maxMinor + 1,
        currency: 'YER',
        category: 'food',
        day: today,
        today: today,
      ),
      throwsFormatException,
    );
    expect(book['ops'], hasLength(1));
  });

  test('a month can start on another day', () {
    expect(monthOf(today, 25), (
      start: DateTime.utc(2026, 11, 25),
      end: DateTime.utc(2026, 12, 25),
    ));
    expect(monthOf(DateTime.utc(2026, 12, 25), 25), (
      start: DateTime.utc(2026, 12, 25),
      end: DateTime.utc(2027, 1, 25),
    ));
    ExpenseBook.setMonthStart(book, 25);
    expect(sum().daysLeft, 13);
    expect(() => ExpenseBook.setMonthStart(book, 29), throwsFormatException);
  });

  test('days are counted without clock changes', () {
    final late = dayOf(DateTime(2026, 3, 28, 23, 30));
    final early = dayOf(DateTime(2026, 3, 29, 0, 30));
    expect(early.difference(late), const Duration(days: 1));
    expect(parseDay(dayText(early)), early);
  });

  test('a daily amount is rounded down to the currency', () {
    have(100);
    expect(sum().perDay, m(5));
    have(100.5);
    expect(sum().perDay, m(5.02));
  });
}
