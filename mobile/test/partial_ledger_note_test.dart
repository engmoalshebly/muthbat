import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/features/merchant/presentation/widgets/partial_ledger_note.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  const owner = 'e4111111-1111-4111-8111-111111111111';
  const business = 'e4222222-2222-4222-8222-222222222222';

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfiNoIsolate;
    final folder = await Directory.systemTemp.createTemp('partial-note-');
    await databaseFactoryFfiNoIsolate.setDatabasesPath(folder.path);
    await AppDatabase.instance.bindAccount(owner);
    await AppDatabase.instance.database;
  });
  tearDownAll(() async => AppDatabase.instance.lockAccount());

  testWidgets('the note is shown only while entries are missing', (
    tester,
  ) async {
    Future<void> show({required bool hasMore}) async {
      await tester.runAsync(() async {
        await AppDatabase.instance.applyMerchantSnapshot(
          business,
          const [],
          snapshotId: 'e4333333-3333-4333-8333-333333333333',
          hasMore: hasMore,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: PartialLedgerNote(key: UniqueKey(), businessId: business),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();
    }

    await show(hasMore: true);
    expect(find.textContaining('المجاميع غير مكتملة'), findsOneWidget);
    await show(hasMore: false);
    expect(find.byType(Text), findsNothing);
  });
}
