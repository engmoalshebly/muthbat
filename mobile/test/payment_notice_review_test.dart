import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/features/customer/data/customer_outbox.dart';
import 'package:muthbat/features/customer/data/customer_repository.dart';
import 'package:muthbat/features/merchant/data/merchant_repository.dart';
import 'package:muthbat/features/merchant/data/models/business_customer_model.dart';
import 'package:muthbat/features/merchant/presentation/controllers/merchant_controller.dart';
import 'package:muthbat/features/merchant/presentation/widgets/create_ledger_entry_sheet.dart';
import 'package:muthbat/features/payment_notices/my_payment_notices.dart';
import 'package:muthbat/features/payment_notices/payment_notice_repository.dart';
import 'package:muthbat/features/payment_notices/payment_notice_review_screen.dart';
import 'package:muthbat/features/payment_notices/waiting_payment_notices.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _noticeId = 'f2700000-0000-0000-0000-0000000000a1';
const _shop = 'f2700000-0000-0000-0000-000000000002';
const _customerId = 'f2700000-0000-0000-0000-000000000003';

PaymentNotice _notice({
  String status = 'pending',
  bool hasReceipt = false,
  String? file,
}) => PaymentNotice(
  receiptFileId: file,
  id: _noticeId,
  requestId: 'r1',
  businessCustomerId: _customerId,
  amount: 250.5,
  currencyCode: 'SAR',
  paymentMethod: 'bank_transfer',
  referenceNumber: '7788',
  note: 'من حساب أخي',
  hasReceipt: hasReceipt,
  status: status,
  rejectReason: status == 'rejected' ? 'لم يصلني المبلغ' : null,
  createdAt: DateTime.now(),
);

class _Lists extends PaymentNoticeRepository {
  @override
  Future<List<PaymentNotice>> waiting(String businessId) async => const [];
  @override
  Future<List<PaymentNotice>> answered(String businessId) async => [
    _notice(status: 'rejected'),
  ];
  @override
  Future<String?> localCustomerId(String serverId) async => null;
}

class _Notices extends PaymentNoticeRepository {
  _Notices(this.notice, {this.payment, this.url});
  final LocalPayment? payment;
  final String? url;
  PaymentNotice notice;
  final rejected = <String>[];

  @override
  Future<PaymentNotice?> byId(String id) async => notice;
  @override
  Future<LocalPayment?> localPayment(String id) async => payment;
  @override
  Future<String?> receiptUrl(PaymentNotice notice) async => url;
  @override
  Future<String?> localCustomerId(String serverId) async => 'local-1';
  @override
  Future<void> reject(String id, String reason) async => rejected.add(reason);
  @override
  Future<List<PaymentNotice>> mine(
    String businessCustomerId, {
    bool refresh = true,
  }) async => [notice];
}

class _Merchant extends MerchantRepository {
  _Merchant(this.shop) : super(requestSync: () {});
  final String shop;
  @override
  Future<BusinessCustomerModel?> getCustomer(String customerId) async =>
      BusinessCustomerModel(
        id: 'local-1',
        businessId: shop,
        localDisplayName: 'سالم',
        currencyBalances: const {'SAR': 900},
      );
}

