import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/sync/sync_engine.dart';
import 'package:muthbat/features/merchant/presentation/widgets/amend_entry_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const owner = 'f1950000-0000-4000-8000-000000000001';
const business = 'b1950000-0000-4000-8000-000000000001';
const customer = 'c1950000-0000-4000-8000-000000000001';
const original = 'e1950000-0000-4000-8000-000000000001';
const originalRequest = 'a1950000-0000-4000-8000-000000000001';
const request = 'a1950000-0000-4000-8000-000000000002';
const reversalRequest = 'a1950000-0000-4000-8000-000000000003';
const decision = 'a1950000-0000-4000-8000-000000000004';
const laterDebt = 'a1950000-0000-4000-8000-000000000005';
const dispute = 'd1950000-0000-4000-8000-000000000001';

/// Just enough of the server to post corrections and send them back: entries,
/// their state, one balance, one dispute, and changes-only downloads.
class _Server {
  final entries = <Map<String, dynamic>>[];
  final states = <String, Map<String, dynamic>>{};
  String disputeStatus = 'awaiting_merchant';
  String? disputeNote;
  final calls = <String>[];
  final receipts = <String, Object?>{};

  /// Commands the server handles without its answer arriving.
  final loseAnswerOf = <String>{};
  final refuse = <String, Map<String, dynamic>>{};
  final unreachable = <String>{};
  String? _lastSent;
  List<Map<String, dynamic>> _snapshot = [];
  var _ids = 0;

  double get balance => entries.fold(
    0,
    (sum, e) =>
        sum + (e['direction'] == 'debit' ? 1 : -1) * (e['amount'] as num),
  );

  String post(String type, String direction, num amount, String requestId) {
    final id = 'e1950000-0000-4000-8000-${'${++_ids}'.padLeft(12, '9')}';
    entries.add({
      'id': id,
      'business_id': business,
      'business_customer_id': customer,
      'entry_type': type,
      'direction': direction,
      'amount': amount,
      'currency_code': 'YER',
      'description': 'قيد الخادم',
      'occurred_at': '2026-10-20T00:00:00Z',
      'client_request_id': requestId,
      'created_at': '2026-10-20T00:00:0$_ids.000Z',
    });
    states[id] = {
      'entry_id': id,
      'confirmation_status': 'not_available',
      'dispute_status': 'none',
      'is_reversed': false,
    };
    return id;
  }

  Object? run(String name, Map<String, dynamic> p) {
    switch (name) {
      case 'create_ledger_entry':
        return receipts.putIfAbsent(
          p['p_client_request_id'] as String,
          () => post(
            'debt',
            'debit',
            p['p_amount'] as num,
            p['p_client_request_id'] as String,
          ),
        );
      case 'amend_ledger_entry':
        return receipts.putIfAbsent(p['p_request_id'] as String, () {
          states[original]!['is_reversed'] = true;
          final reversal = post(
            'reversal',
            'credit',
            100,
            p['p_reversal_request_id'] as String,
          );
          final replacement = post(
            'debt',
            'debit',
            p['p_amount'] as num,
            p['p_request_id'] as String,
          );
          return {'replacement_id': replacement, 'reversal_id': reversal};
        });
      case 'resolve_dispute':
        return receipts.putIfAbsent(p['p_client_request_id'] as String, () {
          disputeStatus = p['p_resolution'] as String;
          disputeNote = p['p_resolution_note'] as String;
          states[original]!
            ..['is_reversed'] = true
            ..['dispute_status'] = 'resolved';
          // Both entries get request ids of their own, unknown to the app.
          post(
            'reversal',
            'credit',
            100,
            'b2950000-0000-4000-8000-0000000000aa',
          );
          return post(
            'debt',
            'debit',
            p['p_corrected_amount'] as num,
            'b2950000-0000-4000-8000-0000000000bb',
          );
        });
    }
    throw StateError(name);
  }

  List<Map<String, dynamic>> snapshot(bool changesOnly) {
    final balanceKey = '$balance';
    final rows = <Map<String, dynamic>>[
      for (final e in entries) {'kind': 'entry', 'payload': e},
      for (final s in states.values) {'kind': 'state', 'payload': s},
      if (!changesOnly || _lastSent != balanceKey) ...[
        {
          'kind': 'customer',
          'payload': {
            'id': customer,
            'business_id': business,
            'local_display_name': 'سالم',
            'current_balance': balance,
            'is_archived': false,
          },
        },
        {
          'kind': 'balance',
          'payload': {
            'business_id': business,
            'business_customer_id': customer,
            'currency_code': 'YER',
            'current_balance': balance,
            'total_debits': balance,
            'total_credits': 0,
            'entry_count': entries.length,
          },
        },
      ],
    ];
    _lastSent = balanceKey;
    return _snapshot = [
      for (final (i, row) in rows.indexed) {...row, 'ordinal': i + 1},
    ];
  }

