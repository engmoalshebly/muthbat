import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/features/customer/data/customer_repository.dart';
import 'package:muthbat/features/payment_notices/payment_notice_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const owner = 'f2600000-0000-0000-0000-000000000001';
  const account = 'f2600000-0000-0000-0000-000000000002';
  const noticeId = 'f2600000-0000-0000-0000-0000000000a1';
  final store = AppDatabase.instance;
  late Directory folder;
  late SupabaseClient client;
  late CustomerRepository customer;
  late PaymentNoticeRepository notices;
  final calls = <String>[];
  final sent = <String, Map<String, dynamic>>{};
  var receiptThere = false;
  var uploadStatus = 201;
  Map<String, Object?>? submitError;
  Completer<void>? actionGate, actionStarted;
  List<Map<String, dynamic>> Function(Uri)? noticeRows;

  Future<http.Response> server(http.Request request) async {
    http.Response respond(Object? data, [int status = 200]) => http.Response(
      jsonEncode(data),
      status,
      headers: {'content-type': 'application/json'},
      request: request,
    );
    final path = request.url.path;
    if (path.endsWith('/token')) {
      String encode(Object value) =>
          base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
      return respond({
        'access_token':
            '${encode({'alg': 'HS256', 'typ': 'JWT'})}.${encode({'sub': owner, 'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600})}.test',
        'refresh_token': 'r',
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
    final name = path.split('/').last;
    calls.add(name);
    switch (name) {
      case 'submit_payment_notice':
        if (submitError != null) return respond(submitError, 400);
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        sent[body['p_client_request_id'] as String] = body;
        return respond(noticeId);
      case 'submit_customer_action':
        final gate = actionGate;
        if (gate != null) {
          actionStarted!.complete();
          await gate.future;
        }
        return respond({'completed': true});
      case 'payment_notices':
        if (noticeRows case final rows?) return respond(rows(request.url));
        return respond([
          {'receipt_file_id': receiptThere ? 'file' : null},
        ]);
      case 'signed-document-upload':
        final body = jsonDecode(request.body) as Map;
        expect(body['entityType'], 'payment_notice');
        expect(body['entityId'], noticeId);
        if (uploadStatus != 201) return respond({'error': 'x'}, uploadStatus);
        return respond({
          'signedUrl': 'https://example.test/put',
          'uploadSessionId': 's',
        }, 201);
      case 'put':
        return http.Response('', 200, request: request);
      case 'finalize-document-upload':
        receiptThere = true;
        return respond({'fileId': 'file'}, 201);
    }
    return respond([]);
  }

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    folder = await Directory.systemTemp.createTemp('payment-notice-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
    await store.bindAccount(owner);
    client = SupabaseClient(
      'https://example.test',
      'test-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient(server),
    );
    await client.auth.signInWithPassword(
      email: 'a@example.test',
      password: 'p',
    );
    customer = CustomerRepository(client: client);
    notices = PaymentNoticeRepository(client: client);
  });
  tearDownAll(() async {
    await store.lockAccount();
    await client.dispose();
  });
  setUp(() async {
    calls.clear();
    sent.clear();
    receiptThere = false;
    uploadStatus = 201;
    submitError = null;
    actionGate = actionStarted = null;
    for (final action in await customer.pendingActions()) {
      await (await store.database).delete(
        'customer_outbox',
        where: 'id=?',
        whereArgs: [action['id']],
      );
    }
  });

  Future<void> submit({bool photo = true}) {
    final file = File('${folder.path}/photo.jpg')..writeAsBytesSync([1, 2, 3]);
    return notices.submit(
      businessCustomerId: account,
      amount: '250.5',
      currencyCode: 'YER',
      paymentMethod: 'bank_transfer',
      referenceNumber: '99',
      imagePath: photo ? file.path : null,
    );
  }

  Future<void> flush() =>
      http.runWithClient(customer.flushOutbox, () => MockClient(server));

  Future<Map<String, dynamic>> only() async =>
      (await customer.pendingActions()).single;
  Future<File> photoFile() async => File(
    (jsonDecode((await only())['payload'] as String) as Map)['image_path']
        as String,
  );

  test('a notice waits on the device with its photo, then goes once', () async {
    await submit();
    final kept = await photoFile();
    await store.pruneOrphanAttachments();
    expect(kept.existsSync(), isTrue, reason: 'the sweep leaves it alone');
    final waiting = (await notices.mine(account, refresh: false)).single;
    expect(waiting.status, PaymentNotice.queued);
    expect(waiting.amount, 250.5);

    await flush();
    expect(sent.values.single, containsPair('p_amount', '250.5'));
    expect(sent.values.single, containsPair('p_has_receipt', true));
    expect(calls, contains('finalize-document-upload'));
    expect(await customer.pendingActions(), isEmpty);
    expect(kept.existsSync(), isFalse, reason: 'sent, so not kept');
  });

  test('an old notice still waiting is not lost behind newer ones', () async {
    Map<String, dynamic> row(String id, String status, int day) => {
      'id': id,
      'client_request_id': id,
      'business_customer_id': account,
      'amount': 100,
      'currency_code': 'YER',
      'created_at': DateTime.utc(2026, 12, day).toIso8601String(),
      'status': status,
    };
    // The history page is full of newer notices; the waiting one is older.
    noticeRows = (url) => url.query.contains('status=eq.pending')
        ? [row('old-waiting', 'pending', 1), row('new-waiting', 'pending', 20)]
        : [row('new-waiting', 'pending', 20), row('settled', 'confirmed', 19)];
    addTearDown(() => noticeRows = null);
    for (final read in [notices.mineAll(), notices.mine(account)]) {
      expect((await read).map((n) => n.id), [
        'new-waiting',
        'settled',
        'old-waiting',
      ]);
    }
    // And it is still there from what was saved, without a connection.
    expect(
      (await notices.mineAll(refresh: false)).where((n) => n.isPending),
      hasLength(2),
    );
  });

  test('two parts of the app sending at once deliver the photo once', () async {
    await submit();
    await customer.confirmEntry('f2600000-0000-0000-0000-0000000000b3');
    final other = CustomerRepository(client: client);
    await Future.wait([
      flush(),
      http.runWithClient(other.flushOutbox, () => MockClient(server)),
    ]);
    expect(calls.where((c) => c == 'submit_payment_notice'), hasLength(1));
    expect(calls.where((c) => c == 'signed-document-upload'), hasLength(1));
    expect(calls, contains('submit_customer_action'));
    expect(await customer.pendingActions(), isEmpty);
  });

  test('a sender with an old list does not repeat what has gone', () async {
    // The other request is sent first and answered late, so this sender still
    // has the notice in its list after the second one has delivered it.
    await customer.confirmEntry('f2600000-0000-0000-0000-0000000000b4');
    await submit();
    actionGate = Completer<void>();
    actionStarted = Completer<void>();
    final late = flush();
    await actionStarted!.future;
    final gate = actionGate!;
    actionGate = null;
    final other = CustomerRepository(client: client);
    await http.runWithClient(other.flushOutbox, () => MockClient(server));
    expect(receiptThere, isTrue);
    gate.complete();
    await late;
    expect(calls.where((c) => c == 'submit_payment_notice'), hasLength(1));
    expect(calls.where((c) => c == 'signed-document-upload'), hasLength(1));
    expect(await customer.pendingActions(), isEmpty);
  });

  test('a photo that fails for now is tried again without a second notice, '
      'and holds nothing back', () async {
    await submit();
    await customer.confirmEntry('f2600000-0000-0000-0000-0000000000b1');
    uploadStatus = 500;
    await flush();
    expect(calls, contains('submit_customer_action'));
    expect((await only())['status'], 'pending');

    uploadStatus = 201;
    await flush();
    expect(await customer.pendingActions(), isEmpty);
    expect(sent, hasLength(1), reason: 'the same request id both times');
  });

  test(
    'a photo that arrived although the answer was lost is not refused',
    () async {
      await submit();
      receiptThere = true;
      await flush();
      expect(calls, isNot(contains('signed-document-upload')));
      expect(await customer.pendingActions(), isEmpty);
    },
  );

  test(
    'a full store is told to the customer; the notice itself arrived',
    () async {
      await submit();
      final kept = await photoFile();
      uploadStatus = 402;
      await flush();
      final action = await only();
      expect(action['status'], 'failed');
      expect(action['error'], contains('دون الصورة'));
      expect(kept.existsSync(), isTrue, reason: 'it can be tried again');

      await customer.discardAction(action['id'] as String);
      expect(await customer.pendingActions(), isEmpty);
      expect(kept.existsSync(), isFalse);
    },
  );

  test('a refused notice says why in Arabic', () async {
    await submit(photo: false);
    submitError = {'code': '54000', 'message': 'too_many_pending_notices'};
    await flush();
    expect((await only())['error'], contains('5 بلاغات'));
  });

  test(
    'a server without the feature yet does not block other requests',
    () async {
      await submit(photo: false);
      await customer.confirmEntry('f2600000-0000-0000-0000-0000000000b2');
      submitError = {'code': 'PGRST202', 'message': 'no function'};
      await flush();
      expect((await only())['status'], 'pending');
      expect(calls, contains('submit_customer_action'));
    },
  );
}
