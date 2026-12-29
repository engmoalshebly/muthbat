import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/finance/money.dart';
import 'package:muthbat/core/services/network_status.dart';
import 'package:muthbat/core/sync/sync_policy.dart';
import 'package:muthbat/features/store_cash/data/cash_receipt_repository.dart';
import 'package:muthbat/features/store_cash/data/store_cash_entry.dart';
import 'package:muthbat/features/store_cash/data/store_cash_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _user = 'c6800000-0000-0000-0000-000000000001';
const _other = 'c6800000-0000-0000-0000-000000000002';
const _biz = 'c6800000-0000-0000-0000-0000000000b1';

/// Runs [then] when the file at [path] is looked for.
final class _OnFile extends IOOverrides {
  _OnFile(this.path, this.then);
  final String path;
  final Future<void> Function() then;

  @override
  File createFile(String path) =>
      path == this.path ? _WatchedFile(then) : super.createFile(path);
}

class _WatchedFile extends Fake implements File {
  _WatchedFile(this.then);
  final Future<void> Function() then;

  @override
  Future<bool> exists() async {
    await then();
    return false;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = AppDatabase.instance;
  late Directory folder;
  late SupabaseClient client;
  late StoreCashRepository repository;

  /// The server's entries by request id, and the content of its files.
  final server = <String, Map<String, dynamic>>{};
  final files = <String, List<int>>{};

  /// What the storage last received.
  var received = <int>[];

  /// Status of the answer about a stored file.
  var filesStatus = 200;
  final calls = <String>[];
  var clock = 0;
  var offline = false;

  /// Status of the answer to a new upload; 201 accepts it.
  var sessionStatus = 201;

  /// Status of the storage's answer to the file itself.
  var putStatus = 200;

  /// Status of the answer once the file is there; 201 links it.
  var finalizeStatus = 201;

  /// The file is linked, and the answer is still [finalizeStatus].
  var linkAnyway = false;

  /// The file is linked, and the answer never arrives.
  var loseFinalize = false;

  /// The correction is stored, and the answer never arrives.
  var loseAmend = false;

  /// The migration has not run: no receipt columns.
  var oldServer = false;
  (String, String)? refusal;

  /// The server's id of the entry whose upload began last.
  var uploading = '';

  /// Runs after an entry was looked up, before the answer is sent.
  Future<void> Function()? onLookup;

  /// Runs while the file is on its way.
  Future<void> Function()? onPut;

  String tick() => DateTime.utc(2026, 1, 1, 0, 0, clock++).toIso8601String();

  Map<String, dynamic> byServerId(String id) =>
      server.values.singleWhere((row) => row['id'] == id);

  /// What the server does with a correction, whoever asks for it.
  void correct(String id, String newId, String receipt, {num amount = 15}) {
    final original = server[id]!;
    final at = tick();
    original
      ..['voided_at'] = at
      ..['updated_at'] = at;
    server[newId] = {
      ...original,
      'id': 'srv-$newId',
      'client_request_id': newId,
      'amount': amount,
      'replaces_entry_id': original['id'],
      'has_receipt': receipt == 'keep'
          ? original['has_receipt']
          : receipt == 'replace',
      'receipt_file_id': receipt == 'keep' ? original['receipt_file_id'] : null,
      'voided_at': null,
    };
  }

  Future<http.Response> answer(http.Request request) async {
    if (offline) throw const SocketException('offline');
    http.Response reply(Object? body, [int status = 200]) =>
        http.Response.bytes(
          utf8.encode(jsonEncode(body)),
          status,
          headers: {'content-type': 'application/json'},
          request: request,
        );
    final name = request.url.pathSegments.last;
    calls.add(name);
    if (request.url.host == 'files.test') {
      await onPut?.call();
      received = request.bodyBytes;
      return http.Response('', putStatus, request: request);
    }
    if (request.url.path.contains('/object/sign/')) {
      return request.method == 'POST'
          ? reply({'signedURL': '/object/sign/ledger-documents/$name?token=t'})
          : http.Response.bytes(files[name]!, 200, request: request);
    }
    if (request.method == 'GET') {
      if (name == 'files') {
        final id = request.url.queryParameters['id']!.substring(3);
        if (filesStatus == 0) throw const SocketException('cut off');
        if (filesStatus >= 500) {
          return http.Response('down', filesStatus, request: request);
        }
        if (filesStatus != 200) {
          return reply({'code': '42501', 'message': 'denied'}, filesStatus);
        }
        return reply({
          'bucket_id': 'ledger-documents',
          'object_path': id,
          'sha256_hex': '${sha256.convert(files[id]!)}',
        });
      }
      if (oldServer) {
        return reply({'code': '42703', 'message': 'no column'}, 400);
      }
      final id = request.url.queryParameters['id'];
      final found = reply([
        for (final row in server.values)
          if (id == null || id == 'eq.${row['id']}') row,
      ]);
      if (id != null) await onLookup?.call();
      return found;
    }
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    bool takesPhoto(String id) =>
        byServerId(id)['receipt_file_id'] == null &&
        byServerId(id)['voided_at'] == null;
    switch (name) {
      case 'signed-document-upload':
        expect(body['entityType'], 'store_cash_entry');
        final id = body['entityId'] as String;
        if (sessionStatus != 201) return reply({}, sessionStatus);
        if (!takesPhoto(id)) return reply({}, 403);
        uploading = id;
        return reply({
          'signedUrl': 'https://files.test/put',
          'uploadSessionId': id,
        }, 201);
      case 'finalize-document-upload':
        final id = body['uploadSessionId'] as String;
        if (finalizeStatus != 201 && !linkAnyway) {
          return reply({}, finalizeStatus);
        }
        if (!takesPhoto(id)) return reply({}, 403);
        byServerId(id)
          ..['receipt_file_id'] = 'file-$id.jpg'
          ..['has_receipt'] = true
          ..['updated_at'] = tick();
        files['file-$id.jpg'] = received;
        if (loseFinalize) throw const SocketException('cut off');
        return reply({'fileId': 'file-$id.jpg'}, finalizeStatus);
    }
    if (refusal case (final code, final message)) {
      return reply({'code': code, 'message': message}, 400);
    }
    final id = body['p_client_request_id'] as String;
    switch (name) {
      case 'record_store_cash_entry':
        final at = tick();
        server.putIfAbsent(
          id,
          () => {
            'id': 'srv-$id',
            'client_request_id': id,
            'kind': body['p_kind'],
            'category': body['p_category'],
            'amount': num.parse('${body['p_amount']}'),
            'currency_code': body['p_currency_code'],
            'payment_method': body['p_payment_method'],
            'note': body['p_note'],
            'payee': body['p_payee'],
            'entry_date': body['p_entry_date'],
            'has_receipt': body['p_has_receipt'],
            'receipt_file_id': null,
            'replaces_entry_id': null,
            'created_by_user_id': _user,
            'created_at': at,
            'updated_at': at,
            'voided_at': null,
          },
        );
      case 'amend_store_cash_entry':
        final newId = body['p_new_client_request_id'] as String;
        if (!server.containsKey(newId)) {
          correct(id, newId, body['p_receipt'] as String);
        }
        if (loseAmend) throw const SocketException('cut off');
        return reply('srv-$newId');
      case 'void_store_cash_entry':
        server[id]!['voided_at'] = tick();
      case 'clear_store_cash_receipt':
        final row = server[id]!;
        if (takesPhoto(row['id'] as String)) row['has_receipt'] = false;
        return reply(null);
    }
    return reply('srv-$id');
  }

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    folder = await Directory.systemTemp.createTemp('cash-receipt-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
    await store.bindAccount(_user);
    client = SupabaseClient(
      'http://localhost:54321',
      'test-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient(answer),
    );
    String enc(Object v) =>
        base64Url.encode(utf8.encode(jsonEncode(v))).replaceAll('=', '');
    final exp = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
    await client.auth.recoverSession(
      jsonEncode({
        'access_token':
            '${enc({'alg': 'HS256', 'typ': 'JWT'})}.${enc({'sub': _user, 'exp': exp})}.test',
        'refresh_token': 'r',
        'expires_in': 3600,
        'expires_at': exp,
        'token_type': 'bearer',
        'user': {
          'id': _user,
          'aud': 'authenticated',
          'role': 'authenticated',
          'created_at': '2026-01-01T00:00:00Z',
          'app_metadata': <String, Object>{},
          'user_metadata': <String, Object>{},
        },
      }),
    );
    repository = StoreCashRepository(client: client);
  });

