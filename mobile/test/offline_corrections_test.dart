import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/sync/sync_policy.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const business = 'b1940000-0000-4000-8000-000000000001';
const customer = 'c1940000-0000-4000-8000-000000000001';
const original = 'e1940000-0000-4000-8000-000000000001';
const originalRequest = 'a1940000-0000-4000-8000-000000000001';
const request = 'a1940000-0000-4000-8000-000000000002';
const reversalRequest = 'a1940000-0000-4000-8000-000000000003';
const dispute = 'd1940000-0000-4000-8000-000000000001';
const decision = 'a1940000-0000-4000-8000-000000000004';

/// Corrections of posted entries without internet: amending an entry and
/// deciding a dispute. Balances are checked after every step.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = AppDatabase.instance;
  var accounts = 0;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    final folder = await Directory.systemTemp.createTemp('corrections-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
  });
  tearDownAll(store.lockAccount);

  Map<String, dynamic> serverEntry({
    String id = original,
    String requestId = originalRequest,
    String type = 'debt',
    double amount = 100,
    bool reversed = false,
    String dispute = 'none',
  }) => {
    'id': id,
    'business_id': business,
    'business_customer_id': customer,
    'entry_type': type,
    'direction': const {'debt', 'opening_balance'}.contains(type)
        ? 'debit'
        : 'credit',
    'amount': amount,
    'currency_code': 'YER',
    'description': 'القيد الأصلي',
    'occurred_at': '2026-10-20T00:00:00Z',
    'client_request_id': requestId,
    'dispute_status': dispute,
    'is_reversed': reversed,
    'created_at': '2026-10-20T00:00:00Z',
  };

  Map<String, dynamic> balanceRow(double balance) => {
    'business_id': business,
    'business_customer_id': customer,
    'currency_code': 'YER',
    'current_balance': balance,
    'total_debits': balance,
    'total_credits': 0,
    'entry_count': 1,
  };

  Map<String, dynamic> state({required bool reversed, String? dispute}) => {
    'kind': 'state',
    'payload': {
      'entry_id': original,
      'confirmation_status': 'not_available',
      'dispute_status': dispute ?? 'none',
      'is_reversed': reversed,
    },
  };

  Map<String, dynamic> customerRow(double balance, {bool archived = false}) => {
    'kind': 'customer',
    'payload': {
      'id': customer,
      'business_id': business,
      'local_display_name': 'سالم',
      'current_balance': balance,
      'is_archived': archived,
    },
  };

  Future<void> pull(
    List<Map<String, dynamic>> items, {
    bool complete = false,
  }) => store.applyMerchantSnapshot(
    business,
    items,
    snapshotId: 'snapshot',
    complete: complete,
  );

  Future<void> shop({
    String type = 'debt',
    double amount = 100,
    double balance = 100,
    double? limit,
    bool archived = false,
    bool allowsCredit = true,
    bool disputed = false,
  }) async {
    final account =
        'f1940000-0000-4000-8000-${(++accounts).toString().padLeft(12, '0')}';
    await store.bindAccount(account);
    await store.saveBusiness({
      'id': business,
      'owner_user_id': account,
      'name': 'متجر الاختبار',
      'currency_code': 'YER',
      'is_active': 1,
    });
    if (!allowsCredit) {
      await store.setSyncStateValue(overpaymentPolicyKey(business), '0');
    }
    await store.upsertBusinessCustomer({
      'id': customer,
      'business_id': business,
      'local_display_name': 'سالم',
      'credit_limit': limit,
      'current_balance': balance,
      'is_archived': archived ? 1 : 0,
      'sync_status': 'synced',
    });
    await store.upsertCurrencyBalancesFromServer(business, [
      balanceRow(balance),
    ]);
    await store.upsertLedgerEntryFromServer(
      serverEntry(
        type: type,
        amount: amount,
        dispute: disputed ? 'open' : 'none',
      ),
    );
    if (disputed) {
      await store.upsertLocalDispute({
        'id': dispute,
        'entry_id': original,
        'business_id': business,
        'customer_id': 'person',
        'reason': 'wrong_amount',
        'description': 'المبلغ غير صحيح',
        'status': 'awaiting_merchant',
        'created_at': '2026-10-20T01:00:00Z',
      });
    }
  }

  Future<void> amend(
    double amount, {
    String requestId = request,
    String reversalId = reversalRequest,
    String description = 'البيان الجديد',
    List<Map<String, dynamic>>? localItems,
  }) => store.saveEntryAmendmentOptimistic(
    entryId: original,
    amount: amount,
    description: description,
    reason: 'خطأ في الإدخال',
    requestId: requestId,
    reversalRequestId: reversalId,
    expectedRequestId: originalRequest,
    rpcItems: localItems,
    localItems: localItems,
  );

  Future<void> decide(String resolution, {double? corrected}) =>
      store.saveDisputeDecisionOptimistic(
        disputeId: dispute,
        resolution: resolution,
        note: 'المبلغ المتفق عليه',
        clientRequestId: decision,
        correctedAmount: corrected,
      );

  Future<void> refuse(String requestId, String error, [String? code]) =>
      store.markMutationDeadLetter(
        requestId,
        attemptCount: 1,
        error: error,
        errorCode: code,
      );

  /// The balance shown for the customer; both copies of it must agree.
  Future<double> balance() async {
    final db = await store.database;
    final perCurrency = (await db.query(
      'local_customer_currency_balances',
      where: 'business_customer_id=?',
      whereArgs: [customer],
    )).single;
    final overall = (await db.query(
      'local_business_customers',
      where: 'id=?',
      whereArgs: [customer],
    )).single;
    expect(overall['current_balance'], perCurrency['current_balance']);
    expect(
      perCurrency['current_balance_minor'],
      ((perCurrency['current_balance'] as num) * 10000).round(),
    );
    return (perCurrency['current_balance'] as num).toDouble();
  }

  Future<Map<String, Object?>> entry([String id = original]) async =>
      (await (await store.database).query(
        'local_ledger_entries',
        where: 'id=?',
        whereArgs: [id],
      )).single;

  Future<Map<String, Object?>> disputeRow() async =>
      (await (await store.database).query('local_disputes')).single;

  Future<int> entryCount() async =>
      (await store.getLedgerEntries(customer)).length;

  Future<Map<String, dynamic>?> command(String id) =>
      store.getMutationByClientRequestId(id);

  group('amending an entry', () {
    test('shows the new balance, history and items at once', () async {
      await shop();
      await amend(
        70,
        localItems: [
          {
            'entry_id': 'entry-$request',
            'line_no': 1,
            'item_name': 'سكر',
            'quantity': 2.0,
            'unit_price': 35.0,
            'line_total': 70.0,
          },
        ],
      );
      expect(await balance(), 70);
      expect((await entry())['is_reversed'], 1);
      final replacement = await entry('entry-$request');
      expect(replacement['amount'], 70);
      expect(replacement['description'], 'البيان الجديد');
      expect(replacement['occurred_at'], '2026-10-20T00:00:00Z');
      final reversal = await entry('entry-$reversalRequest');
      expect(reversal['direction'], 'credit');
      expect(reversal['occurred_at'], '2026-10-20T00:00:00Z');
      final history = await store.getLocalEntryAmendments(original);
      expect(history.single['sync_status'], 'pending');
      expect(
        jsonDecode(history.single['before_json'] as String)['amount'],
        100,
      );

      const serverReplacement = 'e1940000-0000-4000-8000-000000000012';
      const serverReversal = 'e1940000-0000-4000-8000-000000000013';
      await store.completeEntryAmendment(
        clientRequestId: request,
        reversalRequestId: reversalRequest,
        replacementServerId: serverReplacement,
        reversalServerId: serverReversal,
      );
      expect(await balance(), 70);
      expect(await command(request), isNull);
      expect((await entry(serverReplacement))['sync_status'], 'synced');
      expect((await entry(serverReversal))['sync_status'], 'synced');
      expect(
        (await store.getLedgerEntryItems(
          serverReplacement,
        )).single['item_name'],
        'سكر',
      );
      final synced = await store.getLocalEntryAmendments(serverReplacement);
      expect(synced.single['sync_status'], 'synced');
      // An amendment's replacement may have items this device never saw.
      expect(await store.wasEntryRecordedHere(serverReplacement), isFalse);
    });

    test('keeps the items while the amount stays the same', () async {
      await shop();
      await store.saveLedgerEntryItems(original, [
        {
          'entry_id': original,
          'line_no': 1,
          'item_name': 'سكر',
          'quantity': 2.0,
          'unit_price': 50.0,
          'line_total': 100.0,
        },
      ]);
      await amend(100);
      expect(
        (await store.getLedgerEntryItems('entry-$request')).single['item_name'],
        'سكر',
      );
      expect(await balance(), 100);
    });

    test('an unsent one can be cancelled as a whole', () async {
      await shop();
      await amend(70);
      expect(await store.getCancellableEntryRequestIds(customer), {request});
      await store.cancelUnsentLedgerEntry(request);
      expect(await balance(), 100);
      expect((await entry())['is_reversed'], 0);
      expect(await entryCount(), 1);
      expect(await store.getLocalEntryAmendments(original), isEmpty);
      expect(await command(request), isNull);
      // Nothing is left that would stop a new one.
      await amend(60, requestId: decision, reversalId: dispute);
      expect(await balance(), 60);
    });

    test('a refusal restores the entry; retry and discard are exact', () async {
      await shop();
      await store.setSyncStateValue('snapshot:$business', 'old');
      await amend(70);
      await refuse(request, 'Only the author can amend this entry', '42501');
      expect(await balance(), 100);
      expect((await entry())['is_reversed'], 0);
      expect(await store.getSyncStateValue('snapshot:$business'), isNull);

      // While it waits for a decision nothing else may correct the entry.
      await expectLater(
        amend(60, requestId: decision, reversalId: dispute),
        throwsStateError,
      );
      await expectLater(
        store.saveLedgerEntryOptimistic(
          entry: {
            'id': 'entry-$decision',
            'business_id': business,
            'business_customer_id': customer,
            'entry_type': 'reversal',
            'direction': 'credit',
            'amount': 100,
            'currency_code': 'YER',
            'description': 'عكس قيد',
            'occurred_at': '2026-10-21T00:00:00Z',
            'client_request_id': decision,
            'sync_status': 'pending_insert',
          },
          commandType: 'reverse_ledger_entry',
          payload: {'p_entry_id': original},
          reversalOfEntryId: original,
        ),
        throwsStateError,
      );
      expect(await balance(), 100);

      await store.retryDeadLetterMutation(request);
      expect(await balance(), 70);
      expect((await entry())['is_reversed'], 1);
      expect((await command(request))?['status'], 'pending');

      await refuse(request, 'Only the author can amend this entry', '42501');
      await store.discardDeadLetterMutation(request);
      expect(await balance(), 100);
      expect((await entry())['is_reversed'], 0);
      expect(await entryCount(), 1);
      expect(await store.getLocalEntryAmendments(original), isEmpty);
    });

    test('a refusal because it was corrected elsewhere keeps that', () async {
      await shop();
      await amend(70);
      // Another device reversed the entry; the server's 0 is the truth.
      await pull([
        state(reversed: true),
        customerRow(0),
        {'kind': 'balance', 'payload': balanceRow(0)},
      ]);
      expect(await balance(), 0);
      await refuse(
        request,
        'Entry changed or already corrected; refresh before editing',
        '40001',
      );
      expect((await entry())['is_reversed'], 1);
      expect(await balance(), 0);
      await expectLater(
        store.retryDeadLetterMutation(request),
        throwsStateError,
      );
      await store.discardDeadLetterMutation(request);
      expect(await balance(), 0);
      expect((await entry())['is_reversed'], 1);
    });

    test('downloads before it is sent do not undo it', () async {
      await shop();
      await amend(70);
      for (final complete in [false, true]) {
        await pull([
          {'kind': 'entry', 'payload': serverEntry()},
          state(reversed: false),
          customerRow(100),
          {'kind': 'balance', 'payload': balanceRow(100)},
        ], complete: complete);
        expect((await entry())['is_reversed'], 1);
        expect(await balance(), 70);
      }
    });

    test('a lost answer never counts it twice', () async {
      await shop();
      await amend(70);
      // The server posted it; only the download says so.
      await pull([
        {
          'kind': 'entry',
          'payload': serverEntry(
            id: 'e1940000-0000-4000-8000-000000000022',
            requestId: request,
            amount: 70,
          ),
        },
        {
          'kind': 'entry',
          'payload': serverEntry(
            id: 'e1940000-0000-4000-8000-000000000023',
            requestId: reversalRequest,
            type: 'reversal',
          ),
        },
        state(reversed: true),
        customerRow(70),
        {'kind': 'balance', 'payload': balanceRow(70)},
      ]);
      expect(await balance(), 70);
      expect(await entryCount(), 3);
      await store.completeEntryAmendment(
        clientRequestId: request,
        reversalRequestId: reversalRequest,
        replacementServerId: 'e1940000-0000-4000-8000-000000000022',
        reversalServerId: 'e1940000-0000-4000-8000-000000000023',
      );
      expect(await balance(), 70);
      expect(await entryCount(), 3);
    });

    group('refuses here what the server would refuse', () {
      Future<void> refused(double amount) async {
        final before = await balance();
        await expectLater(amend(amount), throwsFormatException);
        expect(await balance(), before);
        expect(await command(request), isNull);
        expect((await entry())['is_reversed'], 0);
      }

      test('a debt raised above the credit limit', () async {
        await shop(balance: 200, limit: 120);
        await refused(150);
        await refused(101);
      });

      test('but not one that falls while still above the limit', () async {
        await shop(balance: 200, limit: 120);
        // 200 - 100 + 50 = 150, still above 120.
        await amend(50);
        expect(await balance(), 150);
      });

      test('nor a corrected text at the same amount', () async {
        await shop(balance: 200, limit: 120);
        await amend(100);
        expect(await balance(), 200);
      });

      test('a debt that would leave the customer in credit', () async {
        await shop(balance: 20, allowsCredit: false);
        await refused(50);
        await amend(80);
        expect(await balance(), 0);
      });

      test('a payment above the balance', () async {
        await shop(
          type: 'payment',
          amount: 40,
          balance: 60,
          allowsCredit: false,
        );
        await refused(101);
        await amend(100);
        expect(await balance(), 0);
      });

      test('a discount above the balance, in any store', () async {
        await shop(type: 'discount', amount: 40, balance: 60);
        await refused(101);
        await amend(30);
        expect(await balance(), 70);
      });

      test('an archived customer', () async {
        await shop(archived: true);
        await expectLater(amend(70), throwsStateError);
        expect(await balance(), 100);
      });

      test('an entry under dispute', () async {
        await shop(disputed: true);
        await expectLater(amend(70), throwsStateError);
        expect(await balance(), 100);
      });
    });
  });

  group('deciding a dispute', () {
    test('a corrected amount shows at once and settles', () async {
      await shop(disputed: true);
      await decide('partially_accepted', corrected: 70);
      expect(await balance(), 70);
      expect((await entry())['is_reversed'], 1);
      expect((await entry())['dispute_status'], 'resolved');
      expect((await disputeRow())['status'], 'partially_accepted');

      const corrected = 'e1940000-0000-4000-8000-000000000032';
      await store.completeDisputeDecision(
        clientRequestId: decision,
        resolution: 'partially_accepted',
        serverEntryId: corrected,
      );
      // Still a complete ledger until the download brings the reversal.
      expect(await entryCount(), 3);
      expect(await balance(), 70);
      await pull([
        {
          'kind': 'entry',
          'payload': serverEntry(
            id: corrected,
            requestId: 'a1940000-0000-4000-8000-000000000032',
            amount: 70,
          ),
        },
        {
          'kind': 'entry',
          'payload': serverEntry(
            id: 'e1940000-0000-4000-8000-000000000033',
            requestId: 'a1940000-0000-4000-8000-000000000033',
            type: 'reversal',
          ),
        },
        state(reversed: true, dispute: 'resolved'),
        customerRow(70),
        {'kind': 'balance', 'payload': balanceRow(70)},
      ]);
      expect(await entryCount(), 3);
      expect(await balance(), 70);
    });

    test('accepting cancels the entry, rejecting leaves it', () async {
      await shop(disputed: true);
      await decide('accepted');
      expect(await balance(), 0);
      const reversal = 'e1940000-0000-4000-8000-000000000043';
      await store.completeDisputeDecision(
        clientRequestId: decision,
        resolution: 'accepted',
        serverEntryId: reversal,
      );
      expect((await entry(reversal))['sync_status'], 'synced');
      expect(await balance(), 0);

      await shop(disputed: true);
      await decide('rejected');
      expect(await balance(), 100);
      expect((await entry())['is_reversed'], 0);
      expect((await disputeRow())['status'], 'rejected');
      await refuse(decision, 'Not authorized', '42501');
      expect((await disputeRow())['status'], 'awaiting_merchant');
      expect((await entry())['dispute_status'], 'open');
    });

    test('stays decided while the server still reports it open', () async {
      await shop(disputed: true);
      await decide('partially_accepted', corrected: 70);
      final row = Map<String, dynamic>.from(await disputeRow());
      await store.upsertLocalDispute({
        ...row,
        'status': 'awaiting_merchant',
        'resolution_note': null,
      });
      expect((await disputeRow())['status'], 'partially_accepted');
      await pull([
        {'kind': 'entry', 'payload': serverEntry(dispute: 'open')},
        state(reversed: false, dispute: 'open'),
        customerRow(100),
        {'kind': 'balance', 'payload': balanceRow(100)},
      ]);
      expect((await entry())['is_reversed'], 1);
      expect((await entry())['dispute_status'], 'resolved');
      expect(await balance(), 70);
    });

    test('a refusal reopens it; retry and discard are exact', () async {
      await shop(disputed: true);
      await decide('partially_accepted', corrected: 70);
      await refuse(decision, 'Credit limit exceeded', '23514');
      expect(await balance(), 100);
      expect((await entry())['is_reversed'], 0);
      expect((await disputeRow())['status'], 'awaiting_merchant');

      await store.retryDeadLetterMutation(decision);
      expect(await balance(), 70);
      expect((await disputeRow())['status'], 'partially_accepted');

      await refuse(decision, 'Credit limit exceeded', '23514');
      await store.discardDeadLetterMutation(decision);
      expect(await balance(), 100);
      expect(await entryCount(), 1);
      expect(await command(decision), isNull);
      await decide('accepted');
      expect(await balance(), 0);
    });

    test('a refused rejection leaves a later amendment as it is', () async {
      await shop(disputed: true);
      await decide('rejected');
      await amend(70);
      expect(await balance(), 70);
      await refuse(decision, 'Not authorized', '42501');
      expect((await entry())['is_reversed'], 1);
      expect(await balance(), 70);
      await store.retryDeadLetterMutation(decision);
      expect((await disputeRow())['status'], 'rejected');
      expect((await entry())['is_reversed'], 1);
      expect(await balance(), 70);
    });

    test('its corrected amount is amended only after a download', () async {
      await shop(disputed: true);
      await decide('partially_accepted', corrected: 70);
      const corrected = 'e1940000-0000-4000-8000-000000000032';
      await store.completeDisputeDecision(
        clientRequestId: decision,
        resolution: 'partially_accepted',
        serverEntryId: corrected,
      );
      Future<void> amendCorrected() => store.saveEntryAmendmentOptimistic(
        entryId: corrected,
        amount: 60,
        description: 'البيان الجديد',
        reason: 'خطأ في الإدخال',
        requestId: request,
        reversalRequestId: reversalRequest,
        expectedRequestId: originalRequest,
      );
      await expectLater(amendCorrected(), throwsStateError);
      expect(await balance(), 70);
      await store.upsertLedgerEntryFromServer(
        serverEntry(
          id: corrected,
          requestId: 'a1940000-0000-4000-8000-000000000032',
          amount: 70,
        ),
      );
      await amendCorrected();
      expect(await balance(), 60);
    });

    test('one decided elsewhere is not reopened', () async {
      await shop(disputed: true);
      await decide('partially_accepted', corrected: 70);
      await store.upsertLocalDispute({
        ...Map<String, dynamic>.from(await disputeRow()),
        'status': 'accepted',
      });
      await pull([
        state(reversed: true, dispute: 'resolved'),
        customerRow(0),
        {'kind': 'balance', 'payload': balanceRow(0)},
      ]);
      await refuse(decision, 'Dispute is already resolved', '55000');
      expect(await balance(), 0);
      expect((await disputeRow())['status'], 'accepted');
      expect((await entry())['is_reversed'], 1);
      await expectLater(
        store.retryDeadLetterMutation(decision),
        throwsStateError,
      );
    });

    test('is refused here when the server would refuse it', () async {
      await shop(disputed: true, balance: 20, allowsCredit: false);
      // The server checks this before it posts the corrected amount.
      await expectLater(
        decide('partially_accepted', corrected: 90),
        throwsFormatException,
      );
      expect(await balance(), 20);
      expect((await disputeRow())['status'], 'awaiting_merchant');
      expect(await command(decision), isNull);
    });

    test('may lower a debt that stays above the credit limit', () async {
      await shop(disputed: true, balance: 200, limit: 120);
      await decide('partially_accepted', corrected: 90);
      expect(await balance(), 190);
    });
  });

  group('sending order', () {
    Future<int> addDebt(String requestId) async {
      await store.saveLedgerEntryOptimistic(
        entry: {
          'id': 'entry-$requestId',
          'business_id': business,
          'business_customer_id': customer,
          'entry_type': 'debt',
          'direction': 'debit',
          'amount': 5,
          'currency_code': 'YER',
          'description': 'دين لاحق',
          'occurred_at': '2026-10-21T00:00:00Z',
          'client_request_id': requestId,
          'sync_status': 'pending_insert',
        },
        commandType: 'create_ledger_entry',
        payload: {'p_business_customer_id': customer},
      );
      return (await command(requestId))!['id'] as int;
    }

    const later = 'a1940000-0000-4000-8000-000000000051';

    test('a later debt waits for an amendment and for a decision', () async {
      await shop();
      await amend(70);
      var id = await addDebt(later);
      expect(await store.hasEarlierUnsentEntryForCustomer(later, id), isTrue);
      expect(await store.hasEarlierCustomerWork(customer, id), isTrue);

      for (final (resolution, corrected) in [
        ('partially_accepted', 70.0),
        ('rejected', null),
      ]) {
        await shop(disputed: true);
        await decide(resolution, corrected: corrected);
        id = await addDebt(later);
        expect(await store.hasEarlierUnsentEntryForCustomer(later, id), isTrue);
        expect(await store.hasEarlierCustomerWork(customer, id), isTrue);
      }
    });

    test(
      'a correction waits for an earlier debt and a customer edit',
      () async {
        await shop();
        await addDebt(later);
        await amend(70);
        final id = (await command(request))!['id'] as int;
        expect(
          await store.hasEarlierUnsentEntryForCustomer(request, id),
          isTrue,
        );

        await shop(disputed: true);
        await store.enqueueMutation(
          commandType: customerProfileCommand,
          clientRequestId: later,
          payload: {'p_action': 'update'},
          localRefId: customer,
        );
        await decide('accepted');
        expect(
          (await command(decision))!['depends_on_client_request_id'],
          later,
        );
      },
    );
  });

  test('the version 14 database gains the amendments table', () async {
    await shop();
    final db = await store.database;
    final path = db.path;
    await db.execute('DROP TABLE local_ledger_entry_amendments');
    await db.execute('PRAGMA user_version=14');
    final account = store.accountId!;
    await store.lockAccount();
    await store.bindAccount(account);
    expect((await store.database).path, path);
    expect(await (await store.database).getVersion(), 15);
    expect(await balance(), 100);
    await amend(70);
    expect(await balance(), 70);
    expect(await store.getLocalEntryAmendments(original), hasLength(1));
  });
}
