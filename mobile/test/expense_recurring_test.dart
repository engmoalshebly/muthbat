import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/expenses/data/expense_book.dart';
import 'package:muthbat/features/expenses/data/expense_summary.dart';

int m(num v) => (v * 10000).round();
DateTime d(int month, int day, [int year = 2026]) =>
    DateTime.utc(year, month, day);
var _next = 0;
String rid() =>
    '00000000-0000-4000-8000-${(_next++).toString().padLeft(12, '0')}';

void main() {
  late BookMap book;
  late DateTime today;
  setUp(() {
    today = d(12, 12);
    book = ExpenseBook.create(currency: 'YER', now: today);
  });

  String bill(
    String name,
    num amount,
    int day, {
    bool paid = false,
    String kind = 'bill',
    String category = 'home',
  }) => ExpenseBook.addPlan(
    book,
    kind: kind,
    name: name,
    minor: m(amount),
    currency: 'YER',
    category: category,
    day: day,
    today: today,
    paidThisMonth: paid,
  );
  void have(num amount) => ExpenseBook.setBalance(
    book,
    requestId: rid(),
    minor: m(amount),
    currency: 'YER',
    today: today,
  );
  void spend(num amount, String category) => ExpenseBook.addExpense(
    book,
    requestId: rid(),
    minor: m(amount),
    currency: 'YER',
    category: category,
    day: today,
    today: today,
  );
  List<BookMap> duesOf(String plan) {
    ExpenseBook.fillDues(book, today);
    return ExpenseBook.dues(book).where((x) => x['plan_id'] == plan).toList()
      ..sort((a, b) => '${a['month']}'.compareTo('${b['month']}'));
  }

  BookMap due(String plan, String month) =>
      duesOf(plan).singleWhere((x) => x['month'] == month);
  String pay(BookMap due, num amount, {bool complete = false}) =>
      ExpenseBook.settleDue(
        book,
        due['id'] as String,
        requestId: rid(),
        minor: m(amount),
        day: today,
        today: today,
        complete: complete,
      );
  void edit(String plan, {num amount = 99, int day = 20, String? name}) =>
      ExpenseBook.editPlan(
        book,
        plan,
        name: name ?? 'جديد',
        minor: m(amount),
        category: 'home',
        day: day,
        today: today,
      );
  ExpenseSummary sum() {
    ExpenseBook.fillDues(book, today);
    ExpenseBook.validate(book);
    return ExpenseSummary.of(book, currency: 'YER', month: today, today: today);
  }

  test('the example in the design', () {
    today = d(12, 1);
    have(150000);
    final rent = bill('إيجار', 40000, 1);
    pay(due(rent, '2026-12'), 40000);
    today = d(12, 12);
    spend(22000, 'food');
    spend(13000, 'transport');
    bill('كهرباء', 10000, 18);
    bill('قسط', 15000, 10);
    final s = sum();
    expect(s.spent, m(75000));
    expect(s.reserved, m(25000));
    expect(s.balance, m(75000));
    expect(s.available, m(50000));
    expect(s.daysLeft, 20);
    expect(s.perDay, m(2500));
    expect(s.dues.map((x) => x['name']), ['إيجار', 'قسط', 'كهرباء']);
    expect(s.byCategory['home'], m(40000));
  });

  test('without a balance bills are still shown', () {
    bill('كهرباء', 10000, 18);
    bill('قسط', 15000, 10);
    expect(sum().reserved, m(25000));
    expect(sum().available, isNull);
  });

  test('day 31 falls on the last day', () {
    final rent = bill('إيجار', 5, 31);
    expect(due(rent, '2026-12')['due_on'], '2026-12-31');
    today = d(1, 10, 2027);
    expect(due(rent, '2027-02')['due_on'], '2027-02-28');
  });

  test('a passed day asks about this month', () {
    final owed = bill('إيجار', 5, 1);
    final paid = bill('نت', 5, 1, paid: true);
    expect(duesOf(owed).first['due_on'], '2026-12-01');
    expect(duesOf(paid).first['due_on'], '2027-01-01');
    expect(sum().reserved, m(5));
  });

  test('filling twice adds nothing', () {
    final rent = bill('إيجار', 5, 1);
    final count = duesOf(rent).length;
    expect(duesOf(rent), hasLength(count));
    expect(count, 3);
  });

  test('partly paid keeps the rest reserved', () {
    final loan = bill('قسط', 15000, 20);
    pay(due(loan, '2026-12'), 5000);
    expect(sum().reserved, m(10000));
    pay(due(loan, '2026-12'), 1000, complete: true);
    expect(sum().reserved, 0);
    expect(sum().spent, m(6000));
  });

  test('paying more counts what was paid', () {
    have(20000);
    pay(due(bill('كهرباء', 10000, 18), '2026-12'), 12000);
    expect(sum().spent, m(12000));
    expect(sum().reserved, 0);
    expect(sum().available, m(8000));
  });

  test('a paid bill cannot be paid again', () {
    final power = bill('كهرباء', 10, 18);
    pay(due(power, '2026-12'), 10);
    expect(() => pay(due(power, '2026-12'), 10), throwsFormatException);
  });

  test('the same payment sent twice is one', () {
    final power = due(bill('كهرباء', 10, 18), '2026-12');
    final id = rid();
    for (var i = 0; i < 2; i++) {
      ExpenseBook.settleDue(
        book,
        power['id'] as String,
        requestId: id,
        minor: m(10),
        day: today,
        today: today,
      );
    }
    expect(sum().spent, m(10));
  });

  test('postponing to next month frees this month', () {
    final loan = bill('قسط', 15000, 20);
    ExpenseBook.postponeDue(
      book,
      due(loan, '2026-12')['id'] as String,
      d(1, 5, 2027),
      today: today,
    );
    expect(sum().reserved, 0);
    today = d(1, 2, 2027);
    // The postponed one and January's own.
    expect(sum().reserved, m(30000));
    expect(
      () => ExpenseBook.postponeDue(
        book,
        due(loan, '2026-12')['id'] as String,
        d(1, 1, 2027),
        today: today,
      ),
      throwsFormatException,
    );
  });

  test('a bill cancelled for one month is not reserved', () {
    final loan = bill('قسط', 15000, 20);
    ExpenseBook.cancelDue(book, due(loan, '2026-12')['id'] as String);
    expect(sum().reserved, 0);
    expect(duesOf(loan).where((x) => ExpenseBook.isOpen(book, x)), isNotEmpty);
  });

  test('an old unpaid bill stays reserved', () {
    today = d(11, 5);
    bill('إيجار', 700, 10);
    today = d(12, 12);
    expect(sum().reserved, m(1400));
  });

  test('more reserved than money', () {
    have(20000);
    bill('قسط', 25000, 20);
    expect(sum().available, m(-5000));
    expect(sum().perDay, isNull);
  });

  test('editing leaves touched bills alone', () {
    today = d(11, 5);
    final late = bill('متأخر', 10, 10);
    final moved = bill('مؤجل', 10, 20);
    final part = bill('جزئي', 10, 20);
    today = d(12, 12);
    ExpenseBook.postponeDue(
      book,
      due(moved, '2026-12')['id'] as String,
      d(12, 25),
      today: today,
    );
    pay(due(part, '2026-12'), 4);
    for (final id in [late, moved, part]) {
      edit(id);
    }
    expect(due(late, '2026-11')['minor'], m(10));
    expect(due(late, '2026-12')['minor'], m(10));
    expect(due(moved, '2026-12')['minor'], m(10));
    expect(due(moved, '2026-12')['due_on'], '2026-12-25');
    expect(due(part, '2026-12')['minor'], m(10));
    for (final id in [late, moved, part]) {
      expect(due(id, '2027-01')['minor'], m(99));
      expect(due(id, '2027-01')['due_on'], '2027-01-20');
      expect(due(id, '2027-01')['name'], 'جديد');
    }
  });

  test('editing after two closed months keeps old amounts', () {
    today = d(11, 5);
    final rent = bill('إيجار', 10, 10);
    today = d(1, 15, 2027);
    edit(rent, day: 10);
    expect(
      [for (final x in duesOf(rent).take(4)) x['minor']],
      [m(10), m(10), m(10), m(99)],
    );
  });

  test('moving the day to a passed one', () {
    today = d(12, 10);
    final rent = bill('إيجار', 10, 20);
    edit(rent, day: 5);
    expect(due(rent, '2026-12')['due_on'], '2026-12-20');
    expect(due(rent, '2026-12')['minor'], m(99));
    expect(due(rent, '2027-01')['due_on'], '2027-01-05');
    edit(rent, day: 25);
    expect(due(rent, '2026-12')['due_on'], '2026-12-25');
  });

  test('stopping keeps what is owed', () {
    today = d(11, 5);
    final late = bill('متأخر', 10, 10);
    final part = bill('جزئي', 10, 20);
    today = d(12, 12);
    pay(due(part, '2026-12'), 4);
    ExpenseBook.setPlanActive(book, late, false, today: today);
    ExpenseBook.setPlanActive(book, part, false, today: today);
    expect(duesOf(late).map((x) => x['month']), ['2026-11', '2026-12']);
    expect(duesOf(part).map((x) => x['month']), ['2026-11', '2026-12']);
    today = d(3, 1, 2027);
    expect(duesOf(late), hasLength(2));
  });

  test('starting again adds no missed months', () {
    today = d(11, 5);
    final rent = bill('إيجار', 10, 10);
    ExpenseBook.setPlanActive(book, rent, false, today: today);
    today = d(1, 5, 2027);
    ExpenseBook.setPlanActive(book, rent, true, today: today);
    expect(duesOf(rent).first['month'], '2027-01');
    ExpenseBook.setPlanActive(book, rent, false, today: today);
    today = d(1, 15, 2027);
    ExpenseBook.setPlanActive(book, rent, true, today: today);
    expect(duesOf(rent).first['month'], '2027-02');
  });

  test('deleting a payment opens the bill again', () {
    final loan = bill('قسط', 100, 20);
    final payment = pay(due(loan, '2026-12'), 40, complete: true);
    expect(sum().reserved, 0);
    ExpenseBook.deleteOp(book, payment);
    expect(sum().reserved, m(100));
    expect(sum().spent, 0);
  });

  test('regular income counts only when received', () {
    have(1000);
    final salary = bill('راتب', 150000, 1, kind: 'income', category: 'salary');
    expect(sum().balance, m(1000));
    expect(sum().reserved, 0);
    expect(sum().dues, isEmpty);
    expect(sum().expected.single['name'], 'راتب');
    pay(due(salary, '2026-12'), 140000, complete: true);
    expect(sum().balance, m(141000));
    expect(sum().income, m(140000));
    expect(sum().spent, 0);
    expect(sum().expected, isEmpty);
  });

  test('correcting received income does not ask for it again', () {
    final plan = bill('الراتب', 100, 10, kind: 'income', category: 'salary');
    final op = pay(due(plan, '2026-12'), 90, complete: true);
    ExpenseBook.editOp(
      book,
      op,
      minor: m(95),
      day: today,
      today: today,
      note: '',
    );
    expect(ExpenseBook.isOpen(book, due(plan, '2026-12')), isFalse);
    ExpenseBook.deleteOp(book, op);
    expect(ExpenseBook.isOpen(book, due(plan, '2026-12')), isTrue);
  });

  test('a bill needs a name, an amount and a real day', () {
    expect(() => bill('', 5, 1), throwsFormatException);
    expect(() => bill('إيجار', 0, 1), throwsFormatException);
    expect(() => bill('إيجار', 5, 32), throwsFormatException);
    expect(book['plans'], isEmpty);
  });

  test('a changed document is refused', () {
    bill('إيجار', 5, 1);
    ExpenseBook.validate(book);
    for (final change in <void Function(BookMap)>[
      (b) => (b['dues'] as List).first['plan_id'] = 'x',
      (b) => (b['dues'] as List).first['minor'] = -5,
      (b) => (b['plans'] as List).first['day'] = 40,
      (b) => b['ops'] = 'x',
      (b) => b['version'] = 2,
    ]) {
      final copy = ExpenseBook.copy(book);
      change(copy);
      expect(() => ExpenseBook.validate(copy), throwsFormatException);
    }
  });
}
