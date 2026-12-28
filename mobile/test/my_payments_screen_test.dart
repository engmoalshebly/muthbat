import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/features/customer/data/customer_repository.dart';
import 'package:muthbat/features/customer/data/models/customer_summary_model.dart';
import 'package:muthbat/features/payment_notices/my_payments_screen.dart';
import 'package:muthbat/features/payment_notices/payment_notice_repository.dart';

class _Notices implements PaymentNoticeRepository {
  _Notices(this.notices);
  final List<PaymentNotice> notices;
  int reads = 0;
  @override
  Future<List<PaymentNotice>> mineAll({bool refresh = true}) async {
    reads++;
    return notices;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _Actions implements CustomerRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

CustomerBusinessSummary _account(String id, String name, double balance) =>
    CustomerBusinessSummary(
      businessCustomerId: id,
      businessId: 'b-$id',
      businessName: name,
      currencyCode: 'YER',
      currentBalance: balance,
      entryCount: 1,
    );

PaymentNotice _notice(
  String id,
  String account,
  double amount, {
  String status = 'pending',
  String? reason,
}) => PaymentNotice(
  id: id,
  requestId: id,
  businessCustomerId: account,
  amount: amount,
  currencyCode: 'YER',
  paymentMethod: 'cash',
  createdAt: DateTime(2026, 12, 20),
  status: status,
  rejectReason: reason,
);

void main() {
  Future<_Notices> open(
    WidgetTester tester,
    List<PaymentNotice> notices, {
    List<CustomerBusinessSummary>? accounts,
    Size size = const Size(400, 1600),
    double textScale = 1,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repository = _Notices(notices);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          paymentNoticeRepositoryProvider.overrideWithValue(repository),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: child!,
            ),
          ),
          home: MyPaymentsScreen(
            summaries:
                accounts ??
                [
                  _account('c1', 'بقالة الأمانة', 5000),
                  _account('c2', 'مخبز السعادة', 0),
                ],
            actions: _Actions(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return repository;
  }

  testWidgets('notices of every store, open ones first, each with its store', (
    tester,
  ) async {
    await open(tester, [
      _notice('n1', 'c1', 2000),
      _notice('n2', 'c2', 700, status: 'confirmed'),
      _notice('n3', 'c1', 300, status: 'rejected', reason: 'لم يصل المبلغ'),
    ]);
    expect(find.text('قيد المتابعة'), findsOneWidget);
    expect(find.text('السابقة'), findsOneWidget);
    expect(find.text('بقالة الأمانة'), findsNWidgets(2));
    expect(find.text('مخبز السعادة'), findsOneWidget);
    expect(find.text('بانتظار تأكيد المتجر'), findsOneWidget);
    expect(find.text('أكّده المتجر'), findsOneWidget);
    expect(find.text('السبب: لم يصل المبلغ'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('قيد المتابعة')).dy,
      lessThan(tester.getTopLeft(find.text('السابقة')).dy),
    );
  });

  testWidgets('a notice of a store no longer linked is still listed', (
    tester,
  ) async {
    await open(tester, [_notice('n1', 'gone', 100)]);
    expect(find.text('متجر'), findsOneWidget);
  });

  testWidgets('nothing reported yet says how to report', (tester) async {
    await open(tester, const []);
    expect(find.text('لا توجد بلاغات سداد بعد'), findsOneWidget);
    expect(find.text('أبلغ عن سداد'), findsOneWidget);
  });

  testWidgets('with several accounts, reporting asks which store first', (
    tester,
  ) async {
    await open(tester, const []);
    await tester.tap(find.text('أبلغ عن سداد'));
    await tester.pumpAndSettle();
    expect(find.text('لأي متجر سددت؟'), findsOneWidget);
    expect(find.text('بقالة الأمانة'), findsOneWidget);
    expect(find.textContaining('عليك'), findsOneWidget);
    expect(find.textContaining('الحساب خالص'), findsOneWidget);
  });

  testWidgets('no linked store: nothing to report to', (tester) async {
    await open(tester, const [], accounts: const []);
    expect(find.text('أبلغ عن سداد'), findsNothing);
  });

  testWidgets('large text on a narrow phone does not overflow', (tester) async {
    await open(
      tester,
      [
        _notice('n1', 'c1', 2000000),
        _notice('n3', 'c1', 300, status: 'rejected', reason: 'لم يصل المبلغ'),
      ],
      size: const Size(320, 1400),
      textScale: 1.5,
    );
    expect(tester.takeException(), isNull);
  });
}