  tearDownAll(() async {
    NetworkStatus.debugOnline = null;
    await store.lockAccount();
    await client.dispose();
  });

  setUp(() async {
    server.clear();
    files.clear();
    calls.clear();
    offline = loseFinalize = loseAmend = oldServer = linkAnyway = false;
    sessionStatus = finalizeStatus = 201;
    putStatus = filesStatus = 200;
    refusal = null;
    onPut = onLookup = null;
    NetworkStatus.debugOnline = () async => !offline;
    final db = await store.database;
    await db.execute('DROP TABLE IF EXISTS ${StoreCashRepository.table}');
    await StoreCashRepository.createTable(db);
    await db.delete(
      'local_sync_state',
      where: "key LIKE 'store_cash_cursor:%'",
    );
  });

  var picked = 0;

  /// A photo as the picker hands it out.
  String pick() => (File(
    '${folder.path}/picked-${picked++}.jpg',
  )..writeAsBytesSync([picked])).path;

  /// The app's own copy of a new photo, as the form makes it.
  Future<String> photo() async {
    final kept = await store.persistAttachment(pick());
    await store.finishAttachmentSave(kept, saved: true);
    return kept;
  }

  Future<String> add({String? receipt}) => repository.add(
    _user,
    businessId: _biz,
    kind: CashEntryKind.expense,
    category: 'rent',
    amount: Money.fromText('10'),
    currency: 'YER',
    paymentMethod: 'cash',
    date: DateTime(2026, 12, 20),
    receiptPath: receipt,
  );

  Future<String> amend(
    String id, {
    ReceiptChange receipt = ReceiptChange.keep,
    String? path,
  }) => repository.amend(
    _user,
    id,
    role: 'owner',
    category: 'rent',
    amount: Money.fromText('15'),
    currency: 'YER',
    paymentMethod: 'cash',
    date: DateTime(2026, 12, 20),
    receipt: receipt,
    receiptPath: path,
  );

  Future<T> online<T>(Future<T> Function() body) =>
      http.runWithClient(body, () => MockClient(answer));

  /// Sends the entries, and waits for the photos that follow.
  Future<void> flush() => online(() async {
    await repository.flush(_user);
    await repository.photosDone();
  });
  Future<void> pull() => repository.pull(_user, _biz, 'owner');
  Future<void> attach(String id, {String role = 'cashier'}) =>
      repository.attachReceipt(_user, id, pick(), role: role);

  Future<StoreCashEntry> entry(String id) async =>
      (await repository.find(_user, id))!;
  Future<Object?> column(String id, String name) async =>
      (await (await store.database).query(
        StoreCashRepository.table,
        where: 'request_id=?',
        whereArgs: [id],
      )).single[name];
  Future<void> setRow(String id, Map<String, Object?> values) async =>
      (await store.database).update(
        StoreCashRepository.table,
        values,
        where: 'request_id=?',
        whereArgs: [id],
      );

  int count(String name) => calls.where((c) => c == name).length;
  int uploads() => count('finalize-document-upload');
  bool exists(String path) => File(path).existsSync();
  final notAllowed = throwsA(
    isA<StateError>().having((e) => e.message, 'message', 'not_allowed'),
  );

  /// An entry the server has, whose photo is still here.
  Future<(String, String)> waitingPhoto() async {
    final path = await photo();
    final id = await add(receipt: path);
    sessionStatus = 500;
    await flush();
    sessionStatus = 201;
    expect((await entry(id)).receiptState, ReceiptState.pending);
    calls.clear();
    return (id, path);
  }

  test(
    'the receipt is uploaded after the entry is accepted, in the same run',
    () async {
      final path = await photo();
      final id = await add(receipt: path);
      await flush();
      expect(calls, [
        'record_store_cash_entry',
        'signed-document-upload',
        'put',
        'finalize-document-upload',
      ]);
      final sent = await entry(id);
      expect(sent.receiptState, ReceiptState.uploaded);
      expect(sent.receiptFileId, 'file-srv-$id.jpg');
      expect(sent.receiptPath, path);
      expect(exists(path), isTrue);
      expect(sent.unsent, isFalse);
      expect(await repository.unsentCount(_user), 0);
      await flush();
      expect(uploads(), 1);
    },
  );

  test(
    'a failed upload leaves the entry sent and the receipt waiting',
    () async {
      final id = await add(receipt: await photo());
      final later = await add();
      for (final fail in [
        () => sessionStatus = 500,
        () => sessionStatus = 401,
        () => putStatus = 503,
        () => onPut = () async => throw const SocketException('cut off'),
      ]) {
        sessionStatus = 201;
        putStatus = 200;
        fail();
        await flush();
        expect((await entry(id)).status, CashEntryStatus.synced);
        expect((await entry(id)).receiptState, ReceiptState.pending);
        expect(await column(id, 'attempts'), 0);
        expect((await entry(later)).status, CashEntryStatus.synced);
      }
      expect(count('record_store_cash_entry'), 2);
      onPut = null;
      sessionStatus = 201;
      putStatus = 200;
      await flush();
      expect((await entry(id)).receiptState, ReceiptState.uploaded);
      expect(count('record_store_cash_entry'), 2);
    },
  );

