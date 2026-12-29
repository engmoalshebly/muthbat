import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/sync/sync_engine.dart';
import 'package:muthbat/features/merchant/data/merchant_api_exception.dart';
import 'package:muthbat/features/merchant/data/merchant_repository.dart';
import 'package:muthbat/features/merchant/data/models/statement_model.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// A store too large for one snapshot arrives in parts.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const owner = 'e3111111-1111-4111-8111-111111111111';
  const business = 'e3222222-2222-4222-8222-222222222222';
  const customer = 'e3333333-3333-4333-8333-333333333333';
  const total = 7, partSize = 3;

  late SupabaseClient client;
  late SyncEngine engine;
  final begins = <Map<String, dynamic>>[];
  final released = <String>[];
  var held = <String>{};
  var items = <Map<String, dynamic>>[];
  var failBegin = 0;
  var emptyForever = false;
  var oldServer = false;
  int? reversalOf;

  String entryId(int i) =>
      'e3aaaaaa-aaaa-4aaa-8aaa-${i.toString().padLeft(12, '0')}';
  Map<String, dynamic> entry(int i) => {
    'kind': 'entry',
    'payload': {
      'id': entryId(i),
      'business_id': business,
      'business_customer_id': customer,
      'customer_id': customer,
      'entry_type': reversalOf != null && i == total ? 'reversal' : 'debt',
      'direction': reversalOf != null && i == total ? 'credit' : 'debit',
      'amount': 10,
      'currency_code': 'YER',
      'description': 'دين $i',
      'occurred_at': '2026-12-0${i}T10:00:00Z',
      'created_at': '2026-12-0${i}T10:00:00Z',
      'client_request_id': entryId(i),
      'created_by_user_id': owner,
      'confirmation_status': 'not_available',
      'dispute_status': 'none',
      'is_reversed': i == reversalOf,
    },
  };

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    final folder = await Directory.systemTemp.createTemp('sync-large-store-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
    await AppDatabase.instance.bindAccount(owner);
  });
  tearDownAll(() async => AppDatabase.instance.lockAccount());

  setUp(() async {
    begins.clear();
    released.clear();
    held = {};
    failBegin = 0;
    emptyForever = false;
    reversalOf = null;
    oldServer = false;
    final db = await AppDatabase.instance.database;
    await db.delete('local_ledger_entries');
    await db.delete('local_sync_state');
    await db.delete('offline_mutations_queue');
    await db.insert('local_business_customers', {
      'id': customer,
      'business_id': business,
      'customer_id': customer,
      'local_display_name': 'Customer',
      'sync_status': 'synced',
      'created_at': '2026-12-01T00:00:00Z',
      'updated_at': '2026-12-01T00:00:00Z',
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    client = SupabaseClient(
      'https://example.test',
      'test-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        http.Response respond(Object? data, [int status = 200]) =>
            http.Response(
              jsonEncode(data),
              status,
              headers: {'content-type': 'application/json; charset=utf-8'},
              request: request,
            );
        final name = request.url.path.split('/').last;
        switch (name) {
          case 'token':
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
          case 'business_members':
            return respond([
              {
                'businesses': {
                  'id': business,
                  'owner_user_id': owner,
                  'name': 'Large shop',
                  'business_type': 'grocery',
                  'currency_code': 'YER',
                  'timezone': 'Asia/Riyadh',
                  'created_at': '2026-01-01T00:00:00Z',
                },
              },
            ]);
          case 'begin_merchant_sync_snapshot':
            begins.add(jsonDecode(request.body) as Map<String, dynamic>);
            if (oldServer && begins.last.containsKey('p_in_parts')) {
              return respond({
                'message': 'no function',
                'code': 'PGRST202',
              }, 404);
            }
            if (begins.length == failBegin) {
              return respond({'message': 'timeout', 'code': '57014'}, 500);
            }
            final waiting = emptyForever
                ? <int>[]
                : [
                    for (var i = total; i >= 1; i--)
                      if (!held.contains(entryId(i))) i,
                  ];
            final part = waiting.take(oldServer ? total : partSize).toList();
            held.addAll(part.map(entryId));
            items = [
              for (var i = 0; i < part.length; i++)
                {...entry(part[i]), 'ordinal': i + 1},
            ];
            return respond({
              'snapshot_id':
                  'e3500000-0000-4000-8000-0000000000${10 + begins.length}',
              'item_count': items.length,
              'complete': begins.length == 1,
              if (!oldServer)
                'has_more': emptyForever || waiting.length > partSize,
            });
          case 'read_merchant_sync_snapshot':
            final after = (jsonDecode(request.body) as Map)['p_after'] as int;
            return respond(
              items.where((r) => (r['ordinal'] as int) > after).toList(),
            );
          case 'release_merchant_sync_snapshot':
            released.add(
              (jsonDecode(request.body) as Map)['p_snapshot_id'] as String,
            );
            return respond(null);
          case 'customer-contacts':
            return respond({'contacts': []});
        }
        return respond([]);
      }),
    );
    await client.auth.signInWithPassword(
      email: 'sync@example.test',
      password: 'password',
    );
    engine = SyncEngine.forTesting(client: client, isOnline: () async => true);
    addTearDown(() async {
      engine.dispose();
      await client.dispose();
    });
  });

  Future<Set<String>> saved() async => {
    for (final row in await (await AppDatabase.instance.database).query(
      'local_ledger_entries',
    ))
      row['id'] as String,
  };

  Future<StatementModel?> statement() =>
      MerchantRepository(requestSync: () {}).generateStatement(
        businessCustomerId: customer,
        periodFrom: '2026-12-01T00:00:00Z',
        periodTo: '2026-12-31T00:00:00Z',
        currencyCode: 'YER',
      );

  test('one sync downloads every part, naming the one before it', () async {
    expect(await engine.triggerSync(), isTrue);
    expect(begins, hasLength(3));
    expect(await saved(), {for (var i = 1; i <= total; i++) entryId(i)});
    expect(begins.first['p_previous_snapshot_id'], isNull);
    expect(
      begins[1]['p_previous_snapshot_id'],
      'e3500000-0000-4000-8000-000000000011',
    );
    expect(
      begins[2]['p_previous_snapshot_id'],
      'e3500000-0000-4000-8000-000000000012',
    );
    // Only the first part needs every customer and balance.
    expect(begins.first.containsKey('p_changes_only'), isFalse);
    expect(begins[1]['p_changes_only'], isTrue);
    expect(await AppDatabase.instance.isLedgerPartial(business), isFalse);
    await pumpEventQueue();
    expect(released, hasLength(3));
  });

  test('a download cut halfway keeps its parts and continues', () async {
    failBegin = 2;
    await engine.triggerSync();
    expect(await saved(), {entryId(7), entryId(6), entryId(5)});
    // Nothing that adds up entries may be issued from half a ledger.
    expect(await AppDatabase.instance.isLedgerPartial(business), isTrue);
    await expectLater(
      statement(),
      throwsA(
        isA<MerchantApiException>().having(
          (e) => e.code,
          'code',
          'ledger_downloading',
        ),
      ),
    );

    await engine.triggerSync();
    expect(await saved(), {for (var i = 1; i <= total; i++) entryId(i)});
    expect(
      begins[2]['p_previous_snapshot_id'],
      'e3500000-0000-4000-8000-000000000011',
    );
    expect((await statement())!.closingBalance, 70);
  });

  test('a reversal that arrives before its original settles both', () async {
    reversalOf = 1;
    await engine.triggerSync();
    final rows = {
      for (final row in await (await AppDatabase.instance.database).query(
        'local_ledger_entries',
      ))
        row['id']: row,
    };
    expect(rows, hasLength(total));
    expect(rows[entryId(7)]!['entry_type'], 'reversal');
    expect(rows[entryId(1)]!['is_reversed'], 1);
    expect(rows[entryId(2)]!['is_reversed'], 0);
  });

  test('entries still waiting to be sent are asked about once', () async {
    final db = await AppDatabase.instance.database;
    await db.insert('local_ledger_entries', {
      'id': 'entry-local',
      'business_id': business,
      'business_customer_id': customer,
      'customer_id': customer,
      'entry_type': 'debt',
      'direction': 'debit',
      'amount': 5.0,
      'amount_minor': 50000,
      'currency_code': 'YER',
      'description': '',
      'occurred_at': '2026-12-09T10:00:00Z',
      'created_at': '2026-12-09T10:00:00Z',
      'client_request_id': 'e3bbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
      'sync_status': 'pending',
    });
    await engine.triggerSync();
    expect(begins, hasLength(3));
    expect(begins.first['p_pending_requests'], hasLength(1));
    expect(begins[1]['p_pending_requests'], isEmpty);
    expect(begins[2]['p_pending_requests'], isEmpty);
  });

  test('a server without parts still delivers the whole store', () async {
    oldServer = true;
    expect(await engine.triggerSync(), isTrue);
    expect(await saved(), hasLength(total));
    expect(await AppDatabase.instance.isLedgerPartial(business), isFalse);
    begins.clear();
    await engine.triggerSync();
    expect(begins, hasLength(1), reason: 'asked for parts only once');
  });

  test('an empty part never keeps the sync running', () async {
    emptyForever = true;
    expect(await engine.triggerSync(), isTrue);
    expect(begins, hasLength(1));
  });
}
