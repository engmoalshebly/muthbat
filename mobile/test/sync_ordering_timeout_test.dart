import 'dart:async';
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
  const owner = 'f2000000-0000-0000-0000-000000000001';
  const business = 'f2000000-0000-0000-0000-000000000002';
  const customerA = 'f2000000-0000-0000-0000-000000000003';
  const customerB = 'f2000000-0000-0000-0000-000000000004';

  late SupabaseClient client;
  late SyncEngine engine;
  final sentEntries = <String>[];
  var failFirstEntry = false;
  Completer<void>? hangEntry;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    final folder = await Directory.systemTemp.createTemp('sync-ordering-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
    await AppDatabase.instance.bindAccount(owner);
    for (final id in [customerA, customerB]) {
      await AppDatabase.instance.upsertBusinessCustomer({
        'id': id,
        'business_id': business,
        'local_display_name': 'Customer $id',
        'sync_status': 'synced',
      });
    }
  });
  tearDownAll(() async => AppDatabase.instance.lockAccount());

  Future<SyncEngine> makeEngine({Duration? commandTimeout}) async {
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
        if (name == 'create_ledger_entry') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final requestId = body['p_client_request_id'] as String;
          if (hangEntry != null) await hangEntry!.future;
          if (failFirstEntry && sentEntries.isEmpty) {
            sentEntries.add('failed:$requestId');
            return respond({'code': '503', 'message': 'unavailable'}, 503);
          }
          sentEntries.add(requestId);
          return respond(requestId);
        }
        // Pull: nothing to download for this account.
        return respond([]);
      }),
    );
    await client.auth.signInWithPassword(
      email: 'sync@example.test',
      password: 'password',
    );
    final created = SyncEngine.forTesting(
      client: client,
      isOnline: () async => true,
      commandTimeout: commandTimeout,
    );
    addTearDown(() async {
      created.dispose();
      await client.dispose();
    });
    return created;
  }

  setUp(() async {
    sentEntries.clear();
    failFirstEntry = false;
    hangEntry = null;
    final db = await AppDatabase.instance.database;
    await db.delete('offline_mutations_queue');
    await db.delete('local_ledger_entries');
  });

  Future<void> record(
    String requestId,
    String customer,
    String type, {
    num amount = 100,
  }) => AppDatabase.instance.saveLedgerEntryOptimistic(
    entry: {
      'id': 'entry-$requestId',
      'business_id': business,
      'business_customer_id': customer,
      'entry_type': type,
      'direction': type == 'payment' ? 'credit' : 'debit',
      'amount': amount,
      'currency_code': 'YER',
      'description': 'Offline $type',
      'occurred_at': '2026-12-19T00:00:00Z',
      'client_request_id': requestId,
      'sync_status': 'pending_insert',
      'created_at': '2026-12-19T00:00:00Z',
    },
    commandType: 'create_ledger_entry',
    payload: {
      'p_business_customer_id': customer,
      'p_entry_type': type,
      'p_amount': amount,
      'p_client_request_id': requestId,
    },
  );

  Future<String?> statusOf(String requestId) async =>
      (await AppDatabase.instance.getMutationByClientRequestId(
            requestId,
          ))?['status']
          as String?;

  Future<void> makeDueNow(String requestId) async {
    final db = await AppDatabase.instance.database;
    await db.update(
      'offline_mutations_queue',
      {'next_retry_at': null},
      where: 'client_request_id=?',
      whereArgs: [requestId],
    );
  }

  test(
    'a later entry for the same customer waits while an earlier one retries',
    () async {
      const payment = 'f2000000-0000-0000-0000-0000000000a1';
      const debt = 'f2000000-0000-0000-0000-0000000000a2';
      const otherCustomer = 'f2000000-0000-0000-0000-0000000000a3';
      await record(payment, customerA, 'payment');
      await record(debt, customerA, 'debt');
      await record(otherCustomer, customerB, 'debt');
      engine = await makeEngine();
      failFirstEntry = true;

      await engine.triggerSync();

      // The payment failed for now; the debt behind it was not sent ahead of
      // it, while another customer's entry was not held back.
      expect(sentEntries, ['failed:$payment', otherCustomer]);
      expect(await statusOf(payment), 'failed');
      expect(await statusOf(debt), 'pending');
      expect(await statusOf(otherCustomer), isNull);

      failFirstEntry = false;
      await makeDueNow(payment);
      await engine.triggerSync();

      expect(sentEntries, ['failed:$payment', otherCustomer, payment, debt]);
      expect(await statusOf(payment), isNull);
      expect(await statusOf(debt), isNull);
    },
  );

  test('a rejected earlier entry does not hold later ones back', () async {
    const rejected = 'f2000000-0000-0000-0000-0000000000b1';
    const later = 'f2000000-0000-0000-0000-0000000000b2';
    await record(rejected, customerA, 'payment');
    await record(later, customerA, 'debt');
    await AppDatabase.instance.markMutationDeadLetter(
      rejected,
      attemptCount: 1,
      error: 'Payment exceeds current balance',
    );
    engine = await makeEngine();

    await engine.triggerSync();

    expect(sentEntries, [later]);
    expect(await statusOf(rejected), 'dead_letter');
    expect(await statusOf(later), isNull);
  });

  test(
    'a command stuck on the network times out and is retried later',
    () async {
      const stuck = 'f2000000-0000-0000-0000-0000000000c1';
      await record(stuck, customerA, 'debt');
      engine = await makeEngine(
        commandTimeout: const Duration(milliseconds: 200),
      );
      hangEntry = Completer<void>();
      addTearDown(() {
        if (!hangEntry!.isCompleted) hangEntry!.complete();
      });

      await engine.triggerSync().timeout(const Duration(seconds: 10));

      final row = await AppDatabase.instance.getMutationByClientRequestId(
        stuck,
      );
      expect(row?['status'], 'failed');
      expect(row?['attempt_count'], 1);
      expect(row?['next_retry_at'], isNotNull);
    },
  );

  test(
    'a temporary failure does not mark a dispute reply as rejected',
    () async {
      const request = 'f2000000-0000-0000-0000-0000000000d1';
      final db = await AppDatabase.instance.database;
      await db.insert('local_dispute_messages', {
        'id': 'local-$request',
        'dispute_id': 'f2000000-0000-0000-0000-0000000000d2',
        'sender_user_id': owner,
        'message': 'رد التاجر',
        'created_at': '2026-12-19T00:00:00Z',
        'sync_status': 'pending',
        'client_request_id': request,
      });
      addTearDown(
        () => db.delete(
          'local_dispute_messages',
          where: 'client_request_id=?',
          whereArgs: [request],
        ),
      );
      await AppDatabase.instance.enqueueMutation(
        commandType: 'add_dispute_message',
        clientRequestId: request,
        payload: {'p_client_request_id': request},
      );

      await AppDatabase.instance.markMutationFailed(
        request,
        attemptCount: 1,
        error: 'timeout',
        nextRetryAt: DateTime.now().add(const Duration(minutes: 1)),
      );

      final message = await db.query(
        'local_dispute_messages',
        where: 'client_request_id=?',
        whereArgs: [request],
      );
      expect(message.single['sync_status'], 'failed');
    },
  );

  group('server errors', () {
    SyncErrorClass kindOf(String code) =>
        classifySyncError(PostgrestException(message: 'x', code: code)).kind;

    test('an unavailable server is a temporary failure', () {
      for (final code in [
        '408', '429', '500', '502', '503', '504', '522', //
        'PGRST000', 'PGRST003', '08006', '53300', '40001', '40P01', '57014',
      ]) {
        expect(kindOf(code), SyncErrorClass.transient, reason: code);
      }
      expect(
        classifySyncError(FunctionException(status: 408)).kind,
        SyncErrorClass.transient,
      );
    });

    test('a refusal stays permanent', () {
      for (final code in ['42501', '22023', '23505', '400', '403', '404']) {
        expect(kindOf(code), SyncErrorClass.permanent, reason: code);
      }
      expect(kindOf('P0001'), SyncErrorClass.unknown);
    });

    test('a 503 keeps retrying past the unknown-error limit', () async {
      const request = 'f2000000-0000-0000-0000-0000000000e1';
      await record(request, customerA, 'debt');
      engine = await makeEngine();
      failFirstEntry = true;
      for (var i = 0; i < kMaxUnknownErrorAttempts; i++) {
        sentEntries.clear();
        await makeDueNow(request);
        await engine.triggerSync();
      }
      final row = await AppDatabase.instance.getMutationByClientRequestId(
        request,
      );
      expect(row?['status'], 'failed');
      expect(row?['attempt_count'], kMaxUnknownErrorAttempts);
    });
  });
}
