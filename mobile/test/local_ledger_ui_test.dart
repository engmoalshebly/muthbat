import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:muthbat/features/local_ledger/local_ledger_store.dart';
import 'package:muthbat/features/local_ledger/local_ledger_screen.dart';
import 'package:muthbat/features/local_ledger/local_ledger_pdf.dart';
import 'package:muthbat/app/theme/app_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  setUpAll(() => initializeDateFormatting('ar'));

  /// Lets the expenses card on the home tab finish reading its number.
  Future<void> cardRead(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
  }

  testWidgets('local notebook renders without Supabase and opens entry form', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = LocalLedgerStore(
      factory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    addTearDown(() async => (await store.database).close());
    await tester.runAsync(() async {
      await store.create('بقالة الاختبار', 'YER');
      await store.record(
        description: 'قيد اختبار',
        customerName: 'أحمد',
        type: 'debt',
        amount: '50',
      );
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: LocalLedgerScreen(store: store),
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();
    expect(find.text('بقالة الاختبار'), findsOneWidget);
    await tester.tap(find.byTooltip('الحساب'));
    await tester.pumpAndSettle();
    expect(find.text('اسم الدفتر وعملته'), findsOneWidget);
    expect(find.textContaining('الأرصدة •'), findsWidgets);
    expect(find.text('الحركات المسجلة'), findsOneWidget);
    expect(find.text('تفعيل حساب التاجر'), findsNothing);
    await tester.tap(find.byTooltip('رجوع'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('العملاء').last);
    await tester.pumpAndSettle();
    expect(find.text('أحمد'), findsOneWidget);
    expect(find.textContaining('\u206650\u2069 ر.ي'), findsOneWidget);
    await tester.tap(find.text('مسددون'));
    await tester.pumpAndSettle();
    expect(find.text('أحمد'), findsNothing);
    expect(find.text('لا توجد نتائج في هذه القائمة'), findsOneWidget);
    await tester.tap(find.text('الكل'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'غير موجود');
    await tester.pumpAndSettle();
    expect(find.text('أحمد'), findsNothing);
    await tester.enterText(find.byType(TextField), 'أحمد');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('رجوع'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('تسجيل دين'));
    await tester.pumpAndSettle();
    expect(find.text('حفظ الدين'), findsOneWidget);
    tester.view.physicalSize = const Size(320, 640);
    tester.view.viewInsets = const FakeViewPadding(bottom: 240);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await cardRead(tester);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async => (await store.database).close());
  });

  testWidgets('a notebook with several currencies keeps them apart', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = LocalLedgerStore(
      factory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    addTearDown(() async => (await store.database).close());
    late JsonMap doc;
    await tester.runAsync(() async {
      await store.create('دفتر العملات', 'YER');
      final id = await store.record(
        description: 'دين يمني',
        customerName: 'سالم',
        type: 'debt',
        amount: '3000',
      );
      await store.record(
        customerId: id,
        description: 'دين بالسعودي',
        type: 'debt',
        amount: '40',
        currency: 'SAR',
      );
      await store.record(
        customerId: id,
        description: 'دفعة بالسعودي',
        type: 'payment',
        amount: '10',
        currency: 'SAR',
      );
      doc = (await store.current())!;
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: LocalLedgerScreen(store: store),
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();
    await tester.tap(find.text('العملاء').last);
    await tester.pumpAndSettle();
    // The row shows the notebook currency and counts the others; nothing
    // is added across currencies.
    expect(find.textContaining('\u20663,000\u2069 ر.ي'), findsOneWidget);
    expect(find.text('عليه • +1 عملة'), findsOneWidget);
    await tester.tap(find.text('سالم'));
    await tester.pumpAndSettle();
    expect(find.textContaining('\u20663,000\u2069 ر.ي'), findsWidgets);
    expect(find.textContaining('\u206630\u2069 ر.س'), findsWidgets);
    await tester.tap(find.byTooltip('رجوع'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('رجوع'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('التقارير').last);
    await tester.pumpAndSettle();
    expect(find.text('ريال سعودي'), findsWidgets);
    await tester.tap(find.text('ريال سعودي').first);
    await tester.pumpAndSettle();
    // 10 paid against 40 of new SAR debt.
    expect(find.text('الدفعات مقابل الديون الجديدة'), findsOneWidget);
    expect(find.text('25%'), findsWidgets);
    // The phone's back button returns to the notebook home, not out of the app.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('ملخص الدفتر'), findsWidgets);
    expect(find.text('الدفعات مقابل الديون الجديدة'), findsNothing);
    expect(tester.takeException(), isNull);
    final bytes = await tester.runAsync(
      () => localLedgerPdf(doc, JsonMap.from(doc['customers'][0])),
    );
    expect(String.fromCharCodes(bytes!.take(4)), '%PDF');
    await cardRead(tester);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async => (await store.database).close());
  });

  test('Arabic PDF is generated locally using bundled font', () async {
    final store = LocalLedgerStore(
      factory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    await store.create('بقالة مُثبَت', 'YER');
    final id = await store.record(
      customerName: 'أحمد محمد',
      type: 'debt',
      amount: '2500',
      description: 'مواد غذائية',
      category: 'مشتريات المنزل',
    );
    await store.record(
      customerId: id,
      type: 'payment',
      amount: '500',
      description: 'سداد نقدي',
      category: 'دفعات نقدية',
    );
    final doc = (await store.current())!;
    final bytes = await localLedgerPdf(doc, JsonMap.from(doc['customers'][0]));
    expect(String.fromCharCodes(bytes.take(4)), '%PDF');
    expect(bytes.length, greaterThan(1000));
    if (Platform.environment['WRITE_PDF_QA'] == '1') {
      final folder = Directory('../output/pdf');
      await folder.create(recursive: true);
      await File('${folder.path}/local-statement-qa.pdf').writeAsBytes(bytes);
    }
    await (await store.database).close();
  });
}
