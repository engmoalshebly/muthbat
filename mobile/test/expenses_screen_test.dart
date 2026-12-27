@Timeout(Duration(minutes: 3))
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:muthbat/features/expenses/data/expense_book.dart';
import 'package:muthbat/features/expenses/data/expense_store.dart';
import 'package:muthbat/features/expenses/data/expense_summary.dart';
import 'package:muthbat/features/expenses/data/expense_table.dart';
import 'package:muthbat/features/expenses/presentation/expense_sheets.dart';
import 'package:muthbat/features/expenses/presentation/expenses_screen.dart';
import 'package:muthbat/features/expenses/presentation/recurring_screen.dart';
import 'package:muthbat/features/local_ledger/local_ledger_store.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uuid/uuid.dart';

void main() {
  late Directory folder;
  late LocalLedgerStore ledger;
  late ExpenseStore store;
  var counter = 0;
  late Database pulse;
  setUpAll(() async {
    sqfliteFfiInit();
    pulse = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await initializeDateFormatting('ar');
  });
  setUp(() async {
    folder = await Directory.systemTemp.createTemp('expenses-screen-');
    ledger = LocalLedgerStore(
      factory: databaseFactoryFfi,
      databasePath: '${folder.path}/store-${counter++}.db',
      viewer: () => null,
    );
    // Opened outside the test's own clock, which would never let it finish.
    await ledger.database;
    store = ExpenseStore(ledger: ledger, clock: () => DateTime(2026, 12, 12));
  });
  tearDownAll(() => pulse.close());
  tearDown(() async {
    await ledger.close();
    await folder.delete(recursive: true);
  });

  /// Lets the real database answer, then draws. Every database shares one
  /// worker, so an answer from [pulse] means it is done with what the screen
  /// asked before, however slow the machine: a fixed wait left a sheet open
  /// over the button that was tapped next.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() async {
        await pulse.rawQuery('SELECT 1');
        await Future<void>.delayed(const Duration(milliseconds: 10));
      });
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  /// Runs [action] in the same clock as the screen, so both share the
  /// database queue without waiting for each other.
  Future<T> run<T>(WidgetTester tester, Future<T> Function() action) async {
    T? result;
    Object? failure;
    var done = false;
    action()
        .then((value) => result = value, onError: (Object e) => failure = e)
        .whenComplete(() => done = true);
    for (var i = 0; !done && i < 200; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    if (failure != null) throw failure!;
    expect(done, isTrue, reason: 'the database did not answer');
    return result as T;
  }

  Future<void> open(
    WidgetTester tester, {
    double scale = 1,
    bool? reminders,
    Widget? home,
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: child!,
          ),
        ),
        home:
            home ??
            ExpensesScreen(
              store: store,
              remindersAllowed: () async => reminders,
            ),
      ),
    );
    await settle(tester);
  }

  Future<T> edit<T>(
    WidgetTester tester,
    T Function(BookMap book, DateTime today) action,
  ) => run(tester, () => store.edit(action));
  Future<BookMap> book(WidgetTester tester) async =>
      (await run(tester, store.books)).first;

  int m(int v) => v * 10000;
  void have(BookMap b, DateTime today, int amount) => ExpenseBook.setBalance(
    b,
    requestId: const Uuid().v4(),
    minor: m(amount),
    currency: 'YER',
    today: today,
  );
  void spend(
    BookMap b,
    DateTime today,
    int amount, {
    String currency = 'YER',
    DateTime? day,
  }) => ExpenseBook.addExpense(
    b,
    requestId: const Uuid().v4(),
    minor: m(amount),
    currency: currency,
    category: 'food',
    day: day ?? today,
    today: today,
  );
  String bill(
    BookMap b,
    DateTime today, {
    int day = 20,
    String kind = 'bill',
    bool paid = false,
  }) => ExpenseBook.addPlan(
    b,
    kind: kind,
    name: kind == 'bill' ? 'كهرباء' : 'الراتب',
    minor: m(10000),
    currency: 'YER',
    category: 'other',
    day: day,
    today: today,
    paidThisMonth: paid,
  );
  ExpenseSummary sum(BookMap b) => ExpenseSummary.of(
    b,
    currency: 'YER',
    month: store.today,
    today: store.today,
  );
  String text(WidgetTester tester, String key) =>
      tester.widget<Text>(find.byKey(Key(key))).data!;
  Finder amount() => find.byKey(const Key('expense-amount'));

  testWidgets('the first expense needs no setup', (tester) async {
    await open(tester);
    await tester.tap(find.text('مصروف'));
    await settle(tester);
    await tester.enterText(amount(), '3000');
    await tester.tap(find.text('حفظ'));
    await settle(tester);
    expect(find.text('صرفت هذا الشهر'), findsOneWidget);
    expect(text(tester, 'expenses-spent'), contains('3,000'));
    expect(find.text('المتاح للصرف'), findsNothing);
    expect(sum(await book(tester)).spent, m(3000));
  });

  testWidgets('a wrong amount is explained and nothing is saved', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('مصروف'));
    await settle(tester);
    await tester.tap(find.text('حفظ'));
    await settle(tester);
    expect(find.text('أدخل مبلغًا صحيحًا'), findsOneWidget);
    expect(await run(tester, store.books), isEmpty);
  });

  testWidgets('writing what you have shows what is left', (tester) async {
    await edit(tester, bill);
    await open(tester);
    await tester.tap(find.textContaining('كم معك الآن؟'));
    await settle(tester);
    await tester.enterText(amount(), '50000');
    await tester.tap(find.text('حفظ'));
    await settle(tester);
    expect(text(tester, 'expenses-available'), contains('40,000'));
    expect(find.textContaining('باقي 20 يومًا'), findsOneWidget);
    expect(find.textContaining('2,000'), findsOneWidget);
  });

  testWidgets('more bills than money is said in words', (tester) async {
    await edit(tester, (b, t) {
      have(b, t, 4000);
      bill(b, t);
    });
    await open(tester);
    expect(find.text('التزاماتك أكثر مما معك بـ'), findsOneWidget);
    expect(text(tester, 'expenses-available'), contains('6,000'));
    expect(find.textContaining('في اليوم'), findsNothing);
  });

  testWidgets('the first income asks what you have now', (tester) async {
    await open(tester);
    Future<void> income() async {
      await tester.tap(find.text('دخل'));
      await settle(tester);
      await tester.enterText(amount(), '700');
      await tester.tap(find.text('حفظ'));
      await settle(tester);
    }

    await income();
    expect(find.text('كم معك الآن؟'), findsOneWidget);
    expect(find.text('اكتبه شاملًا هذا الدخل'), findsOneWidget);
    await tester.tap(find.text('إلغاء'));
    await settle(tester);
    final s = sum(await book(tester));
    expect([s.income, s.balance], [m(700), null]);
    await income();
    expect(find.text('اكتبه شاملًا هذا الدخل'), findsNothing);
  });

  testWidgets('paying a bill', (tester) async {
    await edit(tester, bill);
    await open(tester);
    expect(find.textContaining('باقي عليك'), findsOneWidget);
    expect(find.textContaining('بعد 8 أيام'), findsOneWidget);
    await tester.tap(find.text('دفعت'));
    await settle(tester);
    await tester.tap(find.text('حفظ'));
    await settle(tester);
    expect(find.textContaining('دُفع اليوم'), findsOneWidget);
    expect(find.textContaining('باقي عليك'), findsNothing);
    final s = sum(await book(tester));
    expect([s.reserved, s.spent], [0, m(10000)]);
  });

  testWidgets('paying less asks if it is done', (tester) async {
    await edit(tester, bill);
    await open(tester);
    Future<void> pay(String amountPaid, String answer) async {
      await tester.tap(find.text('دفعت'));
      await settle(tester);
      await tester.enterText(amount(), amountPaid);
      await tester.tap(find.text('حفظ'));
      await settle(tester);
      expect(find.text('هل اكتمل الالتزام؟'), findsOneWidget);
      await tester.tap(find.text(answer));
      await settle(tester);
    }

    await pay('4000', 'لا، بقي منه');
    expect(sum(await book(tester)).reserved, m(6000));
    expect(find.textContaining('دُفع منه'), findsOneWidget);
    await pay('1000', 'نعم، اكتمل');
    expect(sum(await book(tester)).reserved, 0);
    expect(sum(await book(tester)).spent, m(5000));
  });

  testWidgets('received income asks for no completion', (tester) async {
    await edit(tester, (b, t) => bill(b, t, day: 10, kind: 'income'));
    await open(tester);
    await tester.tap(find.text('استلمت'));
    await settle(tester);
    await tester.enterText(amount(), '9000');
    await tester.tap(find.text('حفظ'));
    await settle(tester);
    expect(find.text('هل اكتمل الالتزام؟'), findsNothing);
    expect(find.text('اكتبه شاملًا هذا الدخل'), findsOneWidget);
    expect(sum(await book(tester)).income, m(9000));
    expect(sum(await book(tester)).expected, isEmpty);
  });

  testWidgets('cancelling this month', (tester) async {
    final id = await edit(tester, bill);
    await open(tester);
    await tester.tap(find.text('كهرباء'));
    await settle(tester);
    expect(find.text('أجّل'), findsOneWidget);
    await tester.tap(find.text('إلغاء هذا الشهر'));
    await settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'إلغاء هذا الشهر'));
    await settle(tester);
    final b = await book(tester);
    expect(sum(b).reserved, 0);
    expect(
      ExpenseBook.dues(b).where((d) => d['plan_id'] == id).length,
      greaterThan(1),
    );
  });

  Future<void> addPlan(WidgetTester tester, {int? day}) async {
    await tester.tap(find.text('التزام جديد'));
    await settle(tester);
    await tester.enterText(find.byKey(const Key('plan-name')), 'إيجار');
    await tester.enterText(amount(), '500');
    if (day != null) {
      tester
          .widget<DropdownButton<int>>(find.byType(DropdownButton<int>))
          .onChanged!(day);
      await tester.pump();
    }
    await tester.tap(find.text('حفظ'));
    await settle(tester);
  }

  testWidgets('a bill whose day passed asks about this month', (tester) async {
    await open(
      tester,
      home: RecurringScreen(store: store, bookId: null, currency: 'YER'),
    );
    await addPlan(tester, day: 1);
    expect(find.text('هل دفعت التزام هذا الشهر؟'), findsOneWidget);
    await tester.tap(find.text('لا'));
    await settle(tester);
    expect(sum(await book(tester)).reserved, m(500));
    expect(find.textContaining('يوم 1 من كل شهر'), findsOneWidget);

    // Paid already: nothing for this month.
    await addPlan(tester, day: 2);
    await tester.tap(find.text('نعم'));
    await settle(tester);
    expect(sum(await book(tester)).reserved, m(500));

    await addPlan(tester, day: 20);
    expect(find.text('هل دفعت التزام هذا الشهر؟'), findsNothing);
    expect(sum(await book(tester)).reserved, m(1000));
    await tester.tap(find.byType(Switch).last);
    await settle(tester);
    expect(find.textContaining('متوقف'), findsOneWidget);
    expect(sum(await book(tester)).reserved, m(500));
  });

  testWidgets('a bill of next month can be paid the day before', (
    tester,
  ) async {
    store = ExpenseStore(ledger: ledger, clock: () => DateTime(2026, 12, 31));
    await edit(tester, (b, t) => bill(b, t, day: 1, paid: true));
    await open(tester);
    expect(find.text('كهرباء'), findsOneWidget);
    expect(find.textContaining('غدًا'), findsOneWidget);
    // Next month's money is not set aside yet.
    expect(find.textContaining('باقي عليك'), findsNothing);
    await tester.tap(find.text('دفعت'));
    await settle(tester);
    await tester.tap(find.text('حفظ'));
    await settle(tester);
    expect(sum(await book(tester)).spent, m(10000));
    expect(find.text('دفعت'), findsNothing);
  });

  testWidgets('a bill postponed to next month stays in sight', (tester) async {
    await edit(tester, (b, t) {
      bill(b, t);
      ExpenseBook.postponeDue(
        b,
        ExpenseBook.dues(b).first['id'] as String,
        DateTime.utc(2027, 1, 25),
        today: t,
      );
    });
    await open(tester);
    expect(find.textContaining('بعد 44 يومًا'), findsOneWidget);
    expect(sum(await book(tester)).reserved, 0);
  });

  testWidgets('it opens on the currency the person uses', (tester) async {
    await edit(tester, (b, t) => spend(b, t, 7, currency: 'SAR'));
    await open(tester);
    expect(text(tester, 'expenses-spent'), contains('ر.س'));
    expect(text(tester, 'expenses-spent'), contains('7'));
    expect(find.text('ريال يمني'), findsNothing);
  });

  testWidgets('the first form starts on the notebook currency', (tester) async {
    await run(tester, () => ledger.create('دفتري', 'SAR'));
    await open(tester);
    expect(text(tester, 'expenses-spent'), contains('ر.س'));
    await tester.tap(find.text('مصروف'));
    await settle(tester);
    await tester.enterText(amount(), '40');
    await tester.tap(find.text('حفظ'));
    await settle(tester);
    expect(ExpenseBook.ops(await book(tester)).single['currency'], 'SAR');
  });

  testWidgets('two quick taps save once', (tester) async {
    await open(tester);
    await tester.tap(find.text('مصروف'));
    await settle(tester);
    await tester.enterText(amount(), '3000');
    await tester.tap(find.text('حفظ'));
    await tester.tap(find.text('حفظ'));
    await settle(tester);
    expect(ExpenseBook.ops(await book(tester)), hasLength(1));
  });

  testWidgets('an entry is corrected and deleted', (tester) async {
    await edit(tester, (b, t) => spend(b, t, 100));
    await open(tester);
    final row = find.byWidgetPredicate(
      (w) => w is ListTile && '${w.key}'.contains('op-'),
    );
    await tester.scrollUntilVisible(
      row,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(row);
    await settle(tester);
    await tester.tap(find.text('تعديل'));
    await settle(tester);
    expect(tester.widget<TextField>(amount()).controller!.text, '100');
    await tester.enterText(amount(), '250');
    await tester.tap(find.text('حفظ'));
    await settle(tester);
    expect(sum(await book(tester)).spent, m(250));
    await tester.tap(row);
    await settle(tester);
    await tester.tap(find.text('حذف'));
    await settle(tester);
    expect(find.text('حذف العملية؟'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'حذف'));
    await settle(tester);
    expect(ExpenseBook.ops(await book(tester)), isEmpty);
  });

  testWidgets('exchanging a currency', (tester) async {
    await edit(tester, (b, t) => have(b, t, 14000));
    await open(tester);
    await tester.tap(find.text('المزيد'));
    await settle(tester);
    await tester.tap(find.text('صرف عملة'));
    await settle(tester);
    await tester.enterText(amount(), '14000');
    await tester.enterText(find.byKey(const Key('expense-amount-in')), '100');
    await tester.tap(find.text('حفظ'));
    await settle(tester);
    expect(sum(await book(tester)).balance, 0);
    expect(sum(await book(tester)).spent, 0);
  });

  testWidgets('deleting everything asks first', (tester) async {
    await edit(tester, (b, t) => spend(b, t, 100));
    await open(tester);
    for (final (answer, left) in [('رجوع', 1), ('حذف نهائي', 0)]) {
      await tester.tap(find.text('المزيد'));
      await settle(tester);
      await tester.tap(find.text('حذف بيانات مصروفاتي'));
      await settle(tester);
      await tester.tap(find.text(answer));
      await settle(tester);
      expect(await run(tester, store.books), hasLength(left));
    }
    expect(text(tester, 'expenses-spent'), contains('0'));
  });

  testWidgets('the currency switch shows only when needed', (tester) async {
    await edit(tester, (b, t) => spend(b, t, 100));
    await open(tester);
    expect(find.text('ريال سعودي'), findsNothing);
    await edit(tester, (b, t) => spend(b, t, 7, currency: 'SAR'));
    await settle(tester);
    await tester.tap(find.text('ريال سعودي'));
    await settle(tester);
    expect(text(tester, 'expenses-spent'), contains('7'));
  });

  testWidgets('a past month shows only spent and income', (tester) async {
    await edit(tester, (b, t) {
      have(b, t, 1000);
      bill(b, t);
      spend(b, t, 60, day: DateTime.utc(2026, 11, 3));
    });
    await open(tester);
    expect(find.byKey(const Key('expenses-available')), findsOneWidget);
    await tester.tap(find.byTooltip('الشهر السابق'));
    await settle(tester);
    expect(find.byKey(const Key('expenses-available')), findsNothing);
    expect(text(tester, 'expenses-spent'), contains('60'));
    expect(find.textContaining('محجوز'), findsNothing);
    expect(find.textContaining('باقي عليك'), findsNothing);
    expect(find.textContaining('كم معك'), findsNothing);
    await tester.tap(find.byTooltip('الشهر التالي'));
    await settle(tester);
    expect(find.byKey(const Key('expenses-available')), findsOneWidget);
  });

  testWidgets('two books can both be opened', (tester) async {
    await edit(tester, (b, t) => spend(b, t, 100));
    await run(tester, () async {
      final second = ExpenseBook.create(
        currency: 'YER',
        now: DateTime(2026, 12),
      );
      spend(second, store.today, 900);
      await writeExpenseBook(await ledger.database, second);
    });
    await open(tester);
    expect(text(tester, 'expenses-spent'), contains('100'));
    await tester.tap(find.text('مصروفات الجهاز 2'));
    await settle(tester);
    expect(text(tester, 'expenses-spent'), contains('900'));
    // What is recorded now goes to the one on screen.
    await tester.tap(find.text('مصروف'));
    await settle(tester);
    await tester.enterText(amount(), '50');
    await tester.tap(find.text('حفظ'));
    await settle(tester);
    expect(text(tester, 'expenses-spent'), contains('950'));
  });

  testWidgets('a damaged book says so', (tester) async {
    await run(tester, () async {
      final db = await ledger.database;
      await ensureExpenseTable(db);
      await db.insert('expense_books', {'id': 'broken', 'document': 'x'});
    });
    await open(tester);
    expect(
      find.text('تعذر فتح مصروفاتك. دفتر الديون لم يتأثر.'),
      findsOneWidget,
    );
    expect(find.text('إعادة المحاولة'), findsOneWidget);
  });

  testWidgets('blocked notifications are mentioned once there is a bill', (
    tester,
  ) async {
    await open(tester, reminders: false);
    expect(find.textContaining('الإشعارات مغلقة'), findsNothing);
    await edit(tester, bill);
    await settle(tester);
    expect(find.textContaining('الإشعارات مغلقة'), findsOneWidget);
  });

  testWidgets('large text does not overflow', (tester) async {
    await edit(tester, (b, t) {
      have(b, t, 99999999);
      bill(b, t);
      bill(b, t, day: 5);
      bill(b, t, day: 5, kind: 'income');
      spend(b, t, 1234567);
      spend(b, t, 5, currency: 'SAR');
    });
    for (final scale in [1.0, 1.5]) {
      await open(tester, scale: scale);
      expect(tester.takeException(), isNull);
      for (final sheet in <Widget>[
        ExpenseEntrySheet(store: store, bookId: null, currency: 'YER'),
        BalanceSheet(store: store, bookId: null, currency: 'YER'),
        ExchangeSheet(store: store, bookId: null, currency: 'YER'),
        PlanSheet(store: store, bookId: null, currency: 'YER', kind: 'bill'),
        RecurringScreen(store: store, bookId: null, currency: 'YER'),
      ]) {
        await open(
          tester,
          scale: scale,
          home: Material(child: sheet),
        );
        expect(tester.takeException(), isNull, reason: '$sheet at $scale');
      }
    }
  });
}