  test(
    'a refused receipt says why, and can be tried again or dropped',
    () async {
      final path = await photo();
      final id = await add(receipt: path);
      for (final (status, text) in const [
        (402, 'امتلأت مساحة التخزين في خطة المتجر.'),
        (403, 'لا يُسمح بإرفاق صورة لهذه العملية.'),
        (413, 'الصورة أكبر من 10 ميغابايت أو نوعها غير مدعوم.'),
        (422, 'الصورة أكبر من 10 ميغابايت أو نوعها غير مدعوم.'),
      ]) {
        sessionStatus = status;
        await repository.retryReceipt(_user, id);
        await flush();
        expect((await entry(id)).status, CashEntryStatus.synced);
        expect((await entry(id)).receiptState, ReceiptState.refused);
        expect((await entry(id)).receiptError, text);
        expect((await entry(id)).counts, isTrue);
      }
      // Refused by the storage itself, and then not tried on its own.
      sessionStatus = 201;
      putStatus = 413;
      await repository.retryReceipt(_user, id);
      await flush();
      expect((await entry(id)).receiptState, ReceiptState.refused);
      calls.clear();
      await flush();
      expect(calls, isEmpty);

      putStatus = 200;
      await repository.retryReceipt(_user, id);
      expect((await entry(id)).receiptState, ReceiptState.pending);
      expect((await entry(id)).receiptError, isNull);
      await flush();
      expect((await entry(id)).receiptState, ReceiptState.uploaded);
      // An uploaded one is changed only by a correction.
      await repository.dropReceipt(_user, id);
      expect((await entry(id)).receiptState, ReceiptState.uploaded);
      expect(exists(path), isTrue);
    },
  );

  test('an unclear answer is tried three times, then refused', () async {
    for (final fail in [
      () => sessionStatus = 400,
      () => sessionStatus = 404,
      () => putStatus = 400,
      () => putStatus = 404,
      () => finalizeStatus = 400,
      // The upload session ran out.
      () => finalizeStatus = 404,
    ]) {
      final id = await add(receipt: await photo());
      fail();
      for (var i = 0; i < 2; i++) {
        await flush();
        expect((await entry(id)).receiptState, ReceiptState.pending);
        expect((await entry(id)).receiptError, isNull);
        expect(await column(id, 'attempts'), 0);
      }
      await flush();
      expect((await entry(id)).status, CashEntryStatus.synced);
      expect((await entry(id)).receiptState, ReceiptState.refused);
      expect(
        (await entry(id)).receiptError,
        'لم يقبل الخادم الصورة. أعد المحاولة أو اختر صورة أخرى.',
      );

      // Asked again, it has all its tries again.
      await repository.retryReceipt(_user, id);
      await flush();
      await flush();
      expect((await entry(id)).receiptState, ReceiptState.pending);
      sessionStatus = finalizeStatus = 201;
      putStatus = 200;
      await flush();
      expect((await entry(id)).receiptState, ReceiptState.uploaded);
      expect(await column(id, 'receipt_attempts'), 0);
    }
  });

  test('the tries of a photo outlive a read, a restart and a correction, and '
      'end with it', () async {
    final id = await add(receipt: await photo());
    sessionStatus = 400;
    await flush();
    await pull();
    expect(await column(id, 'receipt_attempts'), 1);
    await store.lockAccount();
    await store.bindAccount(_user);
    expect(await column(id, 'receipt_attempts'), 1);

    // The correction keeps the photo: it goes on where it was.
    final kept = await amend(id);
    await flush();
    expect((await entry(kept)).receiptState, ReceiptState.pending);
    expect(await column(kept, 'receipt_attempts'), 2);
    await pull();
    expect(await column(kept, 'receipt_attempts'), 2);

    // Another photo starts over.
    final other = await amend(
      kept,
      receipt: ReceiptChange.replace,
      path: await photo(),
    );
    await flush();
    expect(await column(other, 'receipt_attempts'), 1);
    await repository.dropReceipt(_user, other);
    await flush();
    await attach(other);
    expect(await column(other, 'receipt_attempts'), 0);
  });

  test('a lost connection or session uses up no try', () async {
    final id = await add(receipt: await photo());
    sessionStatus = 400;
    await flush();
    for (final fail in [
      () => sessionStatus = 401,
      () => sessionStatus = 500,
      () => sessionStatus = 429,
      () => putStatus = 401,
      () => putStatus = 503,
      () => onPut = () async => throw const SocketException('cut off'),
      () => offline = true,
      // The server cannot say what it has.
      () {
        sessionStatus = 400;
        onLookup = () async => throw const SocketException('cut off');
      },
    ]) {
      sessionStatus = 201;
      putStatus = 200;
      fail();
      for (var i = 0; i < 3; i++) {
        await flush();
      }
      expect((await entry(id)).receiptState, ReceiptState.pending);
      expect(await column(id, 'receipt_attempts'), 1);
    }
  });

  test('a photo linked before an unclear answer is uploaded', () async {
    final id = await add(receipt: await photo());
    linkAnyway = true;
    finalizeStatus = 400;
    await flush();
    expect((await entry(id)).receiptState, ReceiptState.uploaded);
    expect(await column(id, 'receipt_attempts'), 0);
    expect(uploads(), 1);
  });

  test('a photo with unclear answers holds back nothing', () async {
    final first = await add(receipt: await photo());
    await Future<void>.delayed(const Duration(milliseconds: 2));
    final second = await add(receipt: await photo());
    onPut = () async => putStatus = uploading == 'srv-$first' ? 400 : 200;
    await flush();
    expect((await entry(first)).receiptState, ReceiptState.pending);
    expect((await entry(second)).status, CashEntryStatus.synced);
    expect((await entry(second)).receiptState, ReceiptState.uploaded);
  });

  test(
    'dropping a refused receipt tells the server not to expect one',
    () async {
      final path = await photo();
      final id = await add(receipt: path);
      sessionStatus = 402;
      await flush();
      expect(server[id]!['has_receipt'], isTrue);
      await repository.dropReceipt(_user, id);
      expect(exists(path), isFalse);
      expect((await entry(id)).receiptState, ReceiptState.none);
      expect((await entry(id)).receiptPath, isNull);
      expect(await repository.unsentCount(_user), 1);

      offline = true;
      await flush();
      expect(await column(id, 'receipt_clear_pending'), 1);
      offline = false;
      await flush();
      await flush();
      expect(count('clear_store_cash_receipt'), 1);
      expect(server[id]!['has_receipt'], isFalse);
      expect((await entry(id)).hasReceipt, isFalse);
      expect(await repository.unsentCount(_user), 0);
    },
  );

  test('the server refusing to forget a receipt ends the wait', () async {
    final (id, _) = await waitingPhoto();
    await repository.dropReceipt(_user, id);
    refusal = ('42501', 'Not authorized');
    await flush();
    expect(await repository.unsentCount(_user), 0);
  });

  test(
    'a receipt whose file is gone is refused, and the entry stays',
    () async {
      final path = await photo();
      final id = await add(receipt: path);
      File(path).deleteSync();
      await flush();
      final sent = await entry(id);
      expect(sent.status, CashEntryStatus.synced);
      expect(sent.receiptState, ReceiptState.refused);
      expect(
        sent.receiptError,
        'لم تعد الصورة موجودة على هذا الجهاز. اختر صورة أخرى.',
      );
    },
  );

