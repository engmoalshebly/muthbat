import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/features/customer/data/customer_local_store.dart';
import 'package:muthbat/features/customer/data/customer_repository.dart';
import 'package:muthbat/features/customer/data/models/customer_summary_model.dart';
import 'package:muthbat/features/customer/presentation/widgets/customer_recent_entries.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const owner = 'c2800000-0000-0000-0000-000000000001';

  CustomerBusinessSummary store(String id, String name) =>
      CustomerBusinessSummary(
        businessCustomerId: id,
        businessId: 'business-$id',
        businessName: name,
        currencyCode: 'YER',
        currentBalance: 0,
        entryCount: 0,
      );
  final shops = [
    store('first', 'بقالة الأمانة'),
    store('second', 'متجر النور'),
  ];

  Map<String, dynamic> entry(
    String id,
    String relationship,
    String at, {
    num amount = 100,
    String direction = 'debit',
    String? due,
    String dispute = 'none',
  }) => {
    'id': id,
    'business_customer_id': relationship,
    'entry_type': direction == 'debit' ? 'debt' : 'payment',
    'direction': direction,
    'amount': amount,
    'currency_code': 'YER',
    'description': 'عملية $id',
    'occurred_at': at,
    'due_date': due,
    'dispute_status': dispute,
    'is_reversed': false,
  };

  test(
    'the newest saved entries come from every store, newest first',
    () async {
      SharedPreferences.setMockInitialValues({});
      sqfliteFfiInit();
      AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
      final folder = await Directory.systemTemp.createTemp('customer-recent-');
      await databaseFactoryFfi.setDatabasesPath(folder.path);
      await AppDatabase.instance.bindAccount(owner);
      addTearDown(AppDatabase.instance.lockAccount);
      final local = CustomerLocalStore();
      CustomerReadSnapshot snapshot(
        List<CustomerBusinessSummary> summaries,
        List<Map<String, dynamic>> entries,
      ) => CustomerReadSnapshot(
        customerId: 'customer',
        updatedAt: '2026-12-28T12:00:00Z',
        summaries: summaries,
        requests: const [],
        entries: entries,
      );
      await local.saveHome(owner, snapshot(shops, const []));
      await local.saveLedger(
        owner,
        snapshot(
          [shops[0]],
          [
            entry('a', 'first', '2026-12-20T10:00:00Z'),
            entry('c', 'first', '2026-12-27T10:00:00Z'),
          ],
        ),
        relationship: 'first',
        currency: 'YER',
      );
      await local.saveLedger(
        owner,
        snapshot([shops[1]], [entry('b', 'second', '2026-12-25T10:00:00Z')]),
        relationship: 'second',
        currency: 'YER',
      );
      expect((await local.recent(owner)).map((e) => e['id']), ['c', 'b', 'a']);
      expect((await local.recent(owner, limit: 2)).map((e) => e['id']), [
        'c',
        'b',
      ]);
    },
  );

  Widget page(
    List<Map<String, dynamic>> rows, {
    void Function(CustomerBusinessSummary, Map<String, dynamic>)? onOpen,
  }) => MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: CustomerRecentEntries(
          owner: owner,
          summaries: shops,
          load: (limit) async => rows.take(limit).toList(),
          onOpen: onOpen ?? (_, _) {},
        ),
      ),
    ),
  );

  testWidgets('each entry names its store and opens that store at it', (
    tester,
  ) async {
    CustomerBusinessSummary? opened;
    String? at;
    await tester.pumpWidget(
      page(
        [
          entry(
            'new',
            'second',
            '2026-12-27T10:00:00Z',
            amount: 7350,
            due: '2027-01-15',
          ),
          entry(
            'paid',
            'first',
            '2026-12-26T10:00:00Z',
            direction: 'credit',
            dispute: 'open',
          ),
          // Its store is no longer linked.
          entry('gone', 'removed', '2026-12-25T10:00:00Z'),
        ],
        onOpen: (shop, row) {
          opened = shop;
          at = '${row['id']}';
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('آخر العمليات'), findsOneWidget);
    expect(find.textContaining('متجر النور'), findsOneWidget);
    expect(find.textContaining('بقالة الأمانة'), findsOneWidget);
    expect(find.text('يستحق 2027/01/15'), findsOneWidget);
    expect(find.text('معترض عليه'), findsOneWidget);
    expect(find.text('عملية gone'), findsNothing);
    expect(find.text('عرض المزيد'), findsNothing);

    await tester.tap(find.text('عملية new'));
    expect(opened?.businessCustomerId, 'second');
    expect(at, 'new');
  });

  testWidgets('five are shown until more are asked for', (tester) async {
    await tester.pumpWidget(
      page([
        for (var i = 0; i < 9; i++)
          entry('e$i', 'first', '2026-12-${27 - i}T10:00:00Z'),
      ]),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('عملية e'), findsNWidgets(5));
    await tester.tap(find.text('عرض المزيد'));
    await tester.pumpAndSettle();
    expect(find.textContaining('عملية e'), findsNWidgets(9));
  });

  testWidgets('nothing saved yet shows no part at all', (tester) async {
    await tester.pumpWidget(page(const []));
    await tester.pumpAndSettle();
    expect(find.text('آخر العمليات'), findsNothing);
  });
}
