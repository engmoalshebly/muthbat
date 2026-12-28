import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/sync/presentation/rejected_operations_screen.dart';

void main() {
  testWidgets('server-rejected operation shows reason and retry action', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: RejectedOperationsScreen(
          loadOperations: () async => [
            {
              'client_request_id': 'a4888888-8888-4888-8888-888888888888',
              'command_type': 'create_ledger_entry',
              'payload_json': '{"p_amount":"12.3400","p_currency_code":"USD"}',
              'last_error': 'المبلغ يتجاوز الحد المسموح',
              'last_error_code': '22023',
            },
          ],
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('عمليات رفضها الخادم'), findsOneWidget);
    expect(find.text('قيد مالي مرفوض'), findsOneWidget);
    expect(find.text('المبلغ يتجاوز الحد المسموح'), findsOneWidget);
    expect(find.text('12.3400 USD'), findsOneWidget);
    expect(find.text('إعادة المحاولة'), findsOneWidget);
    expect(find.text('تجاهل العملية'), findsNothing);
    expect(find.text('حذف من هذا الجهاز'), findsOneWidget);

    await tester.tap(find.text('حذف من هذا الجهاز'));
    await tester.pumpAndSettle();
    expect(find.text('حذف القيد المرفوض من هذا الجهاز؟'), findsOneWidget);
    await tester.tap(find.text('إلغاء'));
    await tester.pumpAndSettle();
    expect(find.text('قيد مالي مرفوض'), findsOneWidget);
  });

  testWidgets(
    'a refused customer edit can be dropped, its waiting debt cannot',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: RejectedOperationsScreen(
            loadOperations: () async => [
              {
                'client_request_id': 'a4888888-8888-4888-8888-888888888881',
                'command_type': 'mutate_customer_profile',
                'payload_json': '{"p_action":"update"}',
                'last_error': 'Owner permission required',
                'last_error_code': '42501',
                'dependent_count': 1,
              },
              {
                'client_request_id': 'a4888888-8888-4888-8888-888888888882',
                'command_type': 'create_ledger_entry',
                'payload_json': '{"p_amount":"10"}',
                'last_error': 'x',
                'last_error_code': 'dependency_failed',
              },
            ],
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('تعديل بيانات عميل مرفوض'), findsOneWidget);
      expect(find.text('هذا التعديل متاح لمالك المتجر فقط.'), findsOneWidget);
      expect(find.text('حذف من هذا الجهاز'), findsNothing);
      await tester.tap(find.text('تجاهل التعديل'));
      await tester.pumpAndSettle();
      expect(find.text('تجاهل تعديل العميل المرفوض؟'), findsOneWidget);
      expect(
        find.textContaining('حد الائتمان المسجل على الخادم'),
        findsOneWidget,
      );
    },
  );

  Map<String, dynamic> reply(String error, String code) => {
    'client_request_id': 'a4888888-8888-4888-8888-888888888883',
    'command_type': 'add_dispute_message',
    'payload_json': '{"p_message":"المبلغ صحيح حسب الفاتورة"}',
    'last_error': error,
    'last_error_code': code,
  };

  Future<void> open(WidgetTester tester, Map<String, dynamic> row) async {
    await tester.pumpWidget(
      MaterialApp(
        home: RejectedOperationsScreen(loadOperations: () async => [row]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets('a reply the role does not allow can only be removed', (
    tester,
  ) async {
    await open(tester, reply('Not authorized as merchant', '42501'));

    expect(find.text('رد على اعتراض مرفوض'), findsOneWidget);
    expect(find.text('المبلغ صحيح حسب الفاتورة'), findsOneWidget);
    // Sending it again cannot succeed, and the reason is already in words.
    expect(find.text('إعادة المحاولة'), findsNothing);
    expect(find.textContaining('رمز الخطأ'), findsNothing);

    await tester.tap(find.widgetWithText(FilledButton, 'حذف الرد'));
    await tester.pumpAndSettle();
    expect(find.text('حذف الرد المرفوض؟'), findsOneWidget);
    await tester.tap(find.text('إلغاء'));
    await tester.pumpAndSettle();
    expect(find.text('رد على اعتراض مرفوض'), findsOneWidget);
  });

  testWidgets('a reply refused for another reason can be sent again', (
    tester,
  ) async {
    await open(tester, reply('something new', 'P0001'));

    expect(find.text('المبلغ صحيح حسب الفاتورة'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'حذف الرد'), findsOneWidget);
    expect(find.text('إعادة المحاولة'), findsOneWidget);
    expect(find.text('رمز الخطأ: P0001'), findsOneWidget);
  });

  testWidgets('a refused operation names the store it was for', (tester) async {
    await open(tester, {
      ...reply('Not authorized as merchant', '42501'),
      'store_name': 'بصمة',
    });
    expect(find.text('المتجر: بصمة'), findsOneWidget);
  });

  testWidgets('a reply for a store that was left says so', (tester) async {
    await open(tester, reply('Not authorized as merchant', '42501'));
    expect(
      find.text('المتجر: متجر غادرته أو لم تعد بياناته على هذا الهاتف'),
      findsOneWidget,
    );
  });

  testWidgets('an unknown store is not called a left one', (tester) async {
    await open(tester, reply('something new', 'P0001'));
    expect(find.textContaining('المتجر:'), findsNothing);
  });
}