  test(
    'a photo that arrived although the answer was lost is not refused',
    () async {
      final id = await add(receipt: await photo());
      loseFinalize = true;
      await flush();
      expect((await entry(id)).receiptState, ReceiptState.pending);
      loseFinalize = false;
      await flush();
      expect((await entry(id)).receiptState, ReceiptState.uploaded);
      expect((await entry(id)).receiptFileId, 'file-srv-$id.jpg');
      expect(uploads(), 1);

      // Learned from a read instead.
      final second = await add(receipt: await photo());
      loseFinalize = true;
      await flush();
      await pull();
      // Not known to be this photo until the next run compares them.
      expect((await entry(second)).receiptState, ReceiptState.pending);
      final path = (await entry(second)).receiptPath;
      loseFinalize = false;
      await flush();
      expect(uploads(), 2);
      expect((await entry(second)).receiptState, ReceiptState.uploaded);
      expect((await entry(second)).receiptPath, path);
      expect(await repository.unsentCount(_user), 0);
    },
  );

  test(
    'an answer read before the upload does not take the photo back',
    () async {
      final id = await add(receipt: await photo());
      sessionStatus = 500;
      await flush();
      final before = {...server[id]!};
      sessionStatus = 201;
      await flush();
      server[id] = before;
      await pull();
      expect((await entry(id)).receiptFileId, 'file-srv-$id.jpg');
      expect((await entry(id)).hasReceipt, isTrue);
    },
  );

  test('an older answer keeps a photo added later marked as there', () async {
    final id = await add();
    await flush();
    final before = {...server[id]!};
    await attach(id);
    await flush();
    server[id] = before;
    await pull();
    expect((await entry(id)).receiptFileId, 'file-srv-$id.jpg');
    expect((await entry(id)).hasReceipt, isTrue);
  });

  test('a photo that keeps failing does not hold back the others', () async {
    final first = await add(receipt: await photo());
    await Future<void>.delayed(const Duration(milliseconds: 2));
    final second = await add(receipt: await photo());
    // The storage answers badly for the first one, every time.
    onPut = () async => putStatus = uploading == 'srv-$first' ? 503 : 200;
    await flush();
    expect((await entry(first)).receiptState, ReceiptState.pending);
    expect((await entry(second)).receiptState, ReceiptState.uploaded);

    // One that runs out of time ends the run, and goes last in the next.
    final third = await add(receipt: await photo());
    onPut = () async {
      putStatus = 200;
      if (uploading == 'srv-$first') throw TimeoutException('slow');
    };
    await flush();
    expect((await entry(third)).receiptState, ReceiptState.pending);
    await flush();
    expect((await entry(first)).receiptState, ReceiptState.pending);
    expect((await entry(third)).receiptState, ReceiptState.uploaded);
  });

  test(
    'a cancellation that meets a correction made elsewhere keeps the photo',
    () async {
      final (id, _) = await waitingPhoto();
      correct(id, 'theirs', 'keep');
      await repository.cancel(_user, id, 'خطأ');
      // Another entry is accepted before the read.
      await add();
      await flush();
      await add();
      await flush();
      await pull();
      await flush();
      expect(server['theirs']!['receipt_file_id'], isNotNull);
      expect(await repository.unsentCount(_user), 0);
    },
  );

  test('a new photo after a drop and a refusal is uploaded', () async {
    final id = await add(receipt: await photo());
    await setRow(id, {'dispatched': 1});
    await repository.dropReceipt(_user, id);
    refusal = ('55000', 'Accounting period is closed');
    await flush();
    refusal = null;
    await amend(id, receipt: ReceiptChange.replace, path: await photo());
    await flush();
    expect(server[id]!['receipt_file_id'], isNotNull);
    expect(calls, isNot(contains('clear_store_cash_receipt')));
  });

  test('a server without receipts keeps the photo waiting', () async {
    final (id, _) = await waitingPhoto();
    oldServer = true;
    sessionStatus = 422;
    await flush();
    expect((await entry(id)).receiptState, ReceiptState.pending);
  });

  test('a correction with a new photo uploads it to the replacement', () async {
    final first = await photo();
    final id = await add(receipt: first);
    await flush();
    calls.clear();
    final second = await photo();
    final newId = await amend(id, receipt: ReceiptChange.replace, path: second);
    await flush();
    expect(calls.first, 'amend_store_cash_entry');
    expect(uploads(), 1);
    expect(server[newId]!['receipt_file_id'], 'file-srv-$newId.jpg');
    expect((await entry(newId)).receiptPath, second);
    expect((await entry(newId)).receiptState, ReceiptState.uploaded);
    // The original keeps the photo it had.
    expect((await entry(id)).receiptFileId, 'file-srv-$id.jpg');
    expect(exists(first), isTrue);
  });

  test('a correction that keeps the photo uploads nothing', () async {
    final id = await add(receipt: await photo());
    await flush();
    calls.clear();
    final newId = await amend(id);
    await flush();
    expect(calls, ['amend_store_cash_entry']);
    expect((await entry(newId)).receiptFileId, 'file-srv-$id.jpg');
    expect((await entry(newId)).receiptState, ReceiptState.uploaded);
  });

  test(
    'a waiting photo kept by a correction goes to the replacement',
    () async {
      final (id, path) = await waitingPhoto();
      final newId = await amend(id);
      expect(await repository.unsentCount(_user), 2);
      await flush();
      expect(uploads(), 1);
      expect(server[id]!['receipt_file_id'], isNull);
      expect(server[newId]!['receipt_file_id'], isNotNull);
      expect((await entry(newId)).receiptPath, path);
      expect(exists(path), isTrue);
      expect((await entry(id)).receiptPath, isNull);
      expect(await repository.unsentCount(_user), 0);
    },
  );

  test(
    'a new photo or none in a correction drops the one that waits',
    () async {
      for (final receipt in [ReceiptChange.replace, ReceiptChange.none]) {
        final (id, path) = await waitingPhoto();
        final newId = await amend(
          id,
          receipt: receipt,
          path: receipt == ReceiptChange.none ? null : await photo(),
        );
        // Kept until the server agrees: the original may come back.
        expect(exists(path), isTrue);
        await flush();
        expect(exists(path), isFalse);
        expect((await entry(id)).receiptState, ReceiptState.none);
        expect(uploads(), receipt == ReceiptChange.none ? 0 : 1);
        expect(
          (await entry(newId)).receiptState,
          receipt == ReceiptChange.none
              ? ReceiptState.none
              : ReceiptState.uploaded,
        );
        expect(await repository.unsentCount(_user), 0);
      }
    },
  );

  test('a refused correction leaves the photo to the original', () async {
    final (id, path) = await waitingPhoto();
    final newId = await amend(id);
    refusal = ('55000', 'Accounting period is closed');
    await flush();
    expect((await entry(newId)).status, CashEntryStatus.refused);
    expect((await entry(id)).receiptState, ReceiptState.uploaded);
    expect(server[id]!['receipt_file_id'], isNotNull);
    // Both rows show the same file.
    expect(await repository.remove(_user, newId), isTrue);
    expect(exists(path), isTrue);
  });

