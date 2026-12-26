import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/features/merchant/data/merchant_api_exception.dart';
import 'package:muthbat/features/merchant/data/merchant_repository.dart';
import 'package:muthbat/features/merchant/data/models/business_customer_model.dart';
import 'package:muthbat/features/merchant/presentation/widgets/edit_customer_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _account = 'a1950000-0000-4000-8000-000000000001';
const _serverId = 'b1950000-0000-4000-8000-000000000002';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // The customer screen opened before the first sync, so it still holds the
  // id the device made up.
  group('a customer synced while its screen is open', () {
    late Directory folder;
    late AppDatabase store;
    late MerchantRepository repository;
    late String screenId;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      sqfliteFfiInit();
      AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
      folder = await Directory.systemTemp.createTemp('credit-limit-');
      await databaseFactoryFfi.setDatabasesPath(folder.path);
      store = AppDatabase.instance;
      await store.bindAccount(_account);
      repository = MerchantRepository(requestSync: () {});
      final customer = await repository.addCustomer(
        businessId: 'business-1',
        localDisplayName: 'Test customer',
        phone: '+99900000001',
        creditLimit: 5000,
      );
      screenId = customer.id;
      final queued = await store.getPendingMutations();
      await store.reconcileCustomerId(localId: screenId, serverId: _serverId);
      await store.removeMutation(queued.single['client_request_id'] as String);
    });

    tearDown(() async {
      await store.lockAccount();
      await folder.delete(recursive: true);
    });

    Future<void> entry(String type, double amount) =>
        repository.createLedgerEntry(
          businessId: 'business-1',
          businessCustomerId: screenId,
          entryType: type,
          amount: amount,
          description: 'Goods',
          currencyCode: 'YER',
        );
    Matcher overLimit() => throwsA(
      isA<MerchantApiException>().having(
        (e) => e.code,
        'code',
        'credit_limit_exceeded',
      ),
    );
    Future<List<Map<String, Object?>>> rows(String table) async =>
        (await store.database).query(table);

    test('is still held to its credit limit', () async {
      await expectLater(entry('debt', 6000), overLimit());
      expect(await rows('local_ledger_entries'), isEmpty);
      expect(await store.getPendingMutations(), isEmpty);

      await entry('debt', 4000);
      await expectLater(
        entry('debt', 1001),
        throwsA(
          isA<MerchantApiException>().having(
            (e) => e.message,
            'message',
            allOf(contains('عليه الآن 4000'), contains('المتاح الآن 1000')),
          ),
        ),
      );
      await entry('payment', 500);
      await entry('debt', 1500);
      await expectLater(entry('debt', 1), overLimit());
    });

    test('gets its entries, balance and commands under its own id', () async {
      await entry('debt', 2000);
      await repository.applyCustomerDiscount(
        businessId: 'business-1',
        businessCustomerId: screenId,
        amount: 300,
        description: 'Discount',
        currencyCode: 'YER',
      );
      expect(
        (await rows(
          'local_ledger_entries',
        )).map((row) => row['business_customer_id']),
        [_serverId, _serverId],
      );
      final balance = (await rows('local_customer_currency_balances')).single;
      expect(balance['business_customer_id'], _serverId);
      expect(balance['current_balance'], 1700);
      final commands = await store.getPendingMutations();
      expect(commands, hasLength(2));
      for (final command in commands) {
        final payload = jsonDecode(command['payload_json'] as String) as Map;
        expect(payload['p_business_customer_id'], _serverId);
      }
      // Sent days later, the discount still belongs to the day it was given.
      final sent = jsonDecode(commands.last['payload_json'] as String) as Map;
      final saved = (await rows(
        'local_ledger_entries',
      )).firstWhere((row) => row['entry_type'] == 'discount');
      expect(sent['p_occurred_at'], saved['occurred_at']);
      expect(sent['p_occurred_at'], endsWith('Z'));
    });

    test('can have its limit raised, then removed', () async {
      Future<void> limit(double? value) => repository.updateCustomer(
        customerId: screenId,
        displayName: 'Test customer',
        creditLimit: value,
      );
      await expectLater(entry('debt', 6000), overLimit());
      await limit(7000);
      await entry('debt', 6000);
      await expectLater(entry('debt', 1001), overLimit());
      await limit(null);
      await entry('debt', 50000);
      // Clearing must reach the server as an explicit null, not a missing key.
      final last = (await rows(
        'offline_mutations_queue',
      )).lastWhere((row) => row['command_type'] == 'mutate_customer_profile');
      final cleared =
          (jsonDecode(last['payload_json'] as String) as Map)['p_profile']
              as Map;
      expect(cleared.containsKey('credit_limit'), isTrue);
      expect(cleared['credit_limit'], isNull);
      final first = (await store.getPendingMutations()).first;
      expect(first['local_ref_id'], _serverId);
      final payload = jsonDecode(first['payload_json'] as String) as Map;
      expect(payload['p_business_customer_id'], _serverId);
      expect((payload['p_profile'] as Map)['credit_limit'], 7000);
    });
  });

  group('the edit dialog', () {
    Future<List<CustomerEdit?>> open(
      WidgetTester tester, {
      double? limit = 5000,
      Map<String, double> balances = const {},
    }) async {
      final results = <CustomerEdit?>[];
      final customer = BusinessCustomerModel.fromMap({
        'id': _serverId,
        'business_id': 'business-1',
        'local_display_name': 'Test customer',
        'credit_limit': limit,
        'link_status': 'unlinked',
        'created_at': '2026-12-23T00:00:00Z',
        'updated_at': '2026-12-23T00:00:00Z',
      }, balances);
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async =>
                  results.add(await EditCustomerDialog.open(context, customer)),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return results;
    }

    final field = find.widgetWithText(TextFormField, 'الحد الائتماني');
    Future<void> save(WidgetTester tester) async {
      await tester.tap(find.text('حفظ'));
      await tester.pumpAndSettle();
    }

    testWidgets('shows the limit and keeps it when left alone', (tester) async {
      final results = await open(tester);
      expect(find.text('5000'), findsOneWidget);
      await save(tester);
      expect(results.single!.creditLimit, 5000);
      expect(results.single!.name, 'Test customer');
    });

    testWidgets('takes Arabic digits and separators', (tester) async {
      final results = await open(tester);
      await tester.enterText(field, '٧٬٥٠٠٫٥');
      await save(tester);
      expect(results.single!.creditLimit, 7500.5);
    });

    testWidgets('reads a comma as the decimal point it is', (tester) async {
      final results = await open(tester);
      await tester.enterText(field, '12,5');
      await save(tester);
      expect(results.single!.creditLimit, 12.5);
    });

    testWidgets('fits a narrow phone', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await open(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('حفظ').hitTestable(), findsOneWidget);
    });

    testWidgets('warns when the limit is not above what is owed', (
      tester,
    ) async {
      final results = await open(tester, balances: {'YER': 4500, 'SAR': 20});
      final warning = find.textContaining('لن يُقبل عليه دين جديد');
      expect(warning, findsNothing);
      await tester.enterText(field, '1000');
      await tester.pump();
      expect(warning, findsOneWidget);
      expect(find.textContaining('4,500'), findsOneWidget);
      await tester.enterText(field, '10000');
      await tester.pump();
      expect(warning, findsNothing);
      await tester.enterText(field, '1000');
      await tester.pump();
      await save(tester);
      expect(results.single!.creditLimit, 1000, reason: 'still allowed');
    });

    testWidgets('an empty limit means none', (tester) async {
      final results = await open(tester);
      await tester.enterText(field, '');
      await save(tester);
      expect(results.single!.creditLimit, isNull);
    });

    testWidgets('refuses what is not an amount and stays open', (tester) async {
      final results = await open(tester, limit: null);
      await tester.enterText(field, '1.2.3');
      await save(tester);
      expect(find.text('أدخل مبلغًا صحيحًا غير سالب'), findsOneWidget);
      expect(results, isEmpty);
    });
  });
}