class _Controller extends MerchantController {
  _Controller(super.repository, super.state) : super.forTesting();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await initializeDateFormatting('ar');
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfiNoIsolate;
    final folder = await Directory.systemTemp.createTemp('notice-review-');
    await databaseFactoryFfiNoIsolate.setDatabasesPath(folder.path);
    await AppDatabase.instance.bindAccount(
      'f2700000-0000-0000-0000-000000000001',
    );
  });
  tearDownAll(() => AppDatabase.instance.lockAccount());

  Future<void> pump(
    WidgetTester tester,
    Widget home, {
    String customerShop = _shop,
  }) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final merchant = _Merchant(customerShop);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          merchantRepositoryProvider.overrideWithValue(merchant),
          merchantControllerProvider.overrideWith(
            (ref) => _Controller(
              merchant,
              const MerchantDashboardState(
                businessId: _shop,
                currencyCode: 'YER',
                supportedCurrencies: ['YER', 'SAR'],
              ),
            ),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          builder: (_, child) =>
              Directionality(textDirection: TextDirection.rtl, child: child!),
          home: home,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('the store sees everything sent and confirms on a filled page', (
    tester,
  ) async {
    await pump(
      tester,
      PaymentNoticeReviewScreen(
        noticeId: _noticeId,
        repository: _Notices(_notice(hasReceipt: true)),
      ),
    );
    expect(find.text('سالم'), findsOneWidget);
    expect(find.textContaining('250.5'), findsOneWidget);
    expect(find.textContaining('7788'), findsOneWidget);
    expect(find.textContaining('من حساب أخي'), findsOneWidget);
    expect(find.textContaining('صورة لم تصل بعد'), findsOneWidget);

    await tester.tap(find.text('تأكيد وتسجيل'));
    await tester.pumpAndSettle();
    final sheet = tester.widget<CreateLedgerEntrySheet>(
      find.byType(CreateLedgerEntrySheet),
    );
    expect(sheet.prefill!.noticeId, _noticeId);
    expect(sheet.prefill!.currencyCode, 'SAR');
    expect(find.text('250.5'), findsOneWidget);
    expect(find.text('7788'), findsOneWidget);
    expect(find.text('دين على العميل'), findsNothing, reason: 'payment only');
  });

  testWidgets('a notice to another store is not recorded in the open one', (
    tester,
  ) async {
    await pump(
      tester,
      PaymentNoticeReviewScreen(
        noticeId: _noticeId,
        repository: _Notices(_notice()),
      ),
      customerShop: 'another-shop',
    );
    await tester.tap(find.text('تأكيد وتسجيل'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(CreateLedgerEntrySheet), findsNothing);
    expect(find.textContaining('يخص متجرًا آخر'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
  });

  testWidgets('a refusal sends its reason', (tester) async {
    final notices = _Notices(_notice());
    await pump(
      tester,
      PaymentNoticeReviewScreen(noticeId: _noticeId, repository: notices),
    );
    await tester.tap(find.text('لم يصلني'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), ' ');
    await tester.tap(find.text('إرسال الرد'));
    await tester.pumpAndSettle();
    expect(notices.rejected, isEmpty);
    await tester.enterText(find.byType(TextField), 'الحوالة لم تصل');
    await tester.tap(find.text('إرسال الرد'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(notices.rejected, ['الحوالة لم تصل']);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
  });

  testWidgets('a decided notice offers nothing more to do', (tester) async {
    await pump(
      tester,
      PaymentNoticeReviewScreen(
        noticeId: _noticeId,
        repository: _Notices(_notice(status: 'confirmed')),
      ),
    );
    expect(find.text('تأكيد وتسجيل'), findsNothing);
    expect(find.text('سُجل هذا السداد في حساب العميل.'), findsOneWidget);
  });

  testWidgets('a payment the server refused is not shown as recorded', (
    tester,
  ) async {
    await pump(
      tester,
      PaymentNoticeReviewScreen(
        noticeId: _noticeId,
        repository: _Notices(_notice(), payment: LocalPayment.refused),
      ),
    );
    expect(find.textContaining('لم يقبل الخادم'), findsOneWidget);
    expect(find.text('سُجل هذا السداد في حساب العميل.'), findsNothing);
    expect(find.text('تأكيد وتسجيل'), findsNothing);
  });

  for (final (name, found) in [
    ('r.jpg', find.text('اضغط لعرض الصورة كاملة')),
    ('r.pdf', find.byTooltip('فتح المرفق')),
  ]) {
    testWidgets('the store opens the receipt $name', (tester) async {
      await pump(
        tester,
        PaymentNoticeReviewScreen(
          noticeId: _noticeId,
          repository: _Notices(
            _notice(hasReceipt: true, file: 'f1'),
            url: 'https://example.test/sign/payment_notice/$name?token=a.b/c',
          ),
        ),
      );
      expect(found, findsOneWidget);
      expect(find.textContaining('token'), findsNothing);
    });
  }

  testWidgets('the customer reads why, and the form opens with what is owed', (
    tester,
  ) async {
    await pump(
      tester,
      Scaffold(
        body: MyPaymentNotices(
          businessCustomerId: _customerId,
          balance: 1500,
          actions: CustomerRepository(),
          repository: _Notices(_notice(status: 'rejected')),
        ),
      ),
    );
    expect(find.text('السبب: لم يصلني المبلغ'), findsOneWidget);
    unawaited(
      MyPaymentNotices.report(
        tester.element(find.byType(MyPaymentNotices)),
        businessCustomerId: _customerId,
        businessName: 'بقالة النور',
        currencyCode: 'YER',
        balance: 1500,
        actions: CustomerRepository(),
        repository: _Notices(_notice()),
      ),
    );
    await tester.pumpAndSettle();
    final amount = find.byKey(const Key('notice-amount'));
    expect(tester.widget<TextField>(amount).controller!.text, '1500');
    await tester.enterText(amount, '0');
    await tester.tap(find.text('إرسال البلاغ'));
    await tester.pumpAndSettle();
    expect(find.text('اكتب مبلغًا أكبر من صفر.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the store finds answered notices in their own list', (
    tester,
  ) async {
    await pump(
      tester,
      PaymentNoticesScreen(businessId: 'shop', repository: _Lists()),
    );
    expect(find.text('لا بلاغات بانتظار المراجعة'), findsOneWidget);
    await tester.tap(find.text('السابقة'));
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('لم يقبله المتجر'), findsOneWidget);
    expect(find.text('لا بلاغات بانتظار المراجعة'), findsNothing);
  });

  test('one notice is recorded once on this device', () async {
    final store = AppDatabase.instance;
    final db = await store.database;
    await db.insert('local_businesses', {
      'id': _shop,
      'owner_user_id': store.accountId,
      'name': 'Shop',
      'business_type': 'grocery',
      'currency_code': 'YER',
    });
    await db.insert('local_business_customers', {
      'id': _customerId,
      'business_id': _shop,
      'local_display_name': 'سالم',
    });
    final merchant = MerchantRepository(requestSync: () {});
    Future<void> confirm() => merchant.createLedgerEntry(
      businessId: _shop,
      businessCustomerId: _customerId,
      entryType: 'payment',
      amount: 100,
      description: 'سداد',
      currencyCode: 'YER',
      clientRequestId: _noticeId,
    );
    await confirm();
    await expectLater(confirm(), throwsStateError);
    expect((await store.getCustomerCurrencyBalances(_customerId))['YER'], -100);
    final queued = (await db.query('offline_mutations_queue')).single;
    expect(
      (jsonDecode(queued['payload_json'] as String)
          as Map)['p_client_request_id'],
      _noticeId,
      reason: 'the server ties the payment to the notice by this id',
    );

    final notices = PaymentNoticeRepository();
    expect(await notices.localPayment(_noticeId), LocalPayment.saved);
    await db.update('local_ledger_entries', {'sync_status': 'dead_letter'});
    expect(await notices.localPayment(_noticeId), LocalPayment.refused);
    expect(await notices.localPayment('other'), isNull);
    expect(await notices.localCustomerId(_customerId), _customerId);
    expect(await CustomerOutbox().list(store.accountId!), isEmpty);
  });
}
