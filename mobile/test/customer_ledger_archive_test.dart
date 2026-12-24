import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/app/theme/app_typography.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/features/merchant/data/merchant_repository.dart';
import 'package:muthbat/features/merchant/data/models/business_customer_model.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_model.dart';
import 'package:muthbat/features/merchant/presentation/controllers/merchant_controller.dart';
import 'package:muthbat/features/merchant/presentation/screens/customer_ledger_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

BusinessCustomerModel _customer(double balance, {bool archived = false}) =>
    BusinessCustomerModel(
      id: 'c1',
      businessId: 'shop',
      localDisplayName: 'سالم',
      currencyBalances: {'YER': balance},
      isArchived: archived,
    );

class _Repository extends MerchantRepository {
  _Repository(this.saved) : super(requestSync: () {});
  BusinessCustomerModel saved;

  @override
  Future<BusinessCustomerModel?> getCustomer(String customerId) async => saved;

  @override
  Future<List<LedgerEntryModel>> getLedgerEntries(
    String businessCustomerId, {
    String? currencyCode,
  }) async => const [];
}

class _Controller extends MerchantController {
  _Controller(super.repository, super.state) : super.forTesting();
  final archived = <String>[];
  final restored = <String>[];

  @override
  Future<bool> archiveCustomer(String customerId) async {
    archived.add(customerId);
    return true;
  }

  @override
  Future<bool> restoreCustomer(String customerId) async {
    restored.add(customerId);
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    // The menu is laid out for this font; the test font is far wider.
    final font = FontLoader(AppTypography.fontFamily);
    for (final name in ['Regular', 'Medium', 'Bold']) {
      font.addFont(rootBundle.load('assets/fonts/Tajawal-$name.ttf'));
    }
    await font.load();
    SharedPreferences.setMockInitialValues({});
    await initializeDateFormatting('ar');
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfiNoIsolate;
    final folder = await Directory.systemTemp.createTemp('ledger-archive-');
    await databaseFactoryFfiNoIsolate.setDatabasesPath(folder.path);
    await AppDatabase.instance.bindAccount(
      'f2410000-0000-0000-0000-000000000001',
    );
  });
  tearDownAll(() => AppDatabase.instance.lockAccount());

  // The screen reads the device database, which needs real time to answer.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<_Controller> open(
    WidgetTester tester,
    _Repository repository,
    BusinessCustomerModel customer,
  ) async {
    final controller = _Controller(
      repository,
      const MerchantDashboardState(businessId: 'shop', isBusinessOwner: true),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          merchantRepositoryProvider.overrideWithValue(repository),
          merchantControllerProvider.overrideWith((ref) => controller),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: CustomerLedgerScreen(customer: customer),
          ),
        ),
      ),
    );
    await settle(tester);
    return controller;
  }

  testWidgets('archiving warns with the balance saved now, not the one shown', (
    tester,
  ) async {
    final repository = _Repository(_customer(0));
    final controller = await open(tester, repository, _customer(0));
    expect(find.text('إضافة عملية'), findsOneWidget);

    repository.saved = _customer(5000);
    await tester.tap(find.byTooltip('خيارات العميل'));
    await settle(tester);
    expect(find.text('استعادة العميل'), findsNothing);
    await tester.tap(find.text('أرشفة العميل'));
    await settle(tester);
    expect(find.text('رصيد هذا العميل غير مسدد'), findsOneWidget);
    expect(find.textContaining('5,000'), findsWidgets);

    await tester.tap(find.text('إلغاء'));
    await settle(tester);
    expect(controller.archived, isEmpty);
  });

  testWidgets('an archived customer offers restoring, not new entries', (
    tester,
  ) async {
    final archived = _customer(5000, archived: true);
    final repository = _Repository(archived);
    final controller = await open(tester, repository, archived);
    expect(find.text('إضافة عملية'), findsNothing);

    await tester.tap(find.byTooltip('خيارات العميل'));
    await settle(tester);
    expect(find.text('أرشفة العميل'), findsNothing);
    repository.saved = _customer(5000);
    await tester.tap(find.text('استعادة العميل'));
    await settle(tester);
    expect(controller.restored, ['c1']);
    expect(find.text('إضافة عملية'), findsOneWidget);

    // Let the notice close.
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
  });
}