  test(
    'a photo that arrived with the original is not uploaded again',
    () async {
      final (id, path) = await waitingPhoto();
      final newId = await amend(id);
      // It was delivered after the correction was written.
      server[id]!['receipt_file_id'] = 'file-late';
      files['file-late'] = File(path).readAsBytesSync();
      loseAmend = true;
      await flush();
      await pull();
      await flush();
      final replacement = await entry(newId);
      expect(replacement.status, CashEntryStatus.synced);
      expect(replacement.receiptFileId, 'file-late');
      expect(replacement.receiptState, ReceiptState.uploaded);
      expect((await entry(id)).receiptState, ReceiptState.uploaded);
      await flush();
      expect(uploads(), 0);
      expect(await repository.unsentCount(_user), 0);
    },
  );

  test(
    'a photo added to the original after the correction moves to it',
    () async {
      final id = await add();
      await flush();
      final newId = await amend(id);
      final path = await photo();
      await setRow(id, {
        'has_receipt': 1,
        'receipt_path': path,
        'receipt_state': 'pending',
      });
      loseAmend = true;
      await flush();
      await pull();
      expect((await entry(newId)).receiptPath, path);
      expect((await entry(newId)).receiptState, ReceiptState.pending);
      expect((await entry(id)).receiptState, ReceiptState.none);
      await flush();
      expect(server[newId]!['receipt_file_id'], isNotNull);
      expect(exists(path), isTrue);
    },
  );

  test("a cashier's photo survives a correction made elsewhere", () async {
    // One the server expects, and one added later that it never heard of.
    final (expected, _) = await waitingPhoto();
    final added = await add();
    offline = true;
    await flush();
    offline = false;
    sessionStatus = 500;
    await flush();
    await attach(added);
    correct(expected, 'theirs-1', 'keep');
    correct(added, 'theirs-2', 'keep');
    sessionStatus = 201;
    // Refused for the cancelled originals, so it waits for the read.
    await flush();
    expect((await entry(expected)).receiptState, ReceiptState.pending);
    expect((await entry(added)).receiptState, ReceiptState.pending);
    await repository.pull(_user, _biz, 'cashier');
    await flush();
    for (final id in ['theirs-1', 'theirs-2']) {
      expect(server[id]!['receipt_file_id'], 'file-srv-$id.jpg');
      expect((await entry(id)).receiptState, ReceiptState.uploaded);
      expect(exists((await entry(id)).receiptPath!), isTrue);
    }
    expect(await repository.unsentCount(_user), 0);
  });

  test('a waiting photo follows two corrections in a row', () async {
    final (id, path) = await waitingPhoto();
    correct(id, 'one', 'keep');
    correct('one', 'two', 'keep');
    await pull();
    expect((await entry('two')).receiptPath, path);
    expect((await entry('one')).receiptPath, isNull);
    await flush();
    expect(server['two']!['receipt_file_id'], isNotNull);
    expect(uploads(), 1);
    expect(await repository.unsentCount(_user), 0);
  });

  test('a correction elsewhere that leaves the photo out drops it', () async {
    final (id, path) = await waitingPhoto();
    correct(id, 'theirs', 'none');
    await pull();
    expect((await entry('theirs')).hasReceipt, isFalse);
    expect((await entry('theirs')).receiptState, ReceiptState.none);
    expect((await entry(id)).receiptState, ReceiptState.none);
    expect(exists(path), isFalse);
    await flush();
    expect(uploads(), 0);
  });

  test('a receipt given up is given up on the replacement too', () async {
    final (id, _) = await waitingPhoto();
    await repository.dropReceipt(_user, id);
    correct(id, 'theirs', 'keep');
    await flush();
    await pull();
    await flush();
    expect(server['theirs']!['has_receipt'], isFalse);
    expect((await entry('theirs')).hasReceipt, isFalse);
    expect(await repository.unsentCount(_user), 0);
  });

  test('a cancelled entry waits for no photo', () async {
    final (here, path) = await waitingPhoto();
    await repository.cancel(_user, here, 'خطأ');
    final (elsewhere, _) = await waitingPhoto();
    server[elsewhere]!['voided_at'] = tick();
    await flush();
    await pull();
    for (final id in [here, elsewhere]) {
      expect((await entry(id)).voided, isTrue);
      expect((await entry(id)).receiptState, ReceiptState.none);
    }
    expect(uploads(), 0);
    expect(exists(path), isTrue, reason: 'it can still be seen here');
    expect(await repository.unsentCount(_user), 0);
  });

  test('a photo dropped while the entry is on its way is cleared', () async {
    final id = await add(receipt: await photo());
    await setRow(id, {'dispatched': 1});
    server.clear();
    offline = true;
    await repository.dropReceipt(_user, id);
    expect(await column(id, 'receipt_clear_pending'), 1);
    offline = false;
    await flush();
    expect(calls, contains('clear_store_cash_receipt'));
    expect(server[id]!['has_receipt'], isFalse);
    expect(await repository.unsentCount(_user), 0);

    // One the server never heard of needs no call.
    final unsent = await add(receipt: await photo());
    await repository.dropReceipt(_user, unsent);
    calls.clear();
    await flush();
    expect(calls, ['record_store_cash_entry']);
  });

  test('a photo dropped while it is uploaded stays consistent', () async {
    final id = await add(receipt: await photo());
    onPut = () async {
      await repository.dropReceipt(_user, id);
      await expectLater(attach(id), notAllowed);
    };
    await flush();
    // The server has it by now, so that is what the entry shows.
    expect((await entry(id)).receiptFileId, 'file-srv-$id.jpg');
    expect((await entry(id)).receiptState, ReceiptState.uploaded);
    expect(await repository.unsentCount(_user), 0);

    // Refused instead: the refusal does not bring it back.
    final other = await add(receipt: await photo());
    putStatus = 413;
    onPut = () => repository.dropReceipt(_user, other);
    await flush();
    expect((await entry(other)).receiptState, ReceiptState.none);
    onPut = null;
    await flush();
    expect(server[other]!['has_receipt'], isFalse);
    expect(await repository.unsentCount(_user), 0);
  });

  test('a photo dropped from a waiting correction stays dropped', () async {
    final (id, path) = await waitingPhoto();
    final newId = await amend(id);
    await repository.dropReceipt(_user, newId);
    expect(exists(path), isTrue, reason: 'the original still has it');
    await flush();
    expect(server[newId]!['has_receipt'], isFalse);
    expect(uploads(), 0);
    expect(exists(path), isFalse);

    // And one added to a waiting correction is uploaded with it.
    final third = await amend(newId);
    await attach(third, role: 'owner');
    await flush();
    expect(server[third]!['receipt_file_id'], 'file-srv-$third.jpg');
    expect(await repository.unsentCount(_user), 0);
  });

  test('an unsent entry deletes the photo it no longer has', () async {
    final first = await photo();
    final second = await photo();
    final id = await add(receipt: first);
    await amend(id, receipt: ReceiptChange.replace, path: second);
    expect(exists(first), isFalse);
    expect(exists(second), isTrue);
    await amend(id);
    expect(exists(second), isTrue);
    expect(await repository.remove(_user, id), isTrue);
    expect(exists(second), isFalse);
  });

