import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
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
  const owner = 'f2100000-0000-0000-0000-000000000001';
  const business = 'f2100000-0000-0000-0000-000000000002';
  const customer = 'f2100000-0000-0000-0000-000000000003';

  late SupabaseClient client;
  late SyncEngine engine;
  final requests = <String>[];
  var online = true;
  var now = DateTime.utc(2026, 12, 19, 10);

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    final folder = await Directory.systemTemp.createTemp('sync-schedule-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
    await AppDatabase.instance.bindAccount(owner);
    await AppDatabase.instance.upsertBusinessCustomer({
      'id': customer,
      'business_id': business,
      'local_display_name': 'Schedule customer',
      'sync_status': 'synced',
    });
  });
  tearDownAll(() async => AppDatabase.instance.lockAccount());

  setUp(() async {
    requests.clear();
    online = true;
    now = DateTime.utc(2026, 12, 19, 10);
    final db = await AppDatabase.instance.database;
    await db.delete('offline_mutations_queue');
    await db.delete('local_ledger_entries');
    await db.delete(
      'local_sync_state',
      where: 'key=?',
      whereArgs: ['currency_catalog_pulled_at'],
    );
    client = SupabaseClient(
      'https://example.test',
      'test-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        http.Response respond(Object? data) => http.Response(
          jsonEncode(data),
          200,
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
        requests.add(name);
        if (name == 'create_ledger_entry') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          return respond(body['p_client_request_id']);
        }
        if (name == 'currencies') {
          return respond([
            {
              'code': 'YER',
              'name': 'Yemeni rial',
              'symbol': 'ر.ي',
              'decimal_scale': 2,
              'is_active': true,
            },
          ]);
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
      isOnline: () async => online,
      now: () => now,
    );
    addTearDown(() async {
      engine.dispose();
      await client.dispose();
    });
  });

  Future<void> recordDebt(String requestId, {String? dependsOn}) =>
      AppDatabase.instance.saveLedgerEntryOptimistic(
        entry: {
          'id': 'entry-$requestId',
          'business_id': business,
          'business_customer_id': customer,
          'entry_type': 'debt',
          'direction': 'debit',
          'amount': 50,
          'currency_code': 'YER',
          'description': 'Offline debt',
          'occurred_at': '2026-12-19T00:00:00Z',
          'client_request_id': requestId,
          'sync_status': 'pending_insert',
          'created_at': '2026-12-19T00:00:00Z',
        },
        commandType: 'create_ledger_entry',
        dependsOnClientRequestId: dependsOn,
        payload: {
          'p_business_customer_id': customer,
          'p_entry_type': 'debt',
          'p_amount': 50,
          'p_client_request_id': requestId,
        },
      );

  bool pulled() => requests.contains('business_members');

  test('the periodic tick downloads updates at most every 3 minutes', () async {
    await engine.runPeriodicTick();
    expect(pulled(), isTrue);

    requests.clear();
    now = now.add(const Duration(minutes: 2));
    await engine.runPeriodicTick();
    expect(requests, isEmpty);

    now = now.add(SyncEngine.kPeriodicPullInterval);
    await engine.runPeriodicTick();
    expect(pulled(), isTrue);
  });

  test('while changes are announced it waits longer', () async {
    engine.liveSince = (_) => now.subtract(const Duration(minutes: 1));
    final since = now;
    await engine.runPeriodicTick();
    engine.liveSince = (_) => since;
    requests.clear();
    now = now.add(const Duration(minutes: 9));
    await engine.runPeriodicTick();
    expect(requests, isEmpty);

    // What waits on the phone does not wait for the download.
    const debt = 'f2100000-0000-0000-0000-0000000000a2';
    await recordDebt(debt);
    await engine.runPeriodicTick();
    expect(requests.first, 'create_ledger_entry');

    requests.clear();
    engine.liveSince = (_) => null;
    now = now.add(SyncEngine.kPeriodicPullInterval);
    await engine.runPeriodicTick();
    expect(pulled(), isTrue);
  });

  test('the regular access check does not restart the wait', () async {
    await engine.runPeriodicTick();
    requests.clear();
    await engine.pauseAndDrain();
    engine.resume();
    await engine.runPeriodicTick();
    expect(requests, isEmpty);
  });

  group('an announced change that could not be downloaded', () {
    setUp(() async {
      final since = now;
      engine.liveSince = (_) => since;
      await engine.runPeriodicTick();
      requests.clear();
      now = now.add(const Duration(minutes: 1));
    });

    Future<void> arrivesSoon() async {
      expect(requests, isEmpty);
      now = now.add(SyncEngine.kPeriodicPullInterval);
      await engine.runPeriodicTick();
      expect(pulled(), isTrue);
    }

    test('during the access check follows within 3 minutes', () async {
      await engine.pauseAndDrain();
      await engine.triggerSync();
      engine.resume();
      await arrivesSoon();
    });

    test('because the network failed follows within 3 minutes', () async {
      online = false;
      await engine.triggerSync();
      online = true;
      await arrivesSoon();
    });

    test('because its sync was stopped follows on the next tick', () async {
      final running = engine.triggerSync();
      await engine.triggerSync();
      await engine.pauseAndDrain();
      await running;
      engine.resume();
      requests.clear();
      await engine.runPeriodicTick();
      expect(pulled(), isTrue);
    });
  });

  test('a due command is sent on the next tick, then updates follow', () async {
    await engine.runPeriodicTick();
    requests.clear();
    const debt = 'f2100000-0000-0000-0000-0000000000a1';
    await recordDebt(debt);

    await engine.runPeriodicTick();

    expect(requests.first, 'create_ledger_entry');
    expect(pulled(), isTrue);
    expect(
      await AppDatabase.instance.getMutationByClientRequestId(debt),
      isNull,
    );
  });

  test('a command that cannot be sent yet causes no downloads', () async {
    await engine.runPeriodicTick();
    requests.clear();
    const parent = 'f2100000-0000-0000-0000-0000000000b1';
    const child = 'f2100000-0000-0000-0000-0000000000b2';
    await AppDatabase.instance.enqueueMutation(
      commandType: 'customer_directory',
      clientRequestId: parent,
      payload: {},
    );
    await AppDatabase.instance.markMutationFailed(
      parent,
      attemptCount: 1,
      error: 'temporary',
      nextRetryAt: DateTime.now().add(const Duration(minutes: 5)),
    );
    await recordDebt(child, dependsOn: parent);

    await engine.runPeriodicTick();

    expect(requests, isEmpty);
    expect(
      (await AppDatabase.instance.getMutationByClientRequestId(
        child,
      ))?['status'],
      'pending',
    );
  });

  test('the currency catalog is refreshed every 6 hours', () async {
    await engine.triggerSync();
    expect(requests.where((r) => r == 'currencies'), hasLength(1));

    now = now.add(const Duration(hours: 5));
    await engine.triggerSync();
    expect(requests.where((r) => r == 'currencies'), hasLength(1));

    now = now.add(const Duration(hours: 1));
    await engine.triggerSync();
    expect(requests.where((r) => r == 'currencies'), hasLength(2));
  });

  test('an explicit sync always downloads updates', () async {
    await engine.triggerSync();
    requests.clear();
    await engine.triggerSync();
    expect(pulled(), isTrue);
  });

  test('nothing runs while the app is in the background', () async {
    await recordDebt('f2100000-0000-0000-0000-0000000000c1');
    engine.didChangeAppLifecycleState(AppLifecycleState.paused);

    expect(await engine.runPeriodicTick(), isFalse);
    expect(requests, isEmpty);
  });
}
