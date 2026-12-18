import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/app/router/auth_route_guard.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/features/merchant/data/merchant_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a new entry sends its time as a UTC instant', () async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    final folder = await Directory.systemTemp.createTemp('entry-time-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
    final store = AppDatabase.instance;
    const owner = 'acc00000-0000-0000-0000-000000000001';
    await store.bindAccount(owner);
    final db = await store.database;
    await db.insert('local_businesses', {
      'id': 'business',
      'owner_user_id': owner,
      'name': 'Store',
      'currency_code': 'YER',
    });
    await db.insert('local_business_customers', {
      'id': 'customer',
      'business_id': 'business',
      'local_display_name': 'Customer',
    });
    final before = DateTime.now();
    final entry = await MerchantRepository(requestSync: () {})
        .createLedgerEntry(
          businessId: 'business',
          businessCustomerId: 'customer',
          entryType: 'debt',
          amount: 100,
          description: 'goods',
          currencyCode: 'YER',
        );
    final after = DateTime.now();

    // Without a zone suffix the server reads the device's wall clock as UTC
    // and files the entry hours away from when it happened.
    final queued = (await db.query('offline_mutations_queue')).single;
    final payload = jsonDecode(queued['payload_json'] as String) as Map;
    final sent = payload['p_occurred_at'] as String;
    expect(sent, endsWith('Z'));
    final instant = DateTime.parse(sent);
    expect(
      instant.isBefore(before.subtract(const Duration(seconds: 1))),
      false,
    );
    expect(instant.isAfter(after.add(const Duration(seconds: 1))), false);
    expect(entry.occurredAt, endsWith('Z'));

    await store.lockAccount();
    await folder.delete(recursive: true);
  });

  test('only a provisional business id may turn into a server id', () {
    const server = '6f1c0000-0000-0000-0000-000000000001';
    const other = '6f1c0000-0000-0000-0000-000000000002';
    expect(AuthRouteGuard.isProvisionalPromotion('biz-123', server), true);
    expect(AuthRouteGuard.isProvisionalPromotion(server, other), false);
    expect(AuthRouteGuard.isProvisionalPromotion(server, 'biz-123'), false);
    expect(AuthRouteGuard.isProvisionalPromotion('biz-1', 'biz-2'), false);
  });
}