  test(
    'cleaning up attachments keeps a cash receipt that waits or is shown',
    () async {
      final uploaded = await photo();
      await add(receipt: uploaded);
      await flush();
      final waiting = await photo();
      await add(receipt: waiting);
      final orphan = await photo();
      await store.pruneOrphanAttachments();
      expect(exists(uploaded), isTrue);
      expect(exists(waiting), isTrue);
      expect(exists(orphan), isFalse);
    },
  );

  test('cleaning up works when the cash table does not exist yet', () async {
    final db = await store.database;
    await db.execute('DROP TABLE ${StoreCashRepository.table}');
    final orphan = await photo();
    await store.pruneOrphanAttachments();
    expect(exists(orphan), isFalse);
    // Or is still the one of the version before.
    await db.execute(
      'CREATE TABLE ${StoreCashRepository.table} (request_id TEXT PRIMARY KEY)',
    );
    final another = await photo();
    await store.pruneOrphanAttachments();
    expect(exists(another), isFalse);
    // Or has the photo's column, and not yet the one for the server's copy.
    await db.execute(
      'ALTER TABLE ${StoreCashRepository.table} ADD COLUMN receipt_path TEXT',
    );
    final shown = await photo();
    await db.insert(StoreCashRepository.table, {
      'request_id': 'shown',
      'receipt_path': shown,
    });
    final unused = await photo();
    await store.pruneOrphanAttachments();
    expect(exists(shown), isTrue);
    expect(exists(unused), isFalse);
  });

  test('a waiting receipt counts as unsent', () async {
    final (id, _) = await waitingPhoto();
    expect(await repository.unsentCount(_user), 1);
    await setRow(id, {'receipt_state': 'refused'});
    expect(await repository.unsentCount(_user), 1);
    await setRow(id, {'receipt_state': 'none'});
    expect(await repository.unsentCount(_user), 0);
    await setRow(id, {'receipt_clear_pending': 1});
    expect(await repository.unsentCount(_user), 1);
  });

  test('a photo can be added later to a sent entry without one', () async {
    final id = await add();
    await flush();
    await attach(id);
    final waiting = await entry(id);
    expect(waiting.receiptState, ReceiptState.pending);
    expect(waiting.hasReceipt, isTrue);
    expect(exists(waiting.receiptPath!), isTrue);
    // One at a time, and never over one the server has.
    await expectLater(attach(id), notAllowed);
    await flush();
    expect(server[id]!['receipt_file_id'], isNotNull);
    await expectLater(attach(id, role: 'owner'), notAllowed);

    final unsent = await add();
    await attach(unsent);
    expect((await entry(unsent)).receiptState, ReceiptState.pending);
  });

  test('only the recorder or a keeper adds a photo, to a live entry', () async {
    final id = await add();
    await flush();
    await setRow(id, {'created_by': _other});
    await expectLater(attach(id), notAllowed);
    final attachments = Directory(
      File(await photo()).parent.path,
    ).listSync().length;
    await expectLater(attach(id), notAllowed);
    expect(
      Directory(File(await photo()).parent.path).listSync().length,
      attachments + 1,
      reason: 'the copy of a refused photo is not kept',
    );
    await attach(id, role: 'accountant');
    await repository.dropReceipt(_user, id);
    for (final change in [
      'voided',
      'void_pending',
      'amended',
      'amend_pending',
    ]) {
      await setRow(id, {change: 1});
      await expectLater(attach(id, role: 'owner'), notAllowed);
      await setRow(id, {change: 0});
    }
    await expectLater(attach('missing', role: 'owner'), notAllowed);
    // Added again before the server was told to forget the first one.
    await attach(id, role: 'owner');
    await flush();
    expect(calls, isNot(contains('clear_store_cash_receipt')));
    expect(server[id]!['receipt_file_id'], isNotNull);
  });

  /// The entry has photo A, whose answer was lost, and photo B is attached
  /// here instead: refused, since the server holds A.
  Future<(String, String)> otherPhoto() async {
    final id = await add(receipt: await photo());
    loseFinalize = true;
    await flush();
    loseFinalize = false;
    await repository.dropReceipt(_user, id);
    await attach(id);
    final path = (await entry(id)).receiptPath!;
    await flush();
    return (id, path);
  }

  test('a photo is not taken for another one the server holds', () async {
    final (id, path) = await otherPhoto();
    for (var run = 0; run < 2; run++) {
      final shown = await entry(id);
      expect(shown.receiptState, ReceiptState.refused);
      expect(
        shown.receiptError,
        'لهذه العملية صورة مرفوعة من قبل، فلم تُرفع صورتك. '
        'لتبديلها يعدّل المسؤول العملية.',
      );
      expect(shown.receiptFileId, 'file-srv-$id.jpg');
      expect(shown.hasReceipt, isTrue);
      expect(uploads(), 1);
      // It stays so, whatever is asked for or read.
      await repository.retryReceipt(_user, id);
      await pull();
      await flush();
    }
    final file = await online(
      () async => CashReceiptRepository(client: client).load(await entry(id)),
    );
    expect(file!.readAsBytesSync(), files['file-srv-$id.jpg']);
    expect(file.path, isNot(path));
    expect((await entry(id)).receiptPath, path);
    await store.pruneOrphanAttachments();
    expect(exists(file.path), isTrue);
    expect(exists(path), isTrue);

    calls.clear();
    await repository.dropReceipt(_user, id);
    await flush();
    expect(calls, isEmpty, reason: 'the photo on the server stays');
    expect(exists(path), isFalse);
    expect((await entry(id)).receiptState, ReceiptState.uploaded);
    expect((await entry(id)).receiptPath, isNull);
    expect(await repository.unsentCount(_user), 0);
    final again = await CashReceiptRepository(
      client: client,
    ).load(await entry(id));
    expect(again!.path, file.path);
  });

  test(
    "someone else's photo read first refuses the one waiting here",
    () async {
      final waits = await waitingPhoto();
      final (refused, _) = await waitingPhoto();
      await setRow(refused, {'receipt_state': 'refused', 'receipt_error': 'x'});
      files['theirs.jpg'] = [9, 9];
      for (final id in [waits.$1, refused]) {
        server[id]!['receipt_file_id'] = 'theirs.jpg';
      }
      await pull();
      // The server cannot be asked whose it is: it is asked again later.
      filesStatus = 0;
      await flush();
      for (final id in [waits.$1, refused]) {
        expect((await entry(id)).receiptState, ReceiptState.pending);
        expect((await entry(id)).receiptFileId, 'theirs.jpg');
      }
      filesStatus = 200;
      await flush();
      for (final id in [waits.$1, refused]) {
        expect((await entry(id)).receiptState, ReceiptState.refused);
        expect((await entry(id)).receiptError, contains('صورة مرفوعة من قبل'));
      }
      expect(uploads(), 0);
    },
  );

  test('a photo that cannot be compared is refused', () async {
    final (id, _) = await waitingPhoto();
    server[id]!['receipt_file_id'] = 'theirs.jpg';
    filesStatus = 403;
    await flush();
    expect((await entry(id)).receiptState, ReceiptState.refused);
    expect((await entry(id)).receiptFileId, 'theirs.jpg');
  });

