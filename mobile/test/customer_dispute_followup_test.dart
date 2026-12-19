import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/features/customer/data/customer_disputes_repository.dart';
import 'package:muthbat/features/customer/data/customer_repository.dart';
import 'package:muthbat/features/customer/data/customer_outbox.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const owner = 'f1960000-0000-0000-0000-000000000001';
  const other = 'f1960000-0000-0000-0000-000000000002';
  late SupabaseClient client;
  var failPage = false, replyClosed = false, refuseShortObjection = false;
  final actions = <Map<String, dynamic>>[];
  final store = AppDatabase.instance;
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    final directory = await Directory.systemTemp.createTemp(
      'dispute-followup-',
    );
    await databaseFactoryFfi.setDatabasesPath(directory.path);
    await store.bindAccount(owner);
    client = SupabaseClient(
      'https://example.test',
      'test-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        http.Response respond(Object? value, [int status = 200]) =>
            http.Response(
              jsonEncode(value),
              status,
              headers: {'content-type': 'application/json'},
              request: request,
            );
        if (request.url.path.endsWith('/token')) {
          return respond({
            'access_token': 'test-token',
            'refresh_token': 'refresh',
            'expires_in': 3600,
            'token_type': 'bearer',
            'user': {
              'id': owner,
              'aud': 'authenticated',
              'created_at': '2026-01-01T00:00:00Z',
              'app_metadata': {},
              'user_metadata': {},
            },
          });
        }
        final payload = jsonDecode(request.body) as Map<String, dynamic>;
        if (request.url.path.endsWith('/customer_disputes_page')) {
          final offset = payload['p_after'] == null
              ? 0
              : int.parse(payload['p_after'] as String) + 1;
          if (failPage && offset > 0) {
            return respond({'code': '503', 'message': 'unavailable'}, 503);
          }
          return respond(
            List.generate(
              offset == 0
                  ? 50
                  : offset == 50
                  ? 1
                  : 0,
              (i) {
                final id = (offset + i).toString().padLeft(4, '0');
                return {
                  'id': id,
                  'document': {
                    'id': id,
                    'entry_id': 'entry-$id',
                    'status': 'awaiting_customer',
                    'business_name': 'متجري',
                    'description': 'اعتراض',
                    'created_at': '2026-10-22T00:00:00Z',
                    'entry': {'amount': 100, 'currency_code': 'YER'},
                    'messages': [
                      {
                        'id': 'message-$id',
                        'message': 'رد التاجر',
                        'sender_user_id': other,
                      },
                    ],
                  },
                };
              },
            ),
          );
        }
        if (request.url.path.endsWith('/submit_customer_action')) {
          actions.add(payload);
          if (replyClosed) {
            return respond({
              'code': '55000',
              'message': 'Dispute is already resolved',
            }, 400);
          }
          if (refuseShortObjection &&
              (payload['p_payload'] as Map)['kind'] == 'dispute') {
            return respond({
              'code': '23514',
              'message':
                  'new row for relation "disputes" violates check constraint "disputes_description_check"',
            }, 400);
          }
          return respond({'completed': true});
        }
        throw StateError('Unexpected request ${request.url}');
      }),
    );
    await client.auth.signInWithPassword(
      email: 'test@example.test',
      password: 'password',
    );
  });
  tearDownAll(() async {
    await client.dispose();
    await store.lockAccount();
  });
  test(
    'all pages and merchant messages persist; failed page cannot replace complete local data; accounts stay isolated',
    () async {
      final repo = CustomerDisputesRepository(client: client);
      await repo.sync(owner);
      expect(await repo.local(owner), hasLength(51));
      expect((await repo.local(owner)).first['messages'], hasLength(1));
      failPage = true;
      await expectLater(repo.sync(owner), throwsA(anything));
      expect(await repo.local(owner), hasLength(51));
      await store.lockAccount();
      await store.bindAccount(owner);
      expect(await repo.local(owner), hasLength(51));
      await store.bindAccount(other);
      expect(await repo.local(other), isEmpty);
      expect(await repo.local(owner), isEmpty);
      await expectLater(repo.sync(owner), throwsStateError);
      await store.bindAccount(owner);
    },
  );
  test(
    'offline replies retain the original receipt, rejected closed replies show actionable failure and can retry',
    () async {
      final repo = CustomerRepository(client: client);
      await repo.replyToDispute('dispute-1', '  توضيح للمتجر  ');
      final first = (await repo.pendingActions()).single;
      expect(jsonDecode(first['payload'] as String), {
        'kind': 'dispute_reply',
        'target_id': 'dispute-1',
        'message': 'توضيح للمتجر',
      });
      replyClosed = true;
      await repo.flushOutbox();
      final failed = (await repo.pendingActions()).single;
      expect(failed['status'], 'failed');
      expect(failed['error'], contains('تم إغلاق الاعتراض'));
      expect(failed['id'], first['id']);
      await repo.retryAction(first['id'] as String);
      replyClosed = false;
      await repo.flushOutbox();
      expect(await repo.pendingActions(), isEmpty);
      expect(actions.map((a) => a['p_request_id']).toSet(), {first['id']});
      expect(CustomerOutbox.changes.value, greaterThan(0));
    },
  );
  test(
    'an objection the server refuses fails clearly, does not hold back later requests and can be deleted',
    () async {
      final repo = CustomerRepository(client: client);
      await repo.openDispute(
        entryId: 'entry-short',
        reason: 'wrong_amount',
        description: 'المبلغ خطأ',
      );
      await repo.replyToDispute('dispute-1', 'رد بعد الاعتراض');
      refuseShortObjection = true;
      await repo.flushOutbox();
      refuseShortObjection = false;
      final left = await repo.pendingActions();
      expect(left, hasLength(1));
      expect(left.single['status'], 'failed');
      expect(left.single['error'], contains('5 أحرف'));
      expect(
        CustomerRepository.isFinalRefusal(left.single['error'] as String),
        isTrue,
      );
      await repo.discardAction(left.single['id'] as String);
      expect(await repo.pendingActions(), isEmpty);
    },
  );
  test(
    'a refused objection can be corrected and sent under the same request id',
    () async {
      final repo = CustomerRepository(client: client);
      await repo.openDispute(
        entryId: 'entry-fix',
        reason: 'wrong_amount',
        description: 'المبلغ خطأ',
      );
      refuseShortObjection = true;
      await repo.flushOutbox();
      refuseShortObjection = false;
      final failed = (await repo.pendingActions()).single;
      await expectLater(
        repo.reviseDispute(failed['id'] as String, 'خطأ'),
        throwsArgumentError,
      );
      await repo.reviseDispute(
        failed['id'] as String,
        'المبلغ المسجل 500 والصحيح 50',
      );
      await repo.flushOutbox();
      expect(await repo.pendingActions(), isEmpty);
      final sent = actions.last;
      expect(sent['p_request_id'], failed['id']);
      expect(
        (sent['p_payload'] as Map)['description'],
        'المبلغ المسجل 500 والصحيح 50',
      );
    },
  );
  test(
    'objections shorter than the server allows are refused before saving',
    () async {
      final repo = CustomerRepository(client: client);
      await expectLater(
        repo.openDispute(
          entryId: 'entry-tiny',
          reason: 'wrong_amount',
          description: 'خطأ',
        ),
        throwsArgumentError,
      );
      expect(await repo.pendingActions(), isEmpty);
    },
  );
  test(
    'customer-friendly states distinguish delivery, response and financial outcomes',
    () {
      expect(customerDisputeStatus('awaiting_customer'), 'التاجر يحتاج ردك');
      expect(customerDisputeStatus('rejected'), contains('بقي المبلغ'));
      expect(customerDisputeStatus('accepted'), contains('أُلغي أثر'));
      expect(customerDisputeOpen('rejected'), isFalse);
      expect(customerDisputeOpen('awaiting_customer'), isTrue);
    },
  );
}
