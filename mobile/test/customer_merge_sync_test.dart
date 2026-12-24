import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/sync/sync_engine.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// The whole path for a phone the store already has: the server answers with
/// the existing customer, and the debt recorded here reaches it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const owner = 'f8000000-0000-0000-0000-000000000001';
  const business = 'f8000000-0000-0000-0000-000000000002';
  const existing = 'f8000000-0000-0000-0000-000000000003';
  const local = 'cust-f8000000-0000-0000-0000-000000000004';
  const debt = 'f8000000-0000-0000-0000-0000000000a1';

  test('a duplicate customer is merged and its debt is sent', () async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    final folder = await Directory.systemTemp.createTemp('merge-sync-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
    final store = AppDatabase.instance;
    await store.bindAccount(owner);

    final debts = <Map<String, dynamic>>[];
    final client = SupabaseClient(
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
        if (name == 'customer-directory') {
          return respond({
            'businessCustomerId': existing,
            'alreadyExisted': true,
          });
        }
        if (name == 'create_ledger_entry') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          debts.add(body);
          return respond(body['p_client_request_id']);
        }
        return respond([]);
      }),
    );
    await client.auth.signInWithPassword(
      email: 'merge@example.test',
      password: 'password',
    );
    final engine = SyncEngine.forTesting(
      client: client,
      isOnline: () async => true,
      now: () => DateTime.utc(2026, 12, 24, 10),
    );
    addTearDown(() async {
      engine.dispose();
      await client.dispose();
      await store.lockAccount();
    });

    await store.upsertBusinessCustomer({
      'id': local,
      'business_id': business,
      'local_display_name': 'Second name',
      'sync_status': 'pending_directory',
    });
    await store.enqueueMutation(
      commandType: 'customer_directory',
      payload: {
        'businessId': business,
        'localDisplayName': 'Second name',
        'localCustomerId': local,
      },
      localRefId: local,
    );
    await store.saveLedgerEntryOptimistic(
      entry: {
        'id': 'entry-$debt',
        'business_id': business,
        'business_customer_id': local,
        'entry_type': 'debt',
        'direction': 'debit',
        'amount': 50,
        'currency_code': 'YER',
        'description': 'Debt',
        'occurred_at': '2026-12-24T00:00:00Z',
        'client_request_id': debt,
        'sync_status': 'pending_insert',
        'created_at': '2026-12-24T00:00:00Z',
      },
      commandType: 'create_ledger_entry',
      payload: {
        'p_business_customer_id': local,
        'p_entry_type': 'debt',
        'p_amount': 50,
        'p_client_request_id': debt,
      },
    );

    await engine.triggerSync(retryNow: true);
    await engine.triggerSync(retryNow: true);

    expect(debts.single['p_business_customer_id'], existing);
    expect(await store.getPendingMutationsCount(), 0);
    expect(await store.getCustomerById(local), isNull);
  });
}
