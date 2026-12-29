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
  const customerC = 'f2000000-0000-0000-0000-000000000005';

  late SupabaseClient client;
  late SyncEngine engine;
  final sentEntries = <String>[];
  var entryRequests = 0;
  var pullRequests = 0;
  var failFirstEntry = false;
  Map<String, Object?>? entryFailure;
  Completer<void>? hangEntry;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    final folder = await Directory.systemTemp.createTemp('sync-ordering-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
    await AppDatabase.instance.bindAccount(owner);
    for (final id in [customerA, customerB, customerC]) {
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
          entryRequests++;
          if (hangEntry != null) await hangEntry!.future;
          if (entryFailure != null) {
            final code = entryFailure!['code'] as String;
            return respond(entryFailure, code.length == 3 ? 503 : 400);
          }
          if (failFirstEntry && sentEntries.isEmpty) {
            sentEntries.add('failed:$requestId');
            return respond({'code': '503', 'message': 'unavailable'}, 503);
          }
          sentEntries.add(requestId);
          return respond(requestId);
        }
        // Pull: nothing to download for this account.
        pullRequests++;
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
    entryRequests = 0;
    pullRequests = 0;
    failFirstEntry = false;
    entryFailure = null;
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

  test('two outages in a row leave the rest of the round for later', () async {
    const first = 'f2000000-0000-0000-0000-0000000000c2';
    const second = 'f2000000-0000-0000-0000-0000000000c3';
    const third = 'f2000000-0000-0000-0000-0000000000c4';
    await record(first, customerA, 'debt');
    await record(second, customerB, 'debt');
    await record(third, customerC, 'debt');
    engine = await makeEngine();
    entryFailure = {'code': '503', 'message': 'unavailable'};
    pullRequests = 0;

    expect(await engine.triggerSync(), isFalse);

    // The third command was not made to wait out its own time limit, and
    // nothing was downloaded from a server that is not answering.
    expect(entryRequests, SyncEngine.kOutagesBeforeStop);
    expect(pullRequests, 0);
    expect(await statusOf(first), 'failed');
    expect(await statusOf(second), 'failed');
    expect(await statusOf(third), 'pending');
    expect(engine.latestProgress?.state, SyncState.offline);
    expect(engine.latestProgress?.pendingCount, 3);

    // Once the server answers, everything goes out and is downloaded again.
    entryFailure = null;
    expect(await engine.triggerSync(retryNow: true), isTrue);
    expect(sentEntries, [first, second, third]);
    expect(pullRequests, greaterThan(0));
  });

  test('refusals in a row do not stop the round', () async {
    const first = 'f2000000-0000-0000-0000-0000000000c5';
    const second = 'f2000000-0000-0000-0000-0000000000c6';
    const third = 'f2000000-0000-0000-0000-0000000000c7';
    await record(first, customerA, 'debt');
    await record(second, customerB, 'debt');
    await record(third, customerC, 'debt');
    engine = await makeEngine();
    entryFailure = {'code': '23503', 'message': 'missing reference'};

    await engine.triggerSync();

    expect(entryRequests, 3);
  });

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

    test('a session the server did not accept is not a refusal', () {
      for (final code in ['401', 'PGRST301', 'PGRST303']) {
        expect(kindOf(code), SyncErrorClass.transient, reason: code);
        // No attempt limit: the command waits for a renewed session.
        expect(
          syncAttemptLimit(
            classifySyncError(PostgrestException(message: 'JWT', code: code)),
          ),
          isNull,
          reason: code,
        );
      }
      expect(
        classifySyncError(FunctionException(status: 401)).kind,
        SyncErrorClass.transient,
      );
    });

    test('a refusal stays permanent', () {
      for (final code in ['42501', '22023', '23505', '400', '403', '404']) {
        expect(kindOf(code), SyncErrorClass.permanent, reason: code);
      }
      expect(kindOf('P0001'), SyncErrorClass.unknown);
      // Raised without a code of its own, and waiting never changes it.
      expect(
        classifySyncError(
          const PostgrestException(
            message: 'Entry is already cancelled',
            code: 'P0001',
          ),
        ).kind,
        SyncErrorClass.permanent,
      );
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

    test('every 5xx and a failed file upload are outages', () {
      for (final code in ['505', '530', '546']) {
        expect(kindOf(code), SyncErrorClass.transient, reason: code);
      }
      for (final status in [429, 500, 503]) {
        expect(
          classifySyncError(HttpException('attachment_upload_$status')).kind,
          SyncErrorClass.transient,
          reason: '$status',
        );
      }
      expect(
        classifySyncError(const HttpException('attachment_upload_400')).kind,
        SyncErrorClass.unknown,
      );
    });
  });

  group('long outages', () {
    const request = 'f2000000-0000-0000-0000-0000000000f1';
    const waiting = '2999-01-01T00:00:00.000';

    Future<Map<String, dynamic>> row() async =>
        (await AppDatabase.instance.getMutationByClientRequestId(request))!;

    Future<void> setRow(Map<String, Object?> values) async {
      final db = await AppDatabase.instance.database;
      await db.update(
        'offline_mutations_queue',
        values,
        where: 'client_request_id=?',
        whereArgs: [request],
      );
    }

    Future<num> balance() async {
      final db = await AppDatabase.instance.database;
      final rows = await db.query(
        'local_customer_currency_balances',
        where: 'business_customer_id=?',
        whereArgs: [customerA],
      );
      return rows.isEmpty ? 0 : rows.single['current_balance'] as num;
    }

    setUp(() async {
      final db = await AppDatabase.instance.database;
      await db.delete('local_customer_currency_balances');
    });

    test('an entry stays in the balance however long the outage lasts, '
        'then is sent', () async {
      await record(request, customerA, 'debt', amount: 5000);
      engine = await makeEngine();
      entryFailure = {'code': '503', 'message': 'unavailable'};
      for (var i = 0; i < kMaxSyncAttempts * 2; i++) {
        await makeDueNow(request);
        await engine.triggerSync();
      }
      expect((await row())['status'], 'failed');
      expect((await row())['attempt_count'], kMaxSyncAttempts * 2);
      expect(await balance(), 5000);

      entryFailure = null;
      await makeDueNow(request);
      await engine.triggerSync();
      expect(sentEntries, [request]);
    });

    test('a missing reference still goes to review after its limit', () async {
      await record(request, customerA, 'debt', amount: 5000);
      engine = await makeEngine();
      entryFailure = {'code': '23503', 'message': 'missing reference'};
      for (var i = 1; i < kMaxSyncAttempts; i++) {
        await makeDueNow(request);
        await engine.triggerSync();
      }
      expect((await row())['status'], 'failed');
      await makeDueNow(request);
      await engine.triggerSync();
      expect((await row())['status'], 'dead_letter');
      expect(await balance(), 0);
    });

    test('attempts spent on an outage do not count toward a limit', () async {
      await record(request, customerA, 'debt');
      engine = await makeEngine();
      for (final outage in <Map<String, Object?>>[
        {'last_error_code': '503', 'last_error': 'unavailable'},
        {'last_error_code': null, 'last_error': 'SocketException: no route'},
        {'last_error_code': null, 'last_error': 'TimeoutException after 45s'},
      ]) {
        await setRow({
          'status': 'failed',
          'attempt_count': 20,
          'next_retry_at': null,
          ...outage,
        });
        entryFailure = {'code': '23503', 'message': 'missing reference'};
        await engine.triggerSync();
        expect((await row())['status'], 'failed', reason: '$outage');
        expect((await row())['attempt_count'], 1, reason: '$outage');
      }
    });

    test('syncing by hand sends what is still waiting', () async {
      await record(request, customerA, 'debt');
      await setRow({
        'status': 'failed',
        'attempt_count': 6,
        'next_retry_at': waiting,
        'last_error_code': '503',
      });
      engine = await makeEngine();
      await engine.triggerSync();
      expect(sentEntries, isEmpty);
      await engine.triggerSync(retryNow: true);
      expect(sentEntries, [request]);
    });

    test('tapping sync again and again never uses up the attempts', () async {
      await record(request, customerA, 'debt', amount: 5000);
      engine = await makeEngine();
      entryFailure = {'code': 'P0001', 'message': 'strange'};
      for (var i = 0; i < kMaxUnknownErrorAttempts * 3; i++) {
        await engine.triggerSync(retryNow: true);
      }
      expect((await row())['status'], 'failed');
      expect((await row())['attempt_count'], 1);
      expect(await balance(), 5000);
    });

    test('a tap during a running sync is not lost', () async {
      const other = 'f2000000-0000-0000-0000-0000000000f2';
      await record(request, customerA, 'debt');
      await record(other, customerB, 'debt');
      await setRow({'status': 'failed', 'next_retry_at': waiting});
      engine = await makeEngine();
      hangEntry = Completer<void>();
      final running = engine.triggerSync();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(await engine.triggerSync(retryNow: true), isFalse);
      hangEntry!.complete();
      await running;
      for (var i = 0; i < 100 && sentEntries.length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(sentEntries, [other, request]);
      // Let the second pass finish before the engine is disposed.
      await engine.pauseAndDrain();
    });
  });
}