  Future<http.Response> handle(http.Request request) async {
    http.Response respond(Object? data, [int status = 200]) => http.Response(
      jsonEncode(data),
      status,
      headers: {'content-type': 'application/json'},
      request: request,
    );
    final name = request.url.path.split('/').last;
    Map<String, dynamic> body() =>
        jsonDecode(request.body) as Map<String, dynamic>;
    switch (name) {
      case 'token':
        String encode(Object value) => base64Url
            .encode(utf8.encode(jsonEncode(value)))
            .replaceAll('=', '');
        final expiry = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
        return respond({
          'access_token':
              '${encode({'alg': 'HS256', 'typ': 'JWT'})}.${encode({'sub': owner, 'exp': expiry})}.test',
          'refresh_token': 'test-refresh',
          'token_type': 'bearer',
          'expires_in': 3600,
          'user': {
            'id': owner,
            'aud': 'authenticated',
            'role': 'authenticated',
            'created_at': '2026-01-01T00:00:00Z',
            'app_metadata': <String, dynamic>{},
            'user_metadata': <String, dynamic>{},
          },
        });
      case 'create_ledger_entry' || 'amend_ledger_entry' || 'resolve_dispute':
        calls.add(name);
        if (unreachable.contains(name)) {
          throw http.ClientException('Connection reset');
        }
        final refusal = refuse[name];
        if (refusal != null) return respond(refusal, 400);
        final result = run(name, body());
        if (loseAnswerOf.contains(name)) {
          throw http.ClientException('Connection reset');
        }
        return respond(result);
      case 'begin_merchant_sync_snapshot':
        final changesOnly = body()['p_changes_only'] == true;
        final rows = snapshot(changesOnly);
        return respond({
          'snapshot_id': 'f1950000-0000-4000-8000-000000000099',
          'item_count': rows.length,
          'complete': !changesOnly,
        });
      case 'read_merchant_sync_snapshot':
        final after = body()['p_after'] as int;
        return respond(_snapshot.skip(after).take(500).toList());
      case 'business_members':
        return respond([
          {
            'businesses': {
              'id': business,
              'owner_user_id': owner,
              'name': 'متجر الاختبار',
              'business_type': 'grocery',
              'currency_code': 'YER',
              'created_at': '2026-01-01T00:00:00Z',
            },
          },
        ]);
      case 'businesses':
        return respond({'currency_code': 'YER'});
      case 'disputes':
        return respond([
          {
            'id': dispute,
            'entry_id': original,
            'business_id': business,
            'customer_id': owner,
            'reason': 'wrong_amount',
            'description': 'المبلغ غير صحيح',
            'created_at': '2026-10-20T01:00:00Z',
            'dispute_state': {
              'status': disputeStatus,
              'resolution_note': disputeNote,
            },
          },
        ]);
      case 'customer-contacts':
        return respond({'contacts': <Object>[]});
      case 'sync_checkpoints':
        return respond(null);
    }
    return respond(<Object>[]);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = AppDatabase.instance;
  late _Server server;
  late SyncEngine engine;
  late DateTime now;

  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
  });
  tearDownAll(store.lockAccount);

  setUp(() async {
    await store.lockAccount();
    final folder = await Directory.systemTemp.createTemp('correction-sync-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
    await store.bindAccount(owner);
    now = DateTime.now();
    server = _Server()
      ..entries.add({
        'id': original,
        'business_id': business,
        'business_customer_id': customer,
        'entry_type': 'debt',
        'direction': 'debit',
        'amount': 100,
        'currency_code': 'YER',
        'description': 'القيد الأصلي',
        'occurred_at': '2026-10-20T00:00:00Z',
        'client_request_id': originalRequest,
        'created_at': '2026-10-20T00:00:00Z',
      })
      ..states[original] = {
        'entry_id': original,
        'confirmation_status': 'not_available',
        'dispute_status': 'none',
        'is_reversed': false,
      };
    final client = SupabaseClient(
      'https://example.test',
      'test-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient(server.handle),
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
    expect(await engine.triggerSync(), isTrue);
  });

  Future<double> balance() async =>
      (await store.getCustomerCurrencyBalances(customer))['YER']!;

  Future<int> entryCount() async =>
      (await store.getLedgerEntries(customer)).length;

  Future<String?> status(String requestId) async =>
      (await store.getMutationByClientRequestId(requestId))?['status']
          as String?;

  Future<void> amend() => store.saveEntryAmendmentOptimistic(
    entryId: original,
    amount: 70,
    description: 'البيان الجديد',
    reason: 'خطأ في الإدخال',
    requestId: request,
    reversalRequestId: reversalRequest,
    expectedRequestId: originalRequest,
  );

  Future<void> decide() => store.saveDisputeDecisionOptimistic(
    disputeId: dispute,
    resolution: 'partially_accepted',
    note: 'المبلغ المتفق عليه',
    correctedAmount: 70,
    clientRequestId: decision,
  );

  Future<void> addDebt() => store.saveLedgerEntryOptimistic(
    entry: {
      'id': 'entry-$laterDebt',
      'business_id': business,
      'business_customer_id': customer,
      'entry_type': 'debt',
      'direction': 'debit',
      'amount': 5,
      'currency_code': 'YER',
      'description': 'دين لاحق',
      'occurred_at': '2026-10-21T00:00:00Z',
      'client_request_id': laterDebt,
      'sync_status': 'pending_insert',
    },
    commandType: 'create_ledger_entry',
    payload: {
      'p_business_customer_id': customer,
      'p_amount': 5,
      'p_client_request_id': laterDebt,
    },
  );

  test('an amendment is sent and settles', () async {
    await amend();
    expect(await balance(), 70);
    expect(await engine.triggerSync(retryNow: true), isTrue);
    expect(await status(request), isNull);
    expect(await balance(), 70);
    expect(await entryCount(), 3);
    expect(server.balance, 70);
    final entries = await store.getLedgerEntries(customer);
    expect(entries.every((e) => e['sync_status'] == 'synced'), isTrue);
  });

  test('an amendment refused with a retryable code is not repeated', () async {
    await amend();
    server.refuse['amend_ledger_entry'] = {
      'code': '40001',
      'message': 'Entry changed or already corrected; refresh before editing',
    };
    await engine.triggerSync(retryNow: true);
    expect(await status(request), 'dead_letter');
    expect(await balance(), 100);
    await engine.triggerSync(retryNow: true);
    expect(server.calls, ['amend_ledger_entry']);
    expect(await balance(), 100);
  });

  for (final (name, id, save) in [
    ('amend_ledger_entry', request, amend),
    ('resolve_dispute', decision, decide),
  ]) {
    test('$name: a lost answer is counted once throughout', () async {
      await save();
      server.loseAnswerOf.add(name);
      await engine.triggerSync(retryNow: true);
      expect(server.balance, 70);
      expect(await status(id), 'failed');
      expect(await balance(), 70, reason: 'after the download');

      server.loseAnswerOf.clear();
      await engine.triggerSync(retryNow: true);
      expect(await status(id), isNull);
      expect(await balance(), 70, reason: 'after the repeated command');
      expect(await entryCount(), 3);

      await engine.triggerSync(retryNow: true);
      expect(await balance(), 70, reason: 'after a changes-only download');
      expect(await entryCount(), 3);
    });

    test('$name: a later debt waits while it cannot be sent', () async {
      await save();
      await addDebt();
      expect(await balance(), 75);
      server.unreachable.add(name);
      await engine.triggerSync(retryNow: true);
      expect(server.calls, [name]);
      expect(await status(laterDebt), 'pending');
      expect(await balance(), 75);

      server.unreachable.clear();
      await engine.triggerSync(retryNow: true);
      await engine.triggerSync(retryNow: true);
      expect(server.calls, [name, name, 'create_ledger_entry']);
      expect(server.balance, 75);
      expect(await balance(), 75);
    });
  }

  group('the form', () {
    LedgerAmendmentRepository repository() => LedgerAmendmentRepository(
      sync: () => engine.triggerSync(retryNow: true),
      syncing: () => engine.isBusy,
    );

    Future<AmendmentOutcome> send(LedgerAmendmentRepository repository) =>
        repository.amend(
          entryId: original,
          amount: 70,
          description: 'البيان الجديد',
          reason: 'خطأ في الإدخال',
          requestId: request,
          reversalRequestId: reversalRequest,
          expectedRequestId: originalRequest,
        );

    test('learns that the server posted it', () async {
      expect(await send(repository()), AmendmentOutcome.posted);
      expect(await balance(), 70);
    });

    test('closes at once when the server cannot be reached', () async {
      server.unreachable.add('amend_ledger_entry');
      expect(await send(repository()), AmendmentOutcome.saved);
      expect(await balance(), 70);
    });

    test('learns why it was refused, and can drop it', () async {
      server.refuse['amend_ledger_entry'] = {
        'code': '42501',
        'message': 'Only the author can amend this entry',
      };
      final forms = repository();
      await expectLater(
        send(forms),
        throwsA(
          isA<AmendmentRefused>().having(
            LedgerAmendmentRepository.errorText,
            'text',
            contains('الشخص الذي سجّله'),
          ),
        ),
      );
      await forms.discard(request);
      expect(await balance(), 100);
      expect(await status(request), isNull);
      expect(await entryCount(), 1);
    });
  });
}
