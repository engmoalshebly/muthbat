import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/app/router/app_routes.dart';
import 'package:muthbat/core/services/push_notification_service.dart';
import 'package:muthbat/features/expenses/data/expense_book.dart';
import 'package:muthbat/features/expenses/data/expense_reminders.dart';
import 'package:muthbat/features/notifications/push_open_handler.dart';

void main() {
  late BookMap book;
  final today = DateTime.utc(2026, 12, 12);
  final morning = DateTime(2026, 12, 12, 8);
  setUp(() => book = ExpenseBook.create(currency: 'YER', now: today));

  String plan(
    String name,
    int day, {
    String kind = 'bill',
    int minor = 7770000,
  }) => ExpenseBook.addPlan(
    book,
    kind: kind,
    name: name,
    minor: minor,
    currency: 'YER',
    category: 'other',
    day: day,
    today: today,
  );
  BookMap first(String id) =>
      ExpenseBook.dues(book).firstWhere((due) => due['plan_id'] == id);
  List<ExpenseReminder> list([DateTime? now]) =>
      expenseReminders([book], now ?? morning);
  Iterable<ExpenseReminder> december() =>
      list().where((r) => r.at.year == 2026);

  test('one notice for the bills of a day', () {
    plan('إيجار', 20);
    plan('كهرباء', 20);
    expect(
      [for (final r in december()) (r.at, r.title, r.body)],
      [
        (DateTime(2026, 12, 19, 9), 'التزام غدًا', 'إيجار، كهرباء'),
        (DateTime(2026, 12, 20, 9), 'التزام اليوم', 'إيجار، كهرباء'),
      ],
    );
  });

  test('a regular income is asked about on its day', () {
    plan('الراتب', 25, kind: 'income');
    final notice = december().single;
    expect(notice.at, DateTime(2026, 12, 25, 9));
    expect(notice.title, 'هل استلمت الراتب؟');
    expect(notice.body, 'سجّله ليُضاف إلى ما معك.');
  });

  test('nothing for paid, cancelled or stopped bills', () {
    final paid = plan('مدفوع', 20);
    ExpenseBook.settleDue(
      book,
      first(paid)['id'] as String,
      requestId: 'a',
      minor: 7770000,
      day: today,
      today: today,
    );
    ExpenseBook.cancelDue(book, first(plan('ملغى', 21))['id'] as String);
    ExpenseBook.setPlanActive(book, plan('موقوف', 22), false, today: today);
    expect(december(), isEmpty);
    expect(list().map((r) => r.body), isNot(contains('موقوف')));
  });

  test('a postponed bill moves its notice', () {
    final id = plan('قسط', 20);
    ExpenseBook.postponeDue(
      book,
      first(id)['id'] as String,
      DateTime.utc(2026, 12, 28),
      today: today,
    );
    expect(december().map((r) => r.at.day), [27, 28]);
  });

  test('past times are left out', () {
    plan('اليوم', 12);
    plan('فات', 5);
    expect(december().map((r) => r.body), ['اليوم']);
    expect(
      list(DateTime(2026, 12, 12, 10)).where((r) => r.at.year == 2026),
      isEmpty,
    );
  });

  test('only the next 60 days', () {
    plan('إيجار', 20);
    expect(list().last.at.isBefore(DateTime(2027, 2, 11)), isTrue);
  });

  test('never an amount', () {
    plan('إيجار', 20);
    plan('الراتب', 25, kind: 'income');
    for (final r in list()) {
      expect('${r.title}${r.body}', isNot(contains('777')));
    }
  });

  test('at most 100, nearest first', () {
    for (var i = 0; i < 60; i++) {
      plan('دخل $i', 13 + i % 15, kind: 'income');
    }
    final all = list();
    expect(all, hasLength(100));
    for (var i = 1; i < all.length; i++) {
      expect(all[i].at.isBefore(all[i - 1].at), isFalse);
    }
  });

  testWidgets('tapping a reminder opens the section without an account', (
    tester,
  ) async {
    final key = GlobalKey<NavigatorState>();
    final observer = NotificationRouteObserver();
    final opened = PushNotificationService.instance.expensesOpened;
    addTearDown(() => opened.value = false);
    opened.value = true;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          navigatorKey: key,
          navigatorObservers: [observer],
          initialRoute: AppRoutes.splash,
          onGenerateRoute: (settings) => MaterialPageRoute<void>(
            settings: settings,
            builder: (_) => Text('${settings.name}'),
          ),
          builder: (_, child) => PushOpenHandler(
            navigatorKey: key,
            observer: observer,
            child: child!,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 2));
    expect(find.text(AppRoutes.expenses), findsNothing);
    expect(opened.value, isTrue);

    key.currentState!.pushReplacementNamed(AppRoutes.localLedger);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text(AppRoutes.expenses), findsOneWidget);
    expect(opened.value, isFalse);

    // Already open: not opened a second time, even under a sheet.
    key.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const Text('sheet')),
    );
    await tester.pumpAndSettle();
    opened.value = true;
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('sheet'), findsOneWidget);
    expect(opened.value, isFalse);
  });
}