  test('a photo is not compared while the server is down', () async {
    final (id, _) = await waitingPhoto();
    server[id]!['receipt_file_id'] = 'theirs.jpg';
    files['theirs.jpg'] = [9, 9];
    filesStatus = 500;
    await flush();
    expect((await entry(id)).receiptState, ReceiptState.pending);
    expect((await entry(id)).receiptFileId, 'theirs.jpg');
    filesStatus = 200;
    await flush();
    expect((await entry(id)).receiptState, ReceiptState.refused);
  });

  test('a file read while an upload is refused is still compared', () async {
    final (id, path) = await waitingPhoto();
    // The read overtakes the lookup, which found nothing.
    files['same.jpg'] = File(path).readAsBytesSync();
    sessionStatus = 403;
    onLookup = () async {
      server[id]!['receipt_file_id'] = 'same.jpg';
      onLookup = null;
      await pull();
    };
    await flush();
    expect((await entry(id)).receiptState, ReceiptState.pending);
    expect((await entry(id)).receiptError, isNull);
    await flush();
    expect((await entry(id)).receiptState, ReceiptState.uploaded);
    expect(uploads(), 0);
  });

  test('a photo refused beside another one is not passed on', () async {
    for (final compared in [true, false]) {
      final (id, path) = await otherPhoto();
      if (!compared) {
        await setRow(id, {'receipt_state': 'pending', 'receipt_error': null});
      }
      calls.clear();
      // The corrector's own photo is still on its way.
      correct(id, 'theirs-$compared', 'replace');
      await pull();
      await flush();
      final replacement = await entry('theirs-$compared');
      expect(uploads(), 0);
      expect(server['theirs-$compared']!['receipt_file_id'], isNull);
      expect(replacement.receiptState, ReceiptState.none);
      expect(replacement.receiptPath, isNull);
      expect(replacement.hasReceipt, isTrue);
      expect((await entry(id)).receiptFileId, 'file-srv-$id.jpg');
      expect((await entry(id)).receiptPath, isNull);
      expect(exists(path), isFalse);
      expect(await repository.unsentCount(_user), 0);
    }
  });

  test('a refused photo stays beside the one a correction kept', () async {
    final (id, path) = await otherPhoto();
    correct(id, 'theirs', 'keep');
    await pull();
    expect((await entry('theirs')).receiptState, ReceiptState.refused);
    expect((await entry('theirs')).receiptPath, path);
    expect(exists(path), isTrue);
  });

  test('a waiting photo loses to the one of a correction elsewhere', () async {
    final (id, _) = await waitingPhoto();
    correct(id, 'theirs', 'replace');
    server['theirs']!['receipt_file_id'] = 'theirs.jpg';
    files['theirs.jpg'] = [9, 9];
    await pull();
    await flush();
    expect(uploads(), 0);
    expect((await entry('theirs')).receiptState, ReceiptState.refused);
    expect((await entry('theirs')).receiptFileId, 'theirs.jpg');
    expect((await entry(id)).unsent, isFalse);
  });

  test('a refused other photo is dropped with a waiting correction', () async {
    final (id, path) = await otherPhoto();
    offline = true;
    final newId = await amend(id);
    expect((await entry(newId)).receiptState, ReceiptState.refused);
    await repository.dropReceipt(_user, newId);
    offline = false;
    await flush();
    expect((await entry(newId)).receiptFileId, 'file-srv-$id.jpg');
    expect((await entry(newId)).receiptState, ReceiptState.uploaded);
    expect(exists(path), isFalse);
    expect(await repository.unsentCount(_user), 0);

    // A correction with a new photo is how it is replaced.
    final (other, old) = await otherPhoto();
    final replaced = await amend(
      other,
      receipt: ReceiptChange.replace,
      path: await photo(),
    );
    await flush();
    expect(server[replaced]!['receipt_file_id'], 'file-srv-$replaced.jpg');
    expect(exists(old), isFalse);
    expect(await repository.unsentCount(_user), 0);
  });

  test(
    'an account switched while a read is stored keeps its bookmarks',
    () async {
      const key = 'store_cash_cursor:owner:$_biz';
      addTearDown(() => store.bindAccount(_user));
      await store.bindAccount(_other);
      await (await store.database).delete(
        'local_sync_state',
        where: 'key=?',
        whereArgs: [key],
      );
      await store.bindAccount(_user);
      final (id, path) = await waitingPhoto();
      correct(id, 'theirs', 'none');
      // The photo the read drops is deleted once the read is stored.
      var switched = false;
      await IOOverrides.runWithIOOverrides(
        () => expectLater(pull(), throwsA(isA<SyncAccountChanged>())),
        _OnFile(path, () async {
          await store.bindAccount(_other);
          switched = true;
        }),
      );
      expect(switched, isTrue);
      expect(await store.getSyncStateValue(key), isNull);
    },
  );

  test('photos hold back neither entries nor reads', () async {
    final first = await add(receipt: await photo());
    final started = Completer<void>();
    final gate = Completer<void>();
    onPut = () {
      if (!started.isCompleted) started.complete();
      return gate.future;
    };
    final flushing = online(() => repository.flush(_user));
    await started.future;
    await flushing;
    // Saved and sent, and everything read, while the photo is on its way.
    final second = await add();
    await online(() => repository.syncQuietly(_user, _biz, 'owner'));
    expect((await entry(second)).status, CashEntryStatus.synced);
    expect(calls.last, 'store_cash_entries');
    expect(uploads(), 0);
    expect((await entry(first)).receiptState, ReceiptState.pending);

    gate.complete();
    await repository.photosDone();
    expect((await entry(first)).receiptState, ReceiptState.uploaded);
    expect(uploads(), 1);
  });

  test('two overlapping runs upload a photo once', () async {
    final id = await add(receipt: await photo());
    await Future.wait([flush(), flush()]);
    expect(count('signed-document-upload'), 1);
    expect(uploads(), 1);
    expect((await entry(id)).receiptState, ReceiptState.uploaded);
  });

  test('a correction sent during the upload leaves one photo', () async {
    final id = await add(receipt: await photo());
    late String newId;
    onPut = () async {
      onPut = null;
      newId = await amend(id);
      await repository.flush(_user);
    };
    await flush();
    expect((await entry(newId)).receiptState, ReceiptState.uploaded);
    expect(server[newId]!['receipt_file_id'], 'file-srv-$newId.jpg');
    expect(server[id]!['receipt_file_id'], isNull);
    expect(await repository.unsentCount(_user), 0);
  });

  test(
    'a photo dropped before a refused correction is retried is cleared',
    () async {
      final (id, path) = await waitingPhoto();
      final newId = await amend(id);
      refusal = ('55000', 'Accounting period is closed');
      sessionStatus = 500;
      await flush();
      await repository.dropReceipt(_user, id);
      expect((await entry(id)).unsent, isTrue);
      await repository.retry(_user, newId);
      refusal = null;
      sessionStatus = 201;
      calls.clear();
      await flush();
      expect(calls, contains('clear_store_cash_receipt'));
      expect(server[newId]!['has_receipt'], isFalse);
      expect((await entry(newId)).hasReceipt, isFalse);
      expect(uploads(), 0);
      expect(exists(path), isFalse);
      expect(await repository.unsentCount(_user), 0);
    },
  );

