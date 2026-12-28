import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_auth/local_auth.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/security/app_lock_service.dart';
import 'package:muthbat/core/security/biometric_auth.dart';
import 'package:muthbat/features/auth/data/business_access_repository.dart';
import 'package:muthbat/features/merchant/data/merchant_api_exception.dart';
import 'package:muthbat/features/merchant/data/merchant_repository.dart';
import 'package:muthbat/features/sync/presentation/rejected_operations_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const owner = 'a1940000-0000-0000-0000-000000000001';
  const store = 'b1940000-0000-0000-0000-000000000001';
  late AppDatabase db;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    final folder = await Directory.systemTemp.createTemp('merchant-settings-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
    db = AppDatabase.instance;
    await db.bindAccount(owner);
    await db.saveBusiness({
      'id': store,
      'owner_user_id': owner,
      'name': 'متجر',
      'business_type': 'grocery',
      'currency_code': 'YER',
      'additional_currencies': jsonEncode(['USD']),
      'is_active': 1,
    });
  });

  tearDown(() async {
    await db.lockAccount();
  });

  Future<void> debt(String id, String currency) => db.saveLedgerEntryOptimistic(
    entry: {
      'id': 'entry-$id',
      'business_id': store,
      'business_customer_id': 'cust-1',
      'entry_type': 'debt',
      'direction': 'debit',
      'amount': 30,
      'currency_code': currency,
      'description': 'دين',
      'occurred_at': '2026-12-19T00:00:00Z',
      'client_request_id': id,
      'sync_status': 'pending_insert',
      'created_at': '2026-12-19T00:00:00Z',
    },
    commandType: 'create_ledger_entry',
    payload: {'p_business_customer_id': 'cust-1'},
  );

  test('a currency that has entries cannot be switched off', () async {
    await db.upsertBusinessCustomer({
      'id': 'cust-1',
      'business_id': store,
      'local_display_name': 'عميل',
    });
    await debt('usd-debt', 'USD');
    final repository = MerchantRepository(requestSync: () {});
    await expectLater(
      repository.updateBusinessCurrencies(
        businessId: store,
        additionalCurrencies: const [],
      ),
      throwsA(
        isA<MerchantApiException>().having(
          (e) => e.code,
          'code',
          'currency_in_use',
        ),
      ),
    );
    // Nothing was queued and the currency stays on.
    final row = (await (await db.database).query('local_businesses')).single;
    expect(jsonDecode(row['additional_currencies'] as String), ['USD']);
    expect(await db.getPendingMutationsCount(), 1);
  });

  test(
    'changing currencies again offline keeps the place in the queue',
    () async {
      await db.upsertBusinessCustomer({
        'id': 'cust-1',
        'business_id': store,
        'local_display_name': 'عميل',
      });
      final repository = MerchantRepository(requestSync: () {});
      Future<void> enable(List<String> codes) =>
          repository.updateBusinessCurrencies(
            businessId: store,
            additionalCurrencies: codes,
          );
      await enable(const ['SAR', 'USD']);
      await debt('sar-debt', 'SAR');
      // Tried once without an answer, then changed again.
      await (await db.database).update(
        'offline_mutations_queue',
        {
          'status': 'failed',
          'attempt_count': 2,
          'next_retry_at': '2099-01-01T00:00:00Z',
        },
        where: "command_type='update_business_currencies_idempotent'",
      );
      await enable(const ['SAR']);
      final rows = await (await db.database).query(
        'offline_mutations_queue',
        orderBy: 'id',
      );
      expect(rows.map((r) => r['command_type']), [
        'update_business_currencies_idempotent',
        'create_ledger_entry',
      ]);
      final payload = jsonDecode(rows.first['payload_json'] as String) as Map;
      expect(payload['p_additional_currencies'], ['SAR']);
      expect(jsonDecode(payload['previous'] as String), ['USD']);
      expect(rows.first['status'], 'pending');
      expect(rows.first['attempt_count'], 0);
      expect(rows.first['next_retry_at'], isNull);
      expect(
        await db.hasEarlierUnsentCurrencyChange(rows.last['id'] as int),
        isTrue,
        reason: 'the debt still waits for its currency',
      );
    },
  );

  test('an entry waits for an earlier currency change to be sent', () async {
    final repository = MerchantRepository(requestSync: () {});
    await repository.updateBusinessCurrencies(
      businessId: store,
      additionalCurrencies: const ['USD', 'SAR'],
    );
    final rows = await (await db.database).query(
      'offline_mutations_queue',
      orderBy: 'id',
    );
    final change = rows.single;
    expect(
      await db.hasEarlierUnsentCurrencyChange((change['id'] as int) + 1),
      isTrue,
    );
    await db.markMutationDeadLetter(
      change['client_request_id'] as String,
      attemptCount: 1,
      error: 'refused',
    );
    expect(
      await db.hasEarlierUnsentCurrencyChange((change['id'] as int) + 1),
      isFalse,
    );
  });

  test('a refused store edit no longer hides the server values', () async {
    final id = await db.enqueueMutation(
      commandType: 'update_business_profile',
      payload: {},
      localRefId: store,
    );
    await db.markMutationDeadLetter(id, attemptCount: 1, error: 'too long');
    await db.saveBusiness({
      'id': store,
      'owner_user_id': owner,
      'name': 'الاسم من الخادم',
      'business_type': 'grocery',
      'currency_code': 'YER',
      'is_active': 1,
    });
    final row = (await (await db.database).query('local_businesses')).single;
    expect(row['name'], 'الاسم من الخادم');
  });

  test(
    'a store the account was removed from is purged, its own is not',
    () async {
      const other = 'b1940000-0000-0000-0000-000000000002';
      await db.saveBusiness({
        'id': other,
        'owner_user_id': 'someone-else',
        'name': 'متجر آخر',
        'business_type': 'grocery',
        'currency_code': 'YER',
        'is_active': 1,
      });
      for (final business in [store, other]) {
        await db.upsertBusinessCustomer({
          'id': 'cust-$business',
          'business_id': business,
          'local_display_name': 'عميل',
          'phone': '+967700000000',
        });
      }
      await db.purgeRevokedBusiness(other);
      await db.purgeRevokedBusiness(store);
      final customers = await (await db.database).query(
        'local_business_customers',
      );
      expect(customers.map((c) => c['business_id']), [store]);
      final stores = await (await db.database).query('local_businesses');
      expect(stores.map((s) => s['id']), [store]);
    },
  );

  test('leaving a store drops what was still queued for it', () async {
    const other = 'b1940000-0000-0000-0000-000000000003';
    await db.saveBusiness({
      'id': other,
      'owner_user_id': 'someone-else',
      'name': 'متجر آخر',
      'business_type': 'grocery',
      'currency_code': 'YER',
      'is_active': 1,
    });
    await db.upsertLocalDispute({
      'id': 'dispute-other',
      'entry_id': 'entry-other',
      'business_id': other,
      'customer_id': 'customer-1',
      'reason': 'wrong_amount',
      'description': '',
      'status': 'awaiting_merchant',
      'created_at': '2026-12-27T10:00:00Z',
    });
    final reply = await db.enqueueMutation(
      commandType: 'add_dispute_message',
      payload: {'p_dispute_id': 'dispute-other', 'p_message': 'رد'},
      localRefId: 'message-1',
    );
    await db.markMutationDeadLetter(
      reply,
      attemptCount: 1,
      error: 'Not authorized as merchant',
      errorCode: '42501',
    );
    final mine = await db.enqueueMutation(
      commandType: 'update_business_profile',
      payload: {'p_business_id': store},
      localRefId: store,
    );
    await db.purgeRevokedBusiness(other);
    final left = await (await db.database).query('offline_mutations_queue');
    expect(left.map((row) => row['client_request_id']), [mine]);
  });

  test('a refused dispute reply can be removed from the device', () async {
    final reply = await db.enqueueMutation(
      commandType: 'add_dispute_message',
      payload: {'p_dispute_id': 'dispute-1', 'p_message': 'رد'},
      localRefId: 'message-1',
    );
    await db.markMutationDeadLetter(
      reply,
      attemptCount: 1,
      error: 'Not authorized as merchant',
      errorCode: '42501',
    );
    await db.discardDeadLetterMutation(reply);
    expect(await db.getDeadLetterCount(), 0);
    expect(
      rejectionReason(
        'Not authorized as merchant',
        code: '42501',
        command: 'add_dispute_message',
      ),
      contains('احذف الرد'),
    );
  });

  test('known server refusals are explained in Arabic', () {
    expect(
      rejectionReason('Accounting period is closed for 2026-11-30'),
      contains('فترة محاسبية مقفلة'),
    );
    expect(
      rejectionReason('Currency not allowed for this business'),
      contains('غير مفعّلة'),
    );
    expect(rejectionReason(null), 'رفض الخادم العملية');
    expect(rejectionReason('something new'), 'something new');
  });

  test('plan refusals point to the upgrade', () {
    expect(isPlanLimitRejection('plan_limit_reached'), isTrue);
    expect(isPlanLimitRejection(null, code: 'PLN01'), isTrue);
    expect(isPlanLimitRejection('Not authorized'), isFalse);
    expect(
      rejectionReason('plan_feature_unavailable', code: 'PLN01'),
      contains('«خطتي»'),
    );
  });

  test('an admin may edit the store, other staff may not', () async {
    const other = 'b1940000-0000-0000-0000-000000000003';
    await db.saveBusiness({
      'id': other,
      'owner_user_id': 'someone-else',
      'name': 'متجر آخر',
      'business_type': 'grocery',
      'currency_code': 'YER',
      'is_active': 1,
    });
    Future<void> role(String value) => db.setSyncStateValue(
      BusinessAccessRepository.cacheKey,
      jsonEncode({'user_id': owner, 'business_id': other, 'role': value}),
    );
    final repository = MerchantRepository(requestSync: () {});
    Future<void> save() => repository.updateBusinessProfile(
      businessId: other,
      name: 'اسم جديد',
      businessType: 'grocery',
      countryCode: 'YE',
      city: '',
      address: '',
      contactPhone: '',
      timezone: 'Asia/Aden',
    );
    Future<void> currencies() => repository.updateBusinessCurrencies(
      businessId: other,
      additionalCurrencies: const ['USD'],
    );
    final refused = throwsA(
      isA<MerchantApiException>().having((e) => e.code, 'code', '42501'),
    );
    await role('cashier');
    await expectLater(save(), refused);
    await expectLater(currencies(), refused);
    expect(await db.getPendingMutationsCount(), 0);
    await role('admin');
    await save();
    await currencies();
    expect(await db.getPendingMutationsCount(), 2);
  });

  test('the attempt that starts the lockout says so', () async {
    SharedPreferences.setMockInitialValues({
      'app_lock_lockout_until_v1': DateTime.now()
          .add(const Duration(seconds: 30))
          .millisecondsSinceEpoch,
    });
    expect(
      await AppLockService.instance.pinRefusalMessage(),
      contains('محاولات كثيرة خاطئة'),
    );
    SharedPreferences.setMockInitialValues({});
    expect(
      await AppLockService.instance.pinRefusalMessage(),
      'رمز القفل غير صحيح',
    );
  });

  test('fingerprint failures are explained, a cancel is not', () {
    expect(
      biometricFailureMessage(LocalAuthExceptionCode.noBiometricsEnrolled),
      contains('سجّله من إعدادات الهاتف'),
    );
    expect(
      biometricFailureMessage(LocalAuthExceptionCode.biometricLockout),
      contains('موقوفة مؤقتًا'),
    );
    expect(
      biometricFailureMessage(LocalAuthExceptionCode.userCanceled),
      isNull,
    );
  });
}
