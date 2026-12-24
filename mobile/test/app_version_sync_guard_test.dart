import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/services/app_build_info.dart';
import 'package:muthbat/core/services/app_version_gate.dart';
import 'package:muthbat/core/sync/sync_engine.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// While the server refuses this build, nothing is sent or downloaded: what
/// the merchant records stays queued on the device and goes out after the
/// update.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const owner = 'f7000000-0000-0000-0000-000000000001';
  const business = 'f7000000-0000-0000-0000-000000000002';
  const customer = 'f7000000-0000-0000-0000-000000000003';
  const debt = 'f7000000-0000-0000-0000-0000000000a1';
  const refused = AppVersionPolicy(minBuild: 6110, latestBuild: 6110);

  late SupabaseClient client;
  late SyncEngine engine;
  final requests = <String>[];
  final progress = <SyncProgress>[];
  var now = DateTime.utc(2026, 12, 24, 10);

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    final folder = await Directory.systemTemp.createTemp('version-guard-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
    await AppDatabase.instance.bindAccount(owner);
    await AppDatabase.instance.upsertBusinessCustomer({
      'id': customer,
      'business_id': business,
      'local_display_name': 'Guard customer',
      'sync_status': 'synced',
    });
  });
  tearDownAll(() async => AppDatabase.instance.lockAccount());

  setUp(() async {
    requests.clear();
    progress.clear();
    now = DateTime.utc(2026, 12, 24, 10);
    final db = await AppDatabase.instance.database;
    await db.delete('offline_mutations_queue');
    await db.delete('local_ledger_entries');
    // The installed build is 6109 for every test here.
    AppBuildInfo.debugSetCurrent(
      const AppBuildInfo(versionName: '0.2.25', buildNumber: 6109),
    );
    AppVersionGate.instance.debugSetPolicy(null);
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
      email: 'guard@example.test',
      password: 'password',
    );
    engine = SyncEngine.forTesting(
      client: client,
      isOnline: () async => true,
      now: () => now,
    );
    final listening = engine.progressStream.listen(progress.add);
    addTearDown(() async {
      await listening.cancel();
      engine.dispose();
      await client.dispose();
      AppVersionGate.instance.debugSetPolicy(null);
      AppBuildInfo.debugSetCurrent(AppBuildInfo.unknown);
    });
  });

  Future<void> recordDebt() => AppDatabase.instance.saveLedgerEntryOptimistic(
    entry: {
      'id': 'entry-$debt',
      'business_id': business,
      'business_customer_id': customer,
      'entry_type': 'debt',
      'direction': 'debit',
      'amount': 50,
      'currency_code': 'YER',
      'description': 'Debt on an old build',
      'occurred_at': '2026-12-24T00:00:00Z',
      'client_request_id': debt,
      'sync_status': 'pending_insert',
      'created_at': '2026-12-24T00:00:00Z',
    },
    commandType: 'create_ledger_entry',
    payload: {
      'p_business_customer_id': customer,
      'p_entry_type': 'debt',
      'p_amount': 50,
      'p_client_request_id': debt,
    },
  );

  test('a refused build records locally and sends nothing', () async {
    AppVersionGate.instance.debugSetPolicy(refused);
    await recordDebt();

    expect(await engine.triggerSync(retryNow: true), isFalse);
    await pumpEventQueue();

    expect(requests, isEmpty);
    final queued = await AppDatabase.instance.getMutationByClientRequestId(
      debt,
    );
    expect(queued?['status'], 'pending');
    expect(progress, isNotEmpty);
    expect(progress.last.state, SyncState.error);
    expect(progress.last.lastMessage, 'حدّث التطبيق لتعود المزامنة');
    expect(progress.last.pendingCount, 1);
  });

  test('the queue goes out once the build is accepted again', () async {
    AppVersionGate.instance.debugSetPolicy(refused);
    await recordDebt();
    await engine.triggerSync();
    expect(requests, isEmpty);

    // The update: the same policy, a newer installed build.
    AppBuildInfo.debugSetCurrent(
      const AppBuildInfo(versionName: '0.2.26', buildNumber: 6110),
    );
    await engine.triggerSync();

    expect(requests.first, 'create_ledger_entry');
    expect(requests, contains('business_members'));
    expect(
      await AppDatabase.instance.getMutationByClientRequestId(debt),
      isNull,
    );
  });

  test('timer ticks repeat the notice no more often than a download', () async {
    AppVersionGate.instance.debugSetPolicy(refused);

    await engine.runPeriodicTick();
    await pumpEventQueue();
    expect(progress, hasLength(1));

    now = now.add(SyncEngine.kPeriodicTick);
    await engine.runPeriodicTick();
    await pumpEventQueue();
    expect(progress, hasLength(1));

    now = now.add(SyncEngine.kPeriodicPullInterval);
    await engine.runPeriodicTick();
    await pumpEventQueue();
    expect(progress, hasLength(2));
    expect(requests, isEmpty);
  });

  test(
    'an unknown build and a build only told of an update still sync',
    () async {
      AppVersionGate.instance.debugSetPolicy(
        const AppVersionPolicy(minBuild: 6000, latestBuild: 6110),
      );
      expect(AppVersionGate.instance.status, AppVersionStatus.updateAvailable);
      await engine.triggerSync();
      expect(requests, contains('business_members'));

      requests.clear();
      AppVersionGate.instance.debugSetPolicy(refused);
      AppBuildInfo.debugSetCurrent(AppBuildInfo.unknown);
      await engine.triggerSync();
      expect(requests, contains('business_members'));
    },
  );
}