  test('the same when the retried correction is learned from a read', () async {
    final (id, path) = await waitingPhoto();
    final newId = await amend(id);
    refusal = ('55000', 'Accounting period is closed');
    sessionStatus = 500;
    await flush();
    await repository.dropReceipt(_user, id);
    await repository.retry(_user, newId);
    refusal = null;
    sessionStatus = 201;
    calls.clear();
    loseAmend = true;
    await flush();
    await pull();
    loseAmend = false;
    expect((await entry(newId)).status, CashEntryStatus.synced);
    expect((await entry(newId)).receiptState, ReceiptState.none);
    expect((await entry(newId)).receiptPath, isNull);
    expect((await entry(newId)).receiptClearPending, isTrue);
    expect(exists(path), isFalse);
    await flush();
    expect(count('clear_store_cash_receipt'), 1);
    expect(uploads(), 0);
    expect(server[newId]!['has_receipt'], isFalse);
    expect((await entry(newId)).hasReceipt, isFalse);
    expect(await repository.unsentCount(_user), 0);
  });

  test('the same for a photo added after the correction was refused', () async {
    final id = await add();
    await flush();
    final newId = await amend(id);
    refusal = ('55000', 'Accounting period is closed');
    await flush();
    // The server hears of the photo, but the file does not arrive.
    sessionStatus = 500;
    await attach(id);
    await flush();
    server[id]!['has_receipt'] = true;
    await repository.dropReceipt(_user, id);
    await repository.retry(_user, newId);
    expect(await column(newId, 'receipt_change'), 'keep');
    expect((await entry(newId)).receiptState, ReceiptState.none);
    refusal = null;
    sessionStatus = 201;
    calls.clear();
    loseAmend = true;
    await flush();
    await pull();
    loseAmend = false;
    expect((await entry(newId)).status, CashEntryStatus.synced);
    await flush();
    expect(uploads(), 0);
    expect(count('clear_store_cash_receipt'), 1);
    expect(server[newId]!['has_receipt'], isFalse);
    expect((await entry(newId)).hasReceipt, isFalse);
  });

  /// A refused correction that still holds its copy of a photo since given up
  /// on the original, which the server has been told.
  Future<(String, String, String)> staleCopy() async {
    final (id, path) = await waitingPhoto();
    final newId = await amend(id);
    refusal = ('55000', 'Accounting period is closed');
    sessionStatus = 500;
    await flush();
    await repository.dropReceipt(_user, id);
    refusal = null;
    await flush();
    expect(count('clear_store_cash_receipt'), 1);
    expect((await entry(id)).receiptClearPending, isFalse);
    expect((await entry(newId)).status, CashEntryStatus.refused);
    expect((await entry(newId)).receiptPath, path);
    return (id, newId, path);
  }

  /// Tries the correction again. Only the next read tells that it was taken.
  Future<void> retryUnanswered(String newId) async {
    await repository.retry(_user, newId);
    sessionStatus = 201;
    calls.clear();
    loseAmend = true;
    await flush();
    expect((await entry(newId)).status, CashEntryStatus.pending);
    await pull();
    loseAmend = false;
    expect((await entry(newId)).status, CashEntryStatus.synced);
  }

  test('a photo given up stays so after the server was told', () async {
    final (_, newId, path) = await staleCopy();
    await retryUnanswered(newId);
    expect((await entry(newId)).receiptState, ReceiptState.none);
    expect((await entry(newId)).receiptPath, isNull);
    await flush();
    expect(uploads(), 0);
    expect(server[newId]!['has_receipt'], isFalse);
    expect((await entry(newId)).hasReceipt, isFalse);
    expect(exists(path), isFalse);
    expect(await repository.unsentCount(_user), 0);
  });

  test('a photo added in its place is the one uploaded', () async {
    final (id, newId, path) = await staleCopy();
    await attach(id);
    final second = (await entry(id)).receiptPath!;
    expect(second, isNot(path));
    await retryUnanswered(newId);
    expect((await entry(newId)).receiptPath, second);
    expect((await entry(id)).receiptPath, isNull);
    expect(exists(second), isTrue);
    expect(exists(path), isFalse);
    final bytes = File(second).readAsBytesSync();
    await flush();
    expect(uploads(), 1);
    expect(uploading, 'srv-$newId');
    expect(files[server[newId]!['receipt_file_id']], bytes);
    expect((await entry(newId)).receiptState, ReceiptState.uploaded);
    expect((await entry(newId)).receiptPath, second);
    expect(exists(second), isTrue);
    expect(await repository.unsentCount(_user), 0);
  });

  test('a photo once too slow takes its turn again', () async {
    final slow = await add(receipt: await photo());
    onPut = () async => throw TimeoutException('slow');
    await flush();
    onPut = null;
    await flush();
    expect((await entry(slow)).receiptState, ReceiptState.uploaded);
    // Corrected later under a row of its own, or asked again: in order.
    await setRow(slow, {'receipt_state': 'pending', 'receipt_file_id': null});
    server[slow]!['receipt_file_id'] = null;
    await Future<void>.delayed(const Duration(milliseconds: 2));
    await add(receipt: await photo());
    final order = <String>[];
    onPut = () async => order.add(uploading);
    await flush();
    expect(order.first, 'srv-$slow');
  });

  group('showing the photo', () {
    late CashReceiptRepository receipts;
    setUp(() => receipts = CashReceiptRepository(client: client));
    Future<File?> load(String id) async {
      final shown = await entry(id);
      return online(() => receipts.load(shown));
    }

    test('the copy on this device is used', () async {
      final path = await photo();
      final id = await add(receipt: path);
      expect((await load(id))!.path, path);
      final plain = await add();
      expect(await load(plain), isNull);
      expect(calls, isEmpty);
    });

    test('one kept on the server is downloaded once and kept', () async {
      final id = await add();
      await flush();
      server[id]!
        ..['has_receipt'] = true
        ..['receipt_file_id'] = 'file-9.jpg';
      files['file-9.jpg'] = [1, 2, 3];
      correct(id, 'theirs', 'keep');
      await pull();
      calls.clear();
      offline = true;
      await expectLater(load(id), throwsA(anything));
      offline = false;
      final file = await load(id);
      expect(file!.readAsBytesSync(), [1, 2, 3]);
      expect(file.path, endsWith('.jpg'));
      await store.pruneOrphanAttachments();
      calls.clear();
      expect((await load(id))!.path, file.path);
      // The correction shows the same photo.
      expect((await load('theirs'))!.path, file.path);
      expect(calls, isEmpty);

      // Lost from the device: downloaded again.
      file.deleteSync();
      expect((await load(id))!.readAsBytesSync(), [1, 2, 3]);
    });
  });
}
