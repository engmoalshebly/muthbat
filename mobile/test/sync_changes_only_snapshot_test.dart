import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/sync/sync_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const owner = 'f2200000-0000-0000-0000-000000000001';
  const business = 'f2200000-0000-0000-0000-000000000002';
  const one = 'f2200000-0000-0000-0000-000000000003';
  const two = 'f2200000-0000-0000-0000-000000000004';

  late SupabaseClient client;
  late SyncEngine engine;
  final snapshotRequests = <Map<String, dynamic>>[];
  var serverKnowsChangesOnly = true;
  var balanceOne = 100;
  var now = DateTime.utc(2026, 12, 19, 10);
  List<Map<String, dynamic>> items = [];

  Map<String, dynamic> customer(String id, num balance) => {
    'kind': 'customer',
    'payload': {
      'id': id,
      'business_id': business,
      'local_display_name': 'Customer $id',
      'current_balance': balance,
      'is_archived': false,
      'updated_at': '2026-12-19T00:00:00Z',
    },
  };
  Map<String, dynamic> balance(String id, num amount) => {
    'kind': 'balance',
    'payload': {
      'business_id': business,
      'business_customer_id': id,
      'currency_code': 'YER',
      'current_balance': amount,
      'total_debits': amount,
      'total_credits': 0,
      'entry_count': 1,
    },
  };

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    final folder = await Directory.systemTemp.createTemp('sync-changes-only-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
    await AppDatabase.instance.bindAccount(owner);
  });
  tearDownAll(() async => AppDatabase.instance.lockAccount());

  setUp(() async {
    snapshotRequests.clear();
    serverKnowsChangesOnly = true;
    balanceOne = 100;
    now = DateTime.utc(2026, 12, 19, 10);
    final db = await AppDatabase.instance.database;
    await db.delete('local_customer_currency_balances');
    await db.delete('local_sync_state');
    client = SupabaseClient(
      'https://example.test',
      'test-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        http.Response respond(Object? data, [int status = 200]) =>
            http.Response(
              jsonEncode(data),
              status,
              headers: {'content-type': 'application/json'},
              request: request,
            );
        final name = request.url.path.split('/').last;
        if (name == 'token') {
          String encode(Object value) => base64Url
              .encode(utf8.encode(jsonEncode(value)))
              .replaceAll('=', '');
          final token =
              '${encode({'alg': 'HS256', 'typ': 'JWT'})}.${encode({'sub': owner, 'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600})}.test';
          return respond({
            'access_token': token,
            'refresh_token': 'test-refresh',
            'token_type': 'bearer',
            'expires_in': 3600,
            'user': {
              'id': owner,
              'aud': 'authenticated',
              'role': 'authenticated',
              'created_at': '2026-01-01T00:00:00Z',
              'app_metadata': {},
              'user_metadata': {},
            },
          });
        }
        if (name == 'business_members') {
          return respond([
            {
              'businesses': {
                'id': business,
                'owner_user_id': owner,
                'name': 'Changes-only shop',
                'business_type': 'grocery',
                'currency_code': 'YER',
                'address': 'شارع الزبيري',
                'timezone': 'Asia/Riyadh',
                'created_at': '2026-01-01T00:00:00Z',
              },
            },
          ]);
        }
        if (name == 'begin_merchant_sync_snapshot') {
          final params = jsonDecode(request.body) as Map<String, dynamic>;
          snapshotRequests.add(params);
          final changesOnly = params['p_changes_only'] == true;
          if (changesOnly && !serverKnowsChangesOnly) {
            return respond({
              'code': 'PGRST202',
              'message': 'Could not find the function',
            }, 404);
          }
          final raw = changesOnly
              ? [customer(one, balanceOne), balance(one, balanceOne)]
              : [
                  customer(one, balanceOne),
                  customer(two, 40),
                  balance(one, balanceOne),
                  balance(two, 40),
                ];
          items = [
            for (var i = 0; i < raw.length; i++) {...raw[i], 'ordinal': i + 1},
          ];
          return respond({
            'snapshot_id':
                'f2200000-0000-0000-0000-0000000000${10 + snapshotRequests.length}',
            'item_count': items.length,
            if (serverKnowsChangesOnly) 'complete': !changesOnly,
          });
        }
        if (name == 'read_merchant_sync_snapshot') {
          final after = (jsonDecode(request.body) as Map)['p_after'] as int;
          return respond(
            items.where((r) => (r['ordinal'] as int) > after).toList(),
          );
        }
        if (name == 'customer-contacts') return respond({'contacts': []});
        return respond([]);
      }),
    );
    await client.auth.signInWithPassword(
      email: 'sync@example.test',
      password: 'password',
    );
    engine = SyncEngine.forTesting(
      client: client,
      isOnline: () async => true,
      now: () => now,
    );
    addTearDown(() async {
      engine.dispose();
      await client.dispose();
    });
  });

  Future<Map<String, double>> balances() async {
    final rows = await (await AppDatabase.instance.database).query(
      'local_customer_currency_balances',
    );
    return {
      for (final row in rows)
        row['business_customer_id'] as String: (row['current_balance'] as num)
            .toDouble(),
    };
  }

  test('after a complete snapshot, later pulls ask for changes only', () async {
    expect(await engine.triggerSync(), isTrue);
    expect(snapshotRequests.single.containsKey('p_changes_only'), isFalse);
    expect(await balances(), {one: 100, two: 40});

    balanceOne = 125;
    now = now.add(const Duration(minutes: 5));
    expect(await engine.triggerSync(), isTrue);

    expect(snapshotRequests.last['p_changes_only'], isTrue);
    // The unchanged balance was left out and must not be read as zero.
    expect(await balances(), {one: 125, two: 40});
  });

  test('a pull keeps the store address and timezone', () async {
    expect(await engine.triggerSync(), isTrue);
    final store = (await (await AppDatabase.instance.database).query(
      'local_businesses',
    )).single;
    // Left out, they were wiped locally and the next profile save pushed the
    // blank address and the default timezone back to the server.
    expect(store['address'], 'شارع الزبيري');
    expect(store['timezone'], 'Asia/Riyadh');
  });

  test('a complete snapshot is requested again after 24 hours', () async {
    await engine.triggerSync();
    now = now.add(const Duration(hours: 23));
    await engine.triggerSync();
    expect(snapshotRequests.last['p_changes_only'], isTrue);

    now = now.add(const Duration(hours: 2));
    await engine.triggerSync();
    expect(snapshotRequests.last.containsKey('p_changes_only'), isFalse);
  });

  test('an older server keeps serving the complete snapshot', () async {
    await engine.triggerSync();
    serverKnowsChangesOnly = false;
    balanceOne = 125;
    now = now.add(const Duration(minutes: 5));

    expect(await engine.triggerSync(), isTrue);
    // One rejected changes-only request, then the plain one.
    expect(snapshotRequests, hasLength(3));
    expect(snapshotRequests.last.containsKey('p_changes_only'), isFalse);
    expect(await balances(), {one: 125, two: 40});

    now = now.add(const Duration(minutes: 5));
    await engine.triggerSync();
    expect(snapshotRequests, hasLength(4));
    expect(snapshotRequests.last.containsKey('p_changes_only'), isFalse);
  });
}
