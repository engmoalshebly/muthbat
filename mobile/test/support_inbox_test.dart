import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:muthbat/features/support/data/support_inbox_repository.dart';
import 'package:muthbat/features/support/presentation/account_services_screen.dart';
import 'package:muthbat/features/support/presentation/support_inbox_screen.dart';

class _Inbox implements SupportInboxRepository {
  _Inbox({this.agent = true});
  final bool agent;
  final answers = <(String, String, bool)>[];

  @override
  Future<bool> isAgent() async => agent;

  @override
  Future<List<SupportInboxItem>> load({bool closed = false}) async =>
      closed || answers.isNotEmpty
      ? const []
      : [
          SupportInboxItem(
            id: 'r1',
            kind: 'support',
            status: 'pending',
            message: 'لا يفتح الكشف',
            createdAt: DateTime(2026, 12, 19),
            personName: 'أحمد',
            personPhone: '967700000001',
          ),
          SupportInboxItem(
            id: 'r2',
            kind: 'account_deletion',
            status: 'in_progress',
            message: '',
            createdAt: DateTime(2026, 12, 20),
            response: 'نحتاج تأكيدك',
          ),
        ];

  @override
  Future<void> answer(String id, String response, {required bool close}) async {
    answers.add((id, response, close));
  }
}

class _Services implements AccountServiceRepository {
  @override
  Future<List<AccountServiceRequest>> list() async => const [];
  @override
  Future<String> submit(String kind, String message) async => 'x';
  @override
  Future<Map<String, dynamic>> exportMyData() async => const {};
}

Widget _app(Widget home) => MaterialApp(
  home: Directionality(textDirection: TextDirection.rtl, child: home),
);

void main() {
  setUpAll(() => initializeDateFormatting('ar'));

  testWidgets('the team reads a request and answers it', (tester) async {
    final inbox = _Inbox();
    await tester.pumpWidget(_app(SupportInboxScreen(repository: inbox)));
    await tester.pumpAndSettle();
    expect(find.text('لا يفتح الكشف'), findsOneWidget);
    expect(find.text('دعم فني • بانتظار الرد'), findsOneWidget);
    expect(
      find.text('حذف الحساب • رُد عليه • بانتظار صاحب الطلب'),
      findsOneWidget,
    );
    await tester.tap(find.text('رد').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('إرسال الرد'));
    await tester.pumpAndSettle();
    expect(find.text('اكتب الرد أولًا.'), findsOneWidget);
    expect(inbox.answers, isEmpty);
    await tester.enterText(find.byType(TextField), 'تم الحل');
    await tester.tap(find.text('إرسال الرد'));
    await tester.pumpAndSettle();
    expect(inbox.answers, [('r1', 'تم الحل', true)]);
    expect(find.text('لا توجد طلبات مفتوحة.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('an answered request closes without another reply', (
    tester,
  ) async {
    final inbox = _Inbox();
    await tester.pumpWidget(_app(SupportInboxScreen(repository: inbox)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('رد').last);
    await tester.tap(find.text('رد').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('إغلاق دون رد جديد'));
    await tester.pumpAndSettle();
    expect(inbox.answers, [('r2', '', true)]);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('only the team sees the way into the inbox', (tester) async {
    for (final agent in [true, false]) {
      await tester.pumpWidget(
        _app(
          AccountServicesScreen(
            key: ValueKey(agent),
            repository: _Services(),
            inbox: _Inbox(agent: agent),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('صندوق الدعم'), agent ? findsOneWidget : findsNothing);
    }
  });
}
