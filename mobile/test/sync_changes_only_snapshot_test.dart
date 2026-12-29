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
  // Whether the server refuses customer edits, what it lists as archived, and
  // what it was asked to save.
  var refuseEdits = false;
  var twoArchived = false;
  final edits = <Map<String, dynamic>>[];
  final savedEntries = <String>[];

  Map<String, dynamic> customer(String id, num balance) => {
    'kind': 'customer',
    'payload': {
      'id': id,
      'business_id': business,
      'local_display_name': 'Customer $id',
      'local_note': 'Server note',
      'credit_limit': 700,
      'default_due_days': 30,
      'current_balance': balance,
      'is_archived': id == two && twoArchived,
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
    refuseEdits = twoArchived = false;
    edits.clear();
    savedEntries.clear();
    now = DateTime.utc(2026, 12, 19, 10);
    final db = await AppDatabase.instance.database;
    await db.delete('offline_mutations_queue');
    await db.delete('local_ledger_entries');
    await db.delete('local_business_customers');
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
        if (name == 'mutate_customer_profile') {
          if (refuseEdits) {
            return respond({
              'code': '42501',
              'message': 'Owner permission required',
            }, 403);
          }
          final params = jsonDecode(request.body) as Map<String, dynamic>;
          edits.add(params);
          final action = params['p_action'];
          if (action != 'update') twoArchived = action == 'archive';
          return respond({
            switch (action) {
              'archive' => 'archived',
              'restore' => 'restored',
              _ => 'updated',
            }: true,
          });
        }
        if (name == 'create_ledger_entry') {
          final id = (jsonDecode(request.body) as Map)['p_client_request_id'];
          savedEntries.add(id as String);
          return respond(id);
        }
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

  Future<Map<String, dynamic>> customerTwo() async =>
      (await AppDatabase.instance.getCustomerById(two))!;

  Future<String> queueChange(
    Map<String, dynamic> local,
    String action, [
    Map<String, dynamic> profile = const {},
  ]) async {
    await AppDatabase.instance.queueCustomerProfileChange(two, local, {
      'p_business_customer_id': two,
      'p_action': action,
      'p_profile': profile,
    });
    final queue = await AppDatabase.instance.getPendingMutations();
    return queue.last['client_request_id'] as String;
  }

  Future<void> recordDebt(String requestId) =>
      AppDatabase.instance.saveLedgerEntryOptimistic(
        entry: {
          'id': 'entry-$requestId',
          'business_id': business,
          'business_customer_id': two,
          'entry_type': 'debt',
          'direction': 'debit',
          'amount': 60,
          'currency_code': 'YER',
          'description': 'After the edit',
          'occurred_at': '2026-12-19T00:00:00Z',
          'client_request_id': requestId,
          'sync_status': 'pending_insert',
          'created_at': '2026-12-19T00:00:00Z',
        },
        commandType: 'create_ledger_entry',
        payload: {
          'p_business_customer_id': two,
          'p_client_request_id': requestId,
        },
      );

  test('dropping a refused edit brings the server values back and sends the '
      'debts recorded after it', () async {
    const debt = 'f2200000-0000-0000-0000-0000000000d1';
    expect(await engine.triggerSync(), isTrue);
    refuseEdits = true;
    final edit = await queueChange({
      'local_display_name': 'Refused name',
      'local_note': 'Refused note',
      'credit_limit': 5.0,
      'credit_limit_minor': 50000,
      'default_due_days': 1,
    }, 'update');
    await recordDebt(debt);
    expect(await engine.triggerSync(), isFalse);
    expect(savedEntries, isEmpty);
    expect((await customerTwo())['local_display_name'], 'Refused name');
    expect(await balances(), {one: 100, two: 100});

    // The debt itself is fine: only the edit can be dropped.
    await expectLater(
      AppDatabase.instance.discardDeadLetterMutation(debt),
      throwsStateError,
    );
    await AppDatabase.instance.discardDeadLetterMutation(edit);
    expect(await balances(), {one: 100, two: 100});
    await engine.triggerSync();

    expect(savedEntries, [debt]);
    expect(snapshotRequests.last.containsKey('p_changes_only'), isFalse);
    final restored = await customerTwo();
    expect(restored['local_display_name'], 'Customer $two');
    expect(restored['local_note'], 'Server note');
    expect(restored['credit_limit'], 700);
    expect(restored['credit_limit_minor'], 7000000);
    expect(restored['default_due_days'], 30);
    expect(restored['sync_status'], 'synced');
    expect(await AppDatabase.instance.getDeadLetterCount(), 0);
  });

  test('dropping a refused archive lists the customer again at once', () async {
    await engine.triggerSync();
    refuseEdits = true;
    final archive = await queueChange({'is_archived': 1}, 'archive');
    await engine.triggerSync();
    expect((await customerTwo())['is_archived'], 1);
    await AppDatabase.instance.discardDeadLetterMutation(archive);
    expect((await customerTwo())['is_archived'], 0);
  });

  test('a customer edit still being sent cannot be dropped', () async {
    await engine.triggerSync();
    final edit = await queueChange({'local_note': 'x'}, 'update');
    await expectLater(
      AppDatabase.instance.discardDeadLetterMutation(edit),
      throwsStateError,
    );
  });

  test('a queued restore survives a download that still says archived, '
      'then reaches the server', () async {
    twoArchived = true;
    await engine.triggerSync();
    expect((await customerTwo())['is_archived'], 1);
    final restore = await queueChange({'is_archived': 0}, 'restore');
    final db = await AppDatabase.instance.database;
    // The restore waits out a temporary failure while the download runs.
    await db.update(
      'offline_mutations_queue',
      {'status': 'failed', 'next_retry_at': '2999-01-01T00:00:00.000'},
      where: 'client_request_id=?',
      whereArgs: [restore],
    );
    await db.delete('local_sync_state');
    await engine.triggerSync();
    expect(edits, isEmpty);
    expect((await customerTwo())['is_archived'], 0);

    await engine.triggerSync(retryNow: true);
    expect(edits.single['p_action'], 'restore');
    expect(twoArchived, isFalse);
    expect(await AppDatabase.instance.getPendingMutationsCount(), 0);
    expect((await customerTwo())['sync_status'], 'synced');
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
    // Rejected with parts, then with changes only; the plain one is served.
    expect(snapshotRequests, hasLength(4));
    expect(snapshotRequests.last.containsKey('p_changes_only'), isFalse);
    expect(await balances(), {one: 125, two: 40});

    now = now.add(const Duration(minutes: 5));
    await engine.triggerSync();
    expect(snapshotRequests, hasLength(5));
    expect(snapshotRequests.last.containsKey('p_changes_only'), isFalse);
  });
}
