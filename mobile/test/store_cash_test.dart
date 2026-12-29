import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/finance/money.dart';
import 'package:muthbat/core/services/network_status.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_model.dart';
import 'package:muthbat/features/store_cash/data/store_cash_entry.dart';
import 'package:muthbat/features/store_cash/data/store_cash_repository.dart';
import 'package:muthbat/features/store_cash/data/store_profit.dart';
import 'package:muthbat/features/store_cash/presentation/store_cash_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/database_answer.dart';

const _user = 'c6700000-0000-0000-0000-000000000001';
const _biz = 'c6700000-0000-0000-0000-0000000000b1';

String _session(String user) {
  String enc(Object v) =>
      base64Url.encode(utf8.encode(jsonEncode(v))).replaceAll('=', '');
  final exp = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
  return jsonEncode({
    'access_token':
        '${enc({'alg': 'HS256', 'typ': 'JWT'})}.${enc({'sub': user, 'exp': exp})}.test',
    'refresh_token': 'test-refresh',
    'expires_in': 3600,
    'expires_at': exp,
    'token_type': 'bearer',
    'user': {
      'id': user,
      'aud': 'authenticated',
      'role': 'authenticated',
      'created_at': '2026-01-01T00:00:00Z',
      'app_metadata': <String, Object>{},
      'user_metadata': <String, Object>{},
    },
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SupabaseClient client;
  late StoreCashRepository repository;

  /// What the server holds, by request id, and the answers it refuses with.
  final server = <String, Map<String, dynamic>>{};
  final calls = <String>[];

  /// Runs while a write is on its way, before the server looks at it.
  Future<void> Function(String name)? onWrite;

  /// Runs once a correction is stored, before its answer is sent.
  Future<void> Function()? onAmended;

  /// Runs when a read asks for another page.
  Future<void> Function()? onNextPage;

  /// The server does what it is asked, and the answer never arrives.
  var cutOff = false;

  /// The migration's correction function is missing.
  var noAmendments = false;
  (String, String)? refusal;
  var offline = false;
  var clock = 0;

  /// The arguments of each call, and what each read asked for.
  final bodies = <Map<String, dynamic>>[];
  final reads = <Map<String, String>>[];

  /// Photos on this device.
  late String photoA, photoB;

  /// A server the migration has not reached: it knows neither the new
  /// arguments nor the new columns.
  var oldServer = false;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await initializeDateFormatting('ar');
    final font = FontLoader('Tajawal');
    for (final weight in ['Regular', 'Medium', 'Bold']) {
      final file = File('assets/fonts/Tajawal-$weight.ttf');
      font.addFont(file.readAsBytes().then(ByteData.sublistView));
    }
    await font.load();
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    final folder = await Directory.systemTemp.createTemp('store-cash-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
    photoA = (File('${folder.path}/a.jpg')..writeAsBytesSync([1])).path;
    photoB = (File('${folder.path}/b.jpg')..writeAsBytesSync([2])).path;
  });

  setUp(() async {
    server.clear();
    calls.clear();
    refusal = null;
    offline = false;
    bodies.clear();
    reads.clear();
    oldServer = false;
    onWrite = null;
    onAmended = null;
    onNextPage = null;
    cutOff = false;
    noAmendments = false;
    NetworkStatus.debugOnline = () async => !offline;
    client = SupabaseClient(
      'http://localhost:54321',
      'test-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        if (offline) throw const SocketException('offline');
        final name = request.url.pathSegments.last;
        calls.add(name);
        http.Response reply(Object? body, [int status = 200]) =>
            http.Response.bytes(
              utf8.encode(jsonEncode(body)),
              status,
              headers: {'content-type': 'application/json'},
              request: request,
            );
        // The tests of the photo itself are in store_cash_receipt_test.dart:
        // here it never gets through, and waits.
        if (name == 'signed-document-upload') return reply({}, 500);
        if (request.method == 'GET') {
          reads.add(request.url.queryParameters);
          if (oldServer &&
              request.url.queryParameters['select']!.contains('payee')) {
            return reply({
              'code': '42703',
              'message': 'column does not exist',
            }, 400);
          }
          final asked = request.url.queryParameters;
          final after = RegExp(
            r'updated_at\.eq\."([^"]+)",id\.gt\.([^)]+)\)',
          ).firstMatch(asked['or'] ?? '');
          if (after != null) await onNextPage?.call();
          int order(Map<String, dynamic> row, String at, String id) {
            final byTime = (row['updated_at'] as String).compareTo(at);
            return byTime != 0 ? byTime : (row['id'] as String).compareTo(id);
          }

          final rows = [
            for (final row in server.values)
              if (after == null || order(row, after[1]!, after[2]!) > 0) row,
          ]..sort((a, b) => order(a, b['updated_at'], b['id']));
          return reply(rows.take(int.parse(asked['limit']!)).toList());
        }
        await onWrite?.call(name);
        if (noAmendments && name == 'amend_store_cash_entry') {
          return reply({'code': 'PGRST202', 'message': 'no function'}, 404);
        }
        if (refusal case (final code, final message)) {
          return reply({'code': code, 'message': message}, 400);
        }
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        bodies.add(body);
        if (oldServer && body.containsKey('p_payee')) {
          return reply({'code': 'PGRST202', 'message': 'no function'}, 404);
        }
        final id = body['p_client_request_id'] as String;
        final at = DateTime.utc(2026, 1, 1, 0, 0, clock++).toIso8601String();
        if (name == 'amend_store_cash_entry') {
          final original = server[id]!;
          final newId = body['p_new_client_request_id'] as String;
          if (!server.containsKey(newId)) {
            if (original['voided_at'] != null) {
              return reply({
                'code': 'P0001',
                'message': 'Entry is already cancelled',
              }, 400);
            }
            original
              ..['voided_at'] = at
              ..['updated_at'] = at
              ..['void_reason'] = body['p_reason'];
            server[newId] = {
              ...original,
              'id': 'srv-$newId',
              'client_request_id': newId,
              'payee': body['p_payee'],
              'category': body['p_category'],
              'amount': num.parse(body['p_amount'].toString()),
              'currency_code': body['p_currency_code'],
              'payment_method': body['p_payment_method'],
              'note': body['p_note'],
              'entry_date': body['p_entry_date'],
              'has_receipt': switch (body['p_receipt']) {
                'keep' => original['has_receipt'],
                final choice => choice == 'replace',
              },
              'receipt_file_id': body['p_receipt'] == 'keep'
                  ? original['receipt_file_id']
                  : null,
              'replaces_entry_id': original['id'],
              'amend_reason': body['p_reason'],
              'created_at': at,
              'voided_at': null,
              'void_reason': null,
            };
          }
          await onAmended?.call();
          if (cutOff) throw const SocketException('cut off');
          return reply(server[newId]!['id']);
        }
        if (name == 'void_store_cash_entry') {
          server[id]!
            ..['voided_at'] = at
            ..['void_reason'] = body['p_reason'];
        } else {
          server.putIfAbsent(
            id,
            () => {
              'id': 'srv-$id',
              'client_request_id': id,
              'payee': body['p_payee'],
              'has_receipt': body['p_has_receipt'],
              'created_by_name': 'سالم',
              'replaces_entry_id': null,
              'receipt_file_id': null,
              'amend_reason': null,
              'kind': body['p_kind'],
              'category': body['p_category'],
              'amount': num.parse(body['p_amount'].toString()),
              'currency_code': body['p_currency_code'],
              'payment_method': body['p_payment_method'],
              'note': body['p_note'],
              'entry_date': body['p_entry_date'],
              'created_by_user_id': _user,
              'created_at': at,
              'updated_at': at,
              'voided_at': null,
              'void_reason': null,
            },
          );
        }
        return reply(server[id]!['id']);
      }),
    );
    await client.auth.recoverSession(_session(_user));
    // Uploads go on by themselves after a test's last step.
    final photos = StoreCashRepository(client: client);
    addTearDown(photos.photosDone);
    await AppDatabase.instance.bindAccount(_user);
    final db = await AppDatabase.instance.database;
    await StoreCashRepository.createTable(db);
    await db.delete(StoreCashRepository.table);
    await db.delete(
      'local_sync_state',
      where: "key LIKE 'store_cash_cursor:%'",
    );
    repository = StoreCashRepository(client: client);
  });

  Future<String> spend(String amount, {String business = _biz}) =>
      repository.add(
        _user,
        businessId: business,
        kind: CashEntryKind.expense,
        category: 'rent',
        amount: Money.fromText(amount),
        currency: 'YER',
        paymentMethod: 'cash',
        date: DateUtils.dateOnly(DateTime.now()),
        note: 'إيجار',
      );

  Future<StoreCashEntry> entry(String id) async =>
      (await repository.find(_user, id))!;

  test('saved offline, counted as unsent, then sent once', () async {
    offline = true;
    final id = await spend('1500.5');
    await repository.flush(_user);
    expect((await entry(id)).status, CashEntryStatus.pending);
    expect((await entry(id)).counts, isTrue);
    expect(await repository.unsentCount(_user), 1);

    offline = false;
    await repository.flush(_user);
    await repository.flush(_user);
    expect(calls, ['record_store_cash_entry']);
    expect(server[id]!['amount'], 1500.5);
    expect((await entry(id)).status, CashEntryStatus.synced);
    expect(await repository.unsentCount(_user), 0);
  });

  test('a mistake made offline can be deleted', () async {
    offline = true;
    final id = await spend('10');
    final entry = await repository.sendNow(_user, id);
    expect(entry!.removable, isTrue);
    expect(await repository.remove(_user, id), isTrue);
  });

  test('someone made a cashier keeps only their own entries', () async {
    final mine = await spend('10');
    final other = await spend('20');
    await repository.flush(_user);
    server[other]!['created_by_user_id'] = _biz;
    await repository.pull(_user, _biz, 'accountant');
    Future<Set<String>> seen(String role) async => {
      for (final e in await repository.list(_user, _biz, role)) e.requestId,
    };
    expect(await seen('accountant'), {mine, other});
    // Hidden before the next read, and gone from the device after it.
    expect(await seen('cashier'), {mine});
    server.remove(other);
    await repository.pull(_user, _biz, 'cashier');
    expect(await seen('accountant'), {mine});
    final db = await AppDatabase.instance.database;
    expect(
      await db.query(
        'local_sync_state',
        where: "key LIKE 'store_cash_cursor:accountant:%'",
      ),
      isEmpty,
    );
  });

  test(
    'a refusal keeps the entry with its reason until sent or removed',
    () async {
      refusal = ('22023', 'Accounting period is closed');
      final id = await spend('10');
      final sent = await repository.sendNow(_user, id);
      expect(sent!.status, CashEntryStatus.refused);
      expect(sent.error, contains('أُقفلت الفترة'));
      expect(sent.counts, isFalse);
      expect(await repository.unsentCount(_user), 1);

      refusal = null;
      await repository.retry(_user, id);
      expect((await repository.sendNow(_user, id))!.error, isNull);

      refusal = ('22023', 'Accounting period is closed');
      final second = await spend('11');
      await repository.sendNow(_user, second);
      expect(await repository.remove(_user, second), isTrue);
      expect(await repository.find(_user, second), isNull);
      expect(await repository.remove(_user, id), isFalse);
    },
  );

  test('a server without the feature loses nothing', () async {
    refusal = ('PGRST202', 'Could not find the function');
    final id = await spend('10');
    await repository.syncQuietly(_user, _biz, 'owner');
    expect((await entry(id)).status, CashEntryStatus.pending);
  });

  test('cancelling waits for internet and leaves the totals at once', () async {
    final id = await spend('10');
    await repository.flush(_user);
    offline = true;
    await repository.cancel(_user, id, 'خطأ');
    await repository.flush(_user);
    expect((await entry(id)).voidPending, isTrue);
    expect((await entry(id)).counts, isFalse);
    offline = false;
    await repository.flush(_user);
    expect(server[id]!['void_reason'], 'خطأ');
    expect((await entry(id)).voided, isTrue);
  });

  test('entries made elsewhere are read, and a waiting one is kept', () async {
    final other = await spend('10');
    await repository.flush(_user);
    final db = await AppDatabase.instance.database;
    await db.delete(StoreCashRepository.table);
    offline = true;
    final mine = await spend('20');
    offline = false;
    await repository.pull(_user, _biz, 'owner');
    expect(
      {
        for (final e in await repository.list(_user, _biz, 'owner'))
          e.requestId,
      },
      {other, mine},
    );
    expect((await entry(mine)).status, CashEntryStatus.pending);
  });

  test('a store made offline sends its entries under its server id', () async {
    const local = 'biz-offline-1';
    final id = await spend('10', business: local);
    await repository.flush(_user);
    expect(calls, isEmpty);
    final db = await AppDatabase.instance.database;
    await db.insert('local_id_map', {
      'local_id': local,
      'server_id': _biz,
      'entity_type': 'business',
      'created_at': '2026-01-01',
    });
    addTearDown(() => db.delete('local_id_map'));
    await repository.flush(_user);
    expect((await entry(id)).businessId, _biz);
    expect((await entry(id)).status, CashEntryStatus.synced);
  });

  test('leaving a store removes its entries from the device', () async {
    await spend('10');
    await AppDatabase.instance.purgeRevokedBusiness(_biz);
    expect(await repository.list(_user, _biz, 'owner'), isEmpty);
  });

  test('profit follows what was sold, earned, discounted and spent', () {
    LedgerEntryModel row(
      String type,
      double amount, {
      String? category,
      String currency = 'YER',
      int day = 10,
      String status = 'synced',
    }) => LedgerEntryModel.fromMap({
      'id': '$type$amount$day$currency',
      'business_id': _biz,
      'business_customer_id': 'c1',
      'customer_name': 'سالم',
      'entry_type': type,
      'direction': type == 'debt' ? 'debit' : 'credit',
      'amount': amount,
      'currency_code': currency,
      'description': 'قيد',
      'category': category,
      'occurred_at': DateTime(2026, 12, day, 12).toUtc().toIso8601String(),
      'sync_status': status,
    });
    StoreCashEntry cash(
      CashEntryKind kind,
      String amount, {
      bool voided = false,
    }) => StoreCashEntry(
      requestId: '$kind$amount',
      businessId: _biz,
      kind: kind,
      category: kind == CashEntryKind.expense ? 'rent' : 'sales',
      amountMinor: Money.fromText(amount).minorUnits,
      currency: 'YER',
      paymentMethod: 'cash',
      date: DateTime(2026, 12, 24),
      voided: voided,
    );
    final result = StoreProfit.calculate(
      ledger: [
        row('debt', 1000),
        row('debt', 300, category: 'cash'),
        row('debt', 999, currency: 'USD'),
        row('debt', 888, day: 1),
        row('discount', 50),
        row('payment', 400),
      ],
      cash: [
        cash(CashEntryKind.expense, '200'),
        cash(CashEntryKind.expense, '70', voided: true),
        cash(CashEntryKind.income, '500'),
      ],
      currency: 'YER',
      start: DateTime(2026, 12, 5),
      now: DateTime(2026, 12, 24, 9),
      periods: [
        (DateTime(2026, 12, 5), DateTime(2026, 12, 15)),
        (DateTime(2026, 12, 15), DateTime(2026, 12, 25)),
      ],
    );
    double value(int minor) => Money.fromMinorUnits(minor).toDouble();
    expect(value(result.profit), 1250); // 1000 + 500 − 50 − 200
    expect(value(result.netCash), 400); // 400 + 500 − 200 − 300
    expect(result.categoriesBySize.single.key, 'rent');
    expect(value(result.buckets.first.income), 950);
    expect(value(result.buckets.last.income), 500);
    expect(value(result.buckets.last.expenses), 200);
  });

  Future<String> pay(
    String payee, {
    CashEntryKind kind = CashEntryKind.expense,
    String? receiptPath,
    String business = _biz,
  }) => repository.add(
    _user,
    businessId: business,
    kind: kind,
    category: kind == CashEntryKind.expense ? 'rent' : 'sales',
    amount: Money.fromText('10'),
    currency: 'YER',
    paymentMethod: 'cash',
    date: DateUtils.dateOnly(DateTime.now()),
    payee: payee,
    receiptPath: receiptPath,
  );

  /// The table as the app before this one made it, holding one sent entry.
  Future<Database> oldTable() async {
    final db = await AppDatabase.instance.database;
    await db.execute('DROP TABLE ${StoreCashRepository.table}');
    await db.execute(
      'CREATE TABLE ${StoreCashRepository.table} (request_id TEXT PRIMARY KEY, '
      'business_id TEXT NOT NULL, kind TEXT NOT NULL, category TEXT NOT NULL, '
      'amount_minor INTEGER NOT NULL, currency_code TEXT NOT NULL, '
      'payment_method TEXT NOT NULL, note TEXT, entry_date TEXT NOT NULL, '
      'created_by TEXT, created_at TEXT NOT NULL, status TEXT NOT NULL, '
      'error TEXT, dispatched INTEGER NOT NULL DEFAULT 0, '
      'attempts INTEGER NOT NULL DEFAULT 0, voided INTEGER NOT NULL DEFAULT 0, '
      'void_reason TEXT, void_pending INTEGER NOT NULL DEFAULT 0, '
      'void_error TEXT)',
    );
    await db.insert(StoreCashRepository.table, {
      'request_id': 'old',
      'business_id': _biz,
      'kind': 'expense',
      'category': 'rent',
      'amount_minor': 1000,
      'currency_code': 'YER',
      'payment_method': 'cash',
      'note': 'قديمة',
      'entry_date': '2026-12-01',
      'created_by': _user,
      'created_at': '2026-12-01T00:00:00Z',
      'status': 'synced',
    });
    return db;
  }

  test(
    'a table from an older version gains the new columns and keeps its rows',
    () async {
      final db = await oldTable();
      // Opened from several places at once, and again inside a transaction.
      await Future.wait([
        StoreCashRepository.createTable(db),
        StoreCashRepository.createTable(db),
      ]);
      await db.transaction(StoreCashRepository.createTable);
      final old = await entry('old');
      expect(old.note, 'قديمة');
      expect(old.payee, '');
      expect(old.receiptState, ReceiptState.none);
      expect(old.amended, isFalse);
      expect(old.counts, isTrue);
      final columns = {
        for (final c in await db.rawQuery(
          'PRAGMA table_info(${StoreCashRepository.table})',
        ))
          c['name'],
      };
      expect(
        columns,
        containsAll([
          'payee',
          'created_by_name',
          'server_id',
          'replaces_request_id',
          'amend_reason',
          'amended',
          'amend_pending',
          'has_receipt',
          'receipt_file_id',
          'receipt_path',
          'receipt_state',
          'receipt_error',
          'receipt_clear_pending',
        ]),
      );
    },
  );

  test('a table is also upgraded from inside a transaction', () async {
    final db = await oldTable();
    await db.transaction(StoreCashRepository.createTable);
    expect((await entry('old')).note, 'قديمة');
    final columns = await db.rawQuery(
      'PRAGMA table_info(${StoreCashRepository.table})',
    );
    expect(columns.map((c) => c['name']), contains('receipt_clear_pending'));
  });

  test('an upgraded table reads everything again', () async {
    const key = 'store_cash_cursor:owner:$_biz';
    await oldTable();
    await AppDatabase.instance.setSyncStateValue(key, '2026-12-01T00:00:00Z');
    await repository.pull(_user, _biz, 'owner');
    expect(reads.single['updated_at'], startsWith('gte.1999-12-31'));

    // Once only: a later opening leaves the bookmarks alone.
    await AppDatabase.instance.setSyncStateValue(key, '2026-12-02T00:00:00Z');
    final db = await AppDatabase.instance.database;
    await StoreCashRepository.createTable(db);
    expect(await AppDatabase.instance.getSyncStateValue(key), isNotNull);
  });

  test(
    'payee and receipt flag are sent with the entry, and the server id is kept',
    () async {
      final id = await pay('  مؤسسة الكهرباء ', receiptPath: photoA);
      final saved = await entry(id);
      expect(saved.payee, 'مؤسسة الكهرباء');
      expect(saved.hasReceipt, isTrue);
      expect(saved.receiptPath, photoA);
      expect(saved.receiptState, ReceiptState.pending);
      expect(saved.serverId, isNull);

      await repository.flush(_user);
      expect(bodies.single['p_payee'], 'مؤسسة الكهرباء');
      expect(bodies.single['p_has_receipt'], isTrue);
      final sent = await entry(id);
      expect(sent.serverId, 'srv-$id');
      // The upload failed, so it still waits.
      expect(sent.receiptState, ReceiptState.pending);
      expect(sent.unsent, isTrue);
      expect(sent.counts, isTrue);

      final plain = await pay('');
      await repository.flush(_user);
      expect(bodies.last['p_has_receipt'], isFalse);
      expect((await entry(plain)).unsent, isFalse);
    },
  );

  test(
    'reading from the server keeps a waiting receipt path and its state',
    () async {
      final id = await pay('سالم', receiptPath: photoA);
      final later = await pay('علي');
      await repository.flush(_user);
      final db = await AppDatabase.instance.database;
      // A photo added after sending, one the server refused, and a correction
      // still to be sent.
      await db.update(
        StoreCashRepository.table,
        {
          'has_receipt': 1,
          'receipt_path': photoB,
          'receipt_state': 'refused',
          'receipt_error': 'كبيرة',
          'receipt_clear_pending': 1,
          'amend_pending': 1,
        },
        where: 'request_id=?',
        whereArgs: [later],
      );
      await repository.pull(_user, _biz, 'owner');

      final first = await entry(id);
      expect(first.receiptPath, photoA);
      expect(first.receiptState, ReceiptState.pending);
      expect(first.hasReceipt, isTrue);

      final second = await entry(later);
      expect(second.receiptPath, photoB);
      expect(second.receiptState, ReceiptState.refused);
      expect(second.receiptError, 'كبيرة');
      expect(second.hasReceipt, isTrue);
      expect(second.amendPending, isTrue);
      expect(second.counts, isFalse);
      expect(second.unsent, isTrue);
      expect(
        (await db.query(
          StoreCashRepository.table,
          where: 'request_id=?',
          whereArgs: [later],
        )).single['receipt_clear_pending'],
        1,
      );
    },
  );

  test("the recorder's name and the payee are read from the server", () async {
    final id = await pay('');
    await repository.flush(_user);
    server[id]!
      ..['payee'] = 'المؤجر'
      ..['created_by_name'] = 'كريم'
      ..['has_receipt'] = true
      ..['receipt_file_id'] = 'file-1'
      ..['amend_reason'] = 'خطأ في المبلغ';
    await repository.pull(_user, _biz, 'owner');
    final read = await entry(id);
    expect(read.payee, 'المؤجر');
    expect(read.createdByName, 'كريم');
    expect(read.serverId, 'srv-$id');
    expect(read.hasReceipt, isTrue);
    expect(read.receiptFileId, 'file-1');
    expect(read.amendReason, 'خطأ في المبلغ');
    expect(read.receiptState, ReceiptState.none);
  });

  test('a correction made elsewhere links it to the original', () async {
    final original = await pay('');
    final replacement = await pay('');
    await repository.flush(_user);
    server[original]!['voided_at'] = '2026-01-02T00:00:00Z';
    server[replacement]!['replaces_entry_id'] = 'srv-$original';
    // The replacement comes first, on a device that has neither yet.
    server[original]!['updated_at'] = '2026-01-02T00:00:00.000Z';
    final db = await AppDatabase.instance.database;
    await db.delete(StoreCashRepository.table);
    for (var read = 0; read < 2; read++) {
      await repository.pull(_user, _biz, 'owner');
      expect((await entry(replacement)).replacesRequestId, original);
      expect((await entry(replacement)).counts, isTrue);
      expect((await entry(original)).amended, isTrue);
      expect((await entry(original)).voided, isTrue);
      expect((await entry(original)).counts, isFalse);
    }
  });

  test('a server before the migration loses nothing', () async {
    final sent = await pay('المؤجر');
    await repository.flush(_user);
    oldServer = true;
    final waiting = await pay('سالم', receiptPath: photoA);
    server[sent]!['note'] = 'من الخادم';
    for (final key in const [
      'payee',
      'created_by_name',
      'has_receipt',
      'replaces_entry_id',
      'receipt_file_id',
      'amend_reason',
    ]) {
      server[sent]!.remove(key);
    }
    await repository.syncQuietly(_user, _biz, 'owner');
    expect((await entry(waiting)).status, CashEntryStatus.pending);
    expect((await entry(waiting)).payee, 'سالم');
    expect((await entry(waiting)).receiptState, ReceiptState.pending);
    expect((await entry(sent)).note, 'من الخادم');
    expect((await entry(sent)).payee, 'المؤجر');
    expect(reads.last['select'], isNot(contains('payee')));

    oldServer = false;
    await repository.flush(_user);
    expect((await entry(waiting)).status, CashEntryStatus.synced);
  });

  test(
    'payees are suggested newest first, without repeats, for the same kind',
    () async {
      offline = true;
      for (final name in ['سالم', 'سعيد', '', 'علي', 'سالم']) {
        await pay(name);
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await pay('زبون', kind: CashEntryKind.income);
      await pay('جار', business: 'biz-other');
      Future<List<String>> suggested([String prefix = '']) =>
          repository.payees(_user, _biz, CashEntryKind.expense, prefix: prefix);
      expect(await suggested(), ['سالم', 'علي', 'سعيد']);
      expect(await suggested(' س'), ['سالم', 'سعيد']);
      expect(await suggested('%'), isEmpty);
      for (var i = 0; i < 9; i++) {
        await pay('مورد $i');
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      expect((await suggested()).length, 8);
      expect((await suggested()).first, 'مورد 8');
    },
  );

  Future<String> amend(
    String id,
    String amount, {
    String role = 'owner',
    String payee = '',
    String reason = '',
    ReceiptChange receipt = ReceiptChange.keep,
    String? receiptPath,
  }) => repository.amend(
    _user,
    id,
    role: role,
    category: 'goods',
    amount: Money.fromText(amount),
    currency: 'YER',
    paymentMethod: 'bank_transfer',
    date: DateTime(2026, 12, 20),
    note: 'مصحّحة',
    payee: payee,
    receipt: receipt,
    receiptPath: receiptPath,
    reason: reason,
  );

  Matcher refusedAs(String message) =>
      throwsA(isA<StateError>().having((e) => e.message, 'message', message));

  /// The amounts in the totals, smallest first.
  Future<List<double>> counted() async => [
    for (final e in await repository.list(_user, _biz, 'owner'))
      if (e.counts) e.amount,
  ]..sort();

  Future<void> setRow(String id, Map<String, Object?> values) async =>
      (await AppDatabase.instance.database).update(
        StoreCashRepository.table,
        values,
        where: 'request_id=?',
        whereArgs: [id],
      );

  Future<String> sentEntry([String amount = '10']) async {
    final id = await spend(amount);
    await repository.flush(_user);
    calls.clear();
    bodies.clear();
    return id;
  }

  const closed = ('55000', 'Accounting period is closed for 2026-12-20');

  test('an unsent entry is corrected in place', () async {
    offline = true;
    final id = await spend('10');
    expect(await amend(id, '15', role: 'cashier', payee: ' سالم '), id);
    final all = await repository.list(_user, _biz, 'owner');
    expect(all.single.amount, 15);
    expect(all.single.category, 'goods');
    expect(all.single.payee, 'سالم');
    expect(all.single.note, 'مصحّحة');
    expect(all.single.paymentMethod, 'bank_transfer');
    expect(cashDate(all.single.date), '2026-12-20');
    expect(all.single.replacesRequestId, isNull);

    offline = false;
    await repository.flush(_user);
    expect(calls, ['record_store_cash_entry']);
    expect(server[id]!['amount'], 15);
  });

  test(
    'a refused entry is corrected in place and waits to be sent again',
    () async {
      refusal = closed;
      final id = await spend('10');
      await repository.flush(_user);
      expect((await entry(id)).status, CashEntryStatus.refused);
      expect(await counted(), isEmpty);

      expect(await amend(id, '15', role: 'cashier'), id);
      expect((await entry(id)).status, CashEntryStatus.pending);
      expect((await entry(id)).error, isNull);
      expect((await entry(id)).removable, isTrue);
      expect(await counted(), [15]);

      refusal = null;
      await repository.flush(_user);
      expect((await entry(id)).status, CashEntryStatus.synced);
      expect(server[id]!['amount'], 15);
    },
  );

  test(
    'correcting a sent entry counts the replacement at once and not the original',
    () async {
      final id = await sentEntry();
      await setRow(id, {'created_by': _biz, 'created_by_name': 'كريم'});
      offline = true;
      final newId = await amend(id, '15', reason: ' خطأ ');
      expect(newId, isNot(id));
      expect(await counted(), [15]);
      expect((await entry(id)).amendPending, isTrue);
      final replacement = await entry(newId);
      expect(replacement.status, CashEntryStatus.pending);
      expect(replacement.replacesRequestId, id);
      expect(replacement.amendReason, 'خطأ');
      // It still belongs to whoever recorded the original.
      expect(replacement.createdBy, _biz);
      expect(replacement.createdByName, 'كريم');
      expect(await repository.unsentCount(_user), 2);
      expect((await repository.replacementOf(_user, id))!.requestId, newId);
      expect((await repository.originalOf(_user, newId))!.requestId, id);
      expect(await repository.replacementOf(_user, newId), isNull);
      expect(await repository.originalOf(_user, id), isNull);
    },
  );

  test(
    'the correction is sent once, and the original becomes amended',
    () async {
      final id = await sentEntry();
      final newId = await amend(id, '15', payee: 'سالم', reason: 'خطأ');
      await repository.flush(_user);
      await repository.flush(_user);
      expect(calls, ['amend_store_cash_entry']);
      expect(bodies.single, {
        'p_business_id': _biz,
        'p_client_request_id': id,
        'p_new_client_request_id': newId,
        'p_category': 'goods',
        'p_amount': Money.fromText('15').toDecimalString(),
        'p_currency_code': 'YER',
        'p_payment_method': 'bank_transfer',
        'p_note': 'مصحّحة',
        'p_payee': 'سالم',
        'p_entry_date': '2026-12-20',
        'p_receipt': 'keep',
        'p_reason': 'خطأ',
      });
      for (var read = 0; read < 2; read++) {
        final original = await entry(id);
        expect(original.voided && original.amended, isTrue);
        expect(original.amendPending, isFalse);
        expect(original.unsent, isFalse);
        final replacement = await entry(newId);
        expect(replacement.status, CashEntryStatus.synced);
        expect(replacement.serverId, 'srv-$newId');
        expect(replacement.replacesRequestId, id);
        expect(await counted(), [15]);
        expect(await repository.unsentCount(_user), 0);
        await repository.pull(_user, _biz, 'owner');
      }
      // The replacement is an entry like any other.
      final third = await amend(newId, '16');
      await repository.flush(_user);
      expect((await entry(third)).replacesRequestId, newId);
      expect(await counted(), [16]);
    },
  );

  test('an answer read before the correction does not undo it', () async {
    final id = await sentEntry();
    final before = {...server[id]!};
    final newId = await amend(id, '15');
    await repository.flush(_user);
    server
      ..clear()
      ..[id] = before;
    await repository.pull(_user, _biz, 'owner');
    expect((await entry(id)).amended, isTrue);
    expect((await entry(newId)).status, CashEntryStatus.synced);
    expect(await counted(), [15]);
  });

  test(
    'a refused correction brings the original back and keeps the replacement with its reason',
    () async {
      final id = await sentEntry();
      final newId = await amend(id, '15');
      refusal = closed;
      await repository.flush(_user);
      expect(await counted(), [10]);
      expect((await entry(id)).amendPending, isFalse);
      expect((await entry(newId)).status, CashEntryStatus.refused);
      expect((await entry(newId)).error, contains('أُقفلت الفترة'));

      // Sent again as it is: again only one of the two counts.
      offline = true;
      await repository.retry(_user, newId);
      expect(await counted(), [15]);
      expect((await entry(id)).amendPending, isTrue);
      offline = false;
      refusal = null;
      await repository.flush(_user);
      expect(await counted(), [15]);
      expect((await entry(id)).amended, isTrue);
    },
  );

  test(
    'a refused replacement is corrected in place under a fresh id',
    () async {
      final id = await sentEntry();
      final refused = await amend(id, '15');
      refusal = closed;
      await repository.flush(_user);
      offline = true;
      final fresh = await amend(refused, '20', reason: 'ثانية');
      expect(fresh, isNot(refused));
      expect(await repository.find(_user, refused), isNull);
      expect((await entry(fresh)).replacesRequestId, id);
      expect((await entry(fresh)).amendReason, 'ثانية');
      expect((await entry(id)).amendPending, isTrue);
      expect(await counted(), [20]);

      // Never sent under this id, so it may still change in place.
      expect(await amend(fresh, '21'), fresh);
      offline = false;
      refusal = null;
      await repository.flush(_user);
      expect(bodies.last['p_client_request_id'], id);
      expect(bodies.last['p_new_client_request_id'], fresh);
      expect(await counted(), [21]);
    },
  );

  test(
    'reading from the server before the correction is sent keeps both rows as they are',
    () async {
      final id = await sentEntry();
      final newId = await amend(id, '15');
      await repository.pull(_user, _biz, 'owner');
      expect((await entry(id)).amendPending, isTrue);
      expect((await entry(id)).voided, isFalse);
      expect((await entry(newId)).status, CashEntryStatus.pending);
      expect((await entry(newId)).replacesRequestId, id);
      expect(await counted(), [15]);
    },
  );

  test(
    'a correction that was cut off is sent again with the same ids',
    () async {
      final id = await sentEntry();
      final newId = await amend(id, '15');
      cutOff = true;
      await repository.flush(_user);
      expect((await entry(newId)).status, CashEntryStatus.pending);
      expect(await counted(), [15]);
      // The server may have it: neither row changes until it answers.
      await expectLater(amend(newId, '20'), refusedAs('not_amendable'));
      await expectLater(amend(id, '20'), refusedAs('not_amendable'));
      expect(await repository.remove(_user, newId), isFalse);

      cutOff = false;
      await repository.flush(_user);
      expect(calls, ['amend_store_cash_entry', 'amend_store_cash_entry']);
      expect(bodies.last, bodies.first);
      expect(server.length, 2);
      expect((await entry(newId)).serverId, 'srv-$newId');
      expect((await entry(id)).amended, isTrue);
      expect(await counted(), [15]);
    },
  );

  test('a correction that was cut off is settled by reading too', () async {
    final id = await sentEntry();
    final newId = await amend(id, '15');
    cutOff = true;
    await repository.syncQuietly(_user, _biz, 'owner');
    expect((await entry(newId)).status, CashEntryStatus.synced);
    expect((await entry(id)).amended, isTrue);
    expect((await entry(id)).amendPending, isFalse);
    expect(await counted(), [15]);
    expect(await repository.unsentCount(_user), 0);
  });

  test('an entry with a waiting cancellation cannot be corrected', () async {
    final id = await sentEntry();
    offline = true;
    await repository.cancel(_user, id, 'خطأ');
    await expectLater(amend(id, '15'), refusedAs('not_amendable'));
    offline = false;
    await repository.flush(_user);
    await expectLater(amend(id, '15'), refusedAs('not_amendable'));
    await expectLater(amend('missing', '15'), refusedAs('not_amendable'));
    expect((await repository.list(_user, _biz, 'owner')).length, 1);
  });

  test('removing a refused replacement leaves the original in force', () async {
    final id = await sentEntry();
    final newId = await amend(id, '15');
    refusal = closed;
    await repository.flush(_user);
    expect(await repository.remove(_user, newId), isTrue);
    expect(await counted(), [10]);
    expect((await entry(id)).unsent, isFalse);

    // One that was never sent goes the same way.
    final unsent = await amend(id, '15');
    expect(await repository.remove(_user, unsent), isTrue);
    expect(await counted(), [10]);
    expect((await entry(id)).amendPending, isFalse);
  });

  test('only one correction of an entry waits at a time', () async {
    final id = await sentEntry();
    final first = await amend(id, '15');
    refusal = closed;
    await repository.flush(_user);
    offline = true;
    final second = await amend(id, '20');
    expect((await repository.replacementOf(_user, id))!.requestId, second);
    await repository.retry(_user, first);
    expect((await entry(first)).status, CashEntryStatus.refused);
    expect((await entry(first)).error, isNotNull);
    await expectLater(amend(first, '30'), refusedAs('not_amendable'));
    expect(await counted(), [20]);
    // The original waits for the second one, whatever happens to the first.
    expect(await repository.remove(_user, first), isTrue);
    expect((await entry(id)).amendPending, isTrue);
    expect(await counted(), [20]);
  });

  test('an entry corrected or cancelled elsewhere refuses ours', () async {
    final corrected = await sentEntry();
    final cancelled = await sentEntry('100');
    final ours = await amend(corrected, '15');
    final other = await amend(cancelled, '150');
    server[corrected]!['voided_at'] = '2026-12-28T00:00:00Z';
    server['theirs'] = {
      ...server[corrected]!,
      'id': 'srv-theirs',
      'client_request_id': 'theirs',
      'amount': 12,
      'voided_at': null,
      'replaces_entry_id': 'srv-$corrected',
    };
    server[cancelled]!['voided_at'] = '2026-12-28T00:00:00Z';
    // Read before ours is sent: theirs counts, ours does not.
    await repository.pull(_user, _biz, 'owner');
    expect(await counted(), [12]);
    expect((await entry(ours)).status, CashEntryStatus.refused);
    expect((await entry(ours)).error, contains('من جهاز آخر'));
    expect((await entry(other)).status, CashEntryStatus.refused);
    expect(
      (await repository.replacementOf(_user, corrected))!.requestId,
      'theirs',
    );
    await repository.retry(_user, ours);
    expect((await entry(ours)).status, CashEntryStatus.refused);
  });

  test('no moment of a read counts two corrections of one entry', () async {
    final id = await sentEntry();
    await amend(id, '15');
    server[id]!['voided_at'] = '2026-12-28T00:00:00Z';
    server['theirs'] = {
      ...server[id]!,
      'id': 'srv-theirs',
      'client_request_id': 'theirs',
      'amount': 12,
      'voided_at': null,
      'replaces_entry_id': 'srv-$id',
    };
    final db = await AppDatabase.instance.database;
    final seen = <Future<List<double>>>[];
    void look() => seen.add(
      db
          .query(StoreCashRepository.table)
          .then(
            (rows) => [
              for (final e in rows.map(StoreCashEntry.fromRow))
                if (e.counts) e.amount,
            ],
          ),
    );
    StoreCashRepository.changes.addListener(look);
    addTearDown(() => StoreCashRepository.changes.removeListener(look));
    await repository.pull(_user, _biz, 'owner');
    expect(seen, isNotEmpty);
    for (final amounts in await Future.wait(seen)) {
      expect(amounts, [12]);
    }
  });

  /// Cancelled entries that fill the first page of a read up to its last row.
  void fillFirstPage(Map<String, dynamic> like) {
    for (var i = 0; i < 499; i++) {
      server['old-$i'] = {
        ...like,
        'id': 'srv-old-$i',
        'client_request_id': 'old-$i',
        'updated_at': '2026-01-02T00:00:00.000Z',
        'voided_at': '2026-01-02T00:00:00.000Z',
        'replaces_entry_id': null,
      };
    }
  }

  /// Ours waits, and theirs closes the first page: the original it corrects
  /// is alone on the second.
  Future<(String, String)> correctedOnTwoPages() async {
    final id = await sentEntry();
    final ours = await amend(id, '15');
    const at = '2026-01-03T00:00:00.000Z';
    fillFirstPage(server[id]!);
    server['theirs'] = {
      ...server[id]!,
      'id': 'srv-0',
      'client_request_id': 'theirs',
      'amount': 12,
      'updated_at': at,
      'replaces_entry_id': 'srv-$id',
    };
    server[id]!
      ..['voided_at'] = at
      ..['updated_at'] = at;
    return (id, ours);
  }

  test('a read cut off between pages applies none of them', () async {
    final (id, ours) = await correctedOnTwoPages();
    onNextPage = () async => throw const SocketException('cut off');
    await expectLater(repository.pull(_user, _biz, 'owner'), throwsA(anything));
    // The client asks for a page again before it gives up.
    expect(reads.last, contains('or'));
    expect(await counted(), [15]);
    expect(await repository.find(_user, 'theirs'), isNull);
    expect(await repository.find(_user, 'old-0'), isNull);
    expect((await entry(id)).amendPending, isTrue);
    expect((await entry(ours)).status, CashEntryStatus.pending);
    expect(
      await AppDatabase.instance.getSyncStateValue(
        'store_cash_cursor:owner:$_biz',
      ),
      isNull,
    );
  });

  test('an original and its correction may come on different pages', () async {
    final (id, ours) = await correctedOnTwoPages();
    List<double>? between;
    onNextPage = () async => between = await counted();
    await repository.pull(_user, _biz, 'owner');
    expect(reads.length, 2);
    expect(between, [15]);
    expect(await counted(), [12]);
    expect((await entry('theirs')).replacesRequestId, id);
    expect((await entry(id)).amended, isTrue);
    expect((await entry(ours)).status, CashEntryStatus.refused);
  });

  test('our own correction on a later page is not refused', () async {
    final id = await sentEntry();
    final newId = await amend(id, '15');
    cutOff = true;
    await repository.flush(_user);
    fillFirstPage(server[id]!);
    server[id]!['updated_at'] = '2026-01-03T00:00:00.000Z';
    server[newId]!['updated_at'] = '2026-01-04T00:00:00.000Z';
    await repository.pull(_user, _biz, 'owner');
    expect(reads.length, 2);
    expect((await entry(newId)).status, CashEntryStatus.synced);
    expect((await entry(newId)).error, isNull);
    expect((await entry(id)).amended, isTrue);
    expect(await counted(), [15]);
  });

  test(
    'cancelling a correction the server refuses cancels the original',
    () async {
      final id = await sentEntry();
      final newId = await amend(id, '15');
      onWrite = (_) async => throw const SocketException('cut off');
      await repository.flush(_user);
      onWrite = null;
      expect((await entry(newId)).dispatched, isTrue);
      expect(await repository.cancel(_user, newId, 'مكررة'), isTrue);
      expect(await counted(), isEmpty);

      refusal = closed;
      await repository.flush(_user);
      final original = await entry(id);
      expect(original.amendPending, isFalse);
      expect(original.voidPending, isTrue);
      expect(original.voidReason, 'مكررة');
      final refused = await entry(newId);
      expect(refused.status, CashEntryStatus.refused);
      expect(refused.voidPending, isFalse);
      expect(refused.error, contains('أُقفلت الفترة'));
      expect(await counted(), isEmpty);

      refusal = null;
      calls.clear();
      await repository.flush(_user);
      await repository.flush(_user);
      expect(calls, ['void_store_cash_entry']);
      expect(bodies.last['p_client_request_id'], id);
      expect(bodies.last['p_reason'], 'مكررة');
      expect((await entry(id)).voided, isTrue);
      expect(await counted(), isEmpty);
    },
  );

  test(
    'a cancellation is not moved to an original that is cancelled already',
    () async {
      final id = await sentEntry();
      final newId = await amend(id, '15');
      await repository.cancel(_user, newId, 'مكررة');
      server[id]!['voided_at'] = '2026-12-28T00:00:00Z';
      await repository.flush(_user);
      expect((await entry(newId)).status, CashEntryStatus.refused);
      expect((await entry(id)).voidPending, isFalse);
      expect((await entry(id)).amendPending, isFalse);
      await repository.syncQuietly(_user, _biz, 'owner');
      expect(calls, isNot(contains('void_store_cash_entry')));
      expect(await counted(), isEmpty);
    },
  );

  test('cancelling says whether anything was cancelled', () async {
    final id = await sentEntry();
    offline = true;
    final newId = await amend(id, '15');
    expect(await repository.cancel(_user, id, ''), isFalse);
    expect(await repository.cancel(_user, 'missing', ''), isFalse);
    expect(await repository.cancel(_user, newId, ''), isTrue);
  });

  test('a read that overtakes the answer keeps the photo waiting', () async {
    final id = await pay('', receiptPath: photoA);
    await repository.flush(_user);
    final newId = await amend(id, '15');
    onAmended = () => repository.pull(_user, _biz, 'owner');
    await repository.flush(_user);
    final replacement = await entry(newId);
    expect(replacement.status, CashEntryStatus.synced);
    expect(replacement.hasReceipt, isTrue);
    expect(replacement.receiptPath, photoA);
    expect(replacement.receiptState, ReceiptState.pending);
    expect((await entry(id)).unsent, isFalse);
    expect(await counted(), [15]);
  });

  test('a cancelled original refuses the correction at once', () async {
    final id = await sentEntry();
    final newId = await amend(id, '15');
    server[id]!['voided_at'] = '2026-12-28T00:00:00Z';
    await repository.flush(_user);
    expect((await entry(newId)).status, CashEntryStatus.refused);
    expect((await entry(newId)).error, contains('من جهاز آخر'));
    await repository.pull(_user, _biz, 'owner');
    expect(await counted(), isEmpty);
  });

  test('a server without amendments keeps the correction waiting', () async {
    final id = await sentEntry();
    noAmendments = true;
    final newId = await amend(id, '15');
    for (var i = 0; i < 4; i++) {
      await repository.syncQuietly(_user, _biz, 'owner');
    }
    expect((await entry(newId)).status, CashEntryStatus.pending);
    expect((await entry(id)).amendPending, isTrue);
    expect(await counted(), [15]);

    noAmendments = false;
    await repository.flush(_user);
    expect((await entry(newId)).status, CashEntryStatus.synced);
    expect(await counted(), [15]);
  });

  test('a corrected entry cannot be cancelled, its replacement can', () async {
    final id = await sentEntry();
    offline = true;
    final newId = await amend(id, '15');
    await repository.cancel(_user, id, 'خطأ');
    expect((await entry(id)).voidPending, isFalse);
    // Cancelled while it waits: sent, then cancelled, and never counted.
    await repository.cancel(_user, newId, 'خطأ');
    expect(await counted(), isEmpty);
    await expectLater(amend(newId, '20'), refusedAs('not_amendable'));
    offline = false;
    await repository.flush(_user);
    expect(calls, ['amend_store_cash_entry', 'void_store_cash_entry']);
    expect(bodies.last['p_client_request_id'], newId);
    await repository.cancel(_user, id, 'خطأ');
    expect((await entry(id)).voidPending, isFalse);
    expect(await counted(), isEmpty);
  });

  test('a cashier cannot correct what was sent', () async {
    final id = await sentEntry();
    await expectLater(
      amend(id, '15', role: 'cashier'),
      refusedAs('not_allowed'),
    );
    final newId = await amend(id, '15');
    // A correction of a sent entry stays with those who keep the books.
    await expectLater(
      amend(newId, '20', role: 'cashier'),
      refusedAs('not_allowed'),
    );
    offline = true;
    final another = await spend('30');
    await setRow(another, {'created_by': _biz});
    await expectLater(
      amend(another, '20', role: 'cashier'),
      refusedAs('not_allowed'),
    );
    expect(await counted(), [15, 30]);
  });

  test('a change made while the queue is being sent is what is sent', () async {
    offline = true;
    await spend('10');
    await Future<void>.delayed(const Duration(milliseconds: 2));
    final second = await spend('20');
    offline = false;
    var changed = false;
    onWrite = (_) async {
      if (changed) return;
      changed = true;
      await amend(second, '25');
    };
    await repository.flush(_user);
    expect(server[second]!['amount'], 25);
    expect(await counted(), [10, 25]);
    // Once a try was made the server may have it.
    offline = true;
    final third = await spend('30');
    await setRow(third, {'dispatched': 1});
    await expectLater(amend(third, '35'), refusedAs('not_amendable'));
  });

  test('each receipt choice reaches the replacement and the server', () async {
    final id = await sentEntry();
    await setRow(id, {
      'has_receipt': 1,
      'receipt_file_id': 'file-1',
      'receipt_path': photoA,
      'receipt_state': 'uploaded',
    });
    server[id]!
      ..['has_receipt'] = true
      ..['receipt_file_id'] = 'file-1';
    final kept = await amend(id, '11');
    expect((await entry(kept)).hasReceipt, isTrue);
    expect((await entry(kept)).receiptFileId, 'file-1');
    expect((await entry(kept)).receiptPath, photoA);
    expect((await entry(kept)).receiptState, ReceiptState.uploaded);
    await repository.flush(_user);
    expect(bodies.last['p_receipt'], 'keep');
    expect((await entry(kept)).receiptFileId, 'file-1');

    final replaced = await amend(
      kept,
      '12',
      receipt: ReceiptChange.replace,
      receiptPath: photoB,
    );
    // Changed again before it is sent: the new photo is still a new photo.
    expect(await amend(replaced, '13'), replaced);
    expect((await entry(replaced)).receiptPath, photoB);
    expect((await entry(replaced)).receiptFileId, isNull);
    expect((await entry(replaced)).receiptState, ReceiptState.pending);
    expect((await entry(kept)).receiptPath, photoA);
    await repository.flush(_user);
    expect(bodies.last['p_receipt'], 'replace');
    expect((await entry(replaced)).receiptState, ReceiptState.pending);

    final none = await amend(replaced, '14', receipt: ReceiptChange.none);
    expect((await entry(none)).hasReceipt, isFalse);
    expect((await entry(none)).receiptPath, isNull);
    expect((await entry(none)).receiptState, ReceiptState.none);
    await repository.flush(_user);
    expect(bodies.last['p_receipt'], 'none');
    // Its photo went with the correction, so nothing of it waits.
    expect((await entry(replaced)).unsent, isFalse);
    await expectLater(
      amend(none, '15', receipt: ReceiptChange.replace),
      throwsArgumentError,
    );
  });

  test('a kept photo is taken as it stands when the server agrees', () async {
    final id = await pay('', receiptPath: photoA);
    await repository.flush(_user);
    offline = true;
    final newId = await amend(id, '15');
    expect((await entry(newId)).receiptState, ReceiptState.pending);
    // It arrived with the original in the meantime.
    await setRow(id, {
      'receipt_state': 'uploaded',
      'receipt_file_id': 'file-1',
    });
    offline = false;
    await repository.flush(_user);
    expect((await entry(newId)).receiptState, ReceiptState.uploaded);
    expect((await entry(newId)).receiptFileId, 'file-1');
    expect((await entry(newId)).receiptPath, photoA);
  });

  test('an unsent entry changes its receipt in place', () async {
    offline = true;
    final id = await pay('', receiptPath: photoA);
    await amend(id, '15');
    expect((await entry(id)).receiptPath, photoA);
    await amend(id, '15', receipt: ReceiptChange.replace, receiptPath: photoB);
    expect((await entry(id)).receiptPath, photoB);
    expect((await entry(id)).receiptState, ReceiptState.pending);
    await amend(id, '15', receipt: ReceiptChange.none);
    expect((await entry(id)).hasReceipt, isFalse);
    offline = false;
    await repository.flush(_user);
    expect(bodies.last['p_has_receipt'], isFalse);
  });

  test('a cashier is suggested only the payees they wrote', () async {
    offline = true;
    await pay('سالم');
    final other = await pay('سعيد');
    await setRow(other, {'created_by': _biz});
    Future<Set<String>> suggested(String? role) async =>
        (await repository.payees(
          _user,
          _biz,
          CashEntryKind.expense,
          role: role,
        )).toSet();
    expect(await suggested('cashier'), {'سالم'});
    expect(await suggested('accountant'), {'سالم', 'سعيد'});
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(() => databaseAnswer(40));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Waits for what a step leads to. The notice and the list do not change
  /// together, and how long each takes depends on the machine.
  Future<void> settleUntil(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.runAsync(() => databaseAnswer(40));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> show(WidgetTester tester, String role) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        builder: (_, child) =>
            Directionality(textDirection: TextDirection.rtl, child: child!),
        home: StoreCashView(
          repository: repository,
          owner: _user,
          businessId: _biz,
          role: role,
          currencies: const ['YER'],
        ),
      ),
    );
    await settle(tester);
  }

  /// Saves an entry and waits for both the notice and its state in the list.
  Future<void> addOnScreen(
    WidgetTester tester,
    String amount, {
    required String notice,
    required String state,
  }) async {
    await tester.tap(find.text('عملية جديدة'));
    await settle(tester);
    await tester.enterText(find.byKey(const Key('cash-entry-amount')), amount);
    await tester.tap(find.text('حفظ'));
    await settleUntil(
      tester,
      () =>
          find.textContaining(notice).evaluate().isNotEmpty &&
          find.text(state).evaluate().isNotEmpty,
    );
  }

  testWidgets('a refused expense says why, and can be sent again', (
    tester,
  ) async {
    refusal = ('22023', 'Accounting period is closed');
    await show(tester, 'owner');
    await addOnScreen(
      tester,
      '2500',
      notice: 'أُقفلت الفترة',
      state: 'لم يقبلها الخادم',
    );
    expect(find.textContaining('أُقفلت الفترة'), findsOneWidget);
    expect(find.text('لم يقبلها الخادم'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    await settle(tester);
    await tester.tap(find.text('شراء بضاعة'));
    await settle(tester);
    expect(find.textContaining('أُقفلت الفترة'), findsOneWidget);
    refusal = null;
    await tester.tap(find.text('إعادة الإرسال'));
    await settleUntil(
      tester,
      () =>
          find.text('قُبلت العملية.').evaluate().isNotEmpty &&
          find.text('لم يقبلها الخادم').evaluate().isEmpty,
    );
    expect(find.text('قُبلت العملية.'), findsOneWidget);
    expect(find.text('لم يقبلها الخادم'), findsNothing);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('the form says what does not belong in each kind', (
    tester,
  ) async {
    await show(tester, 'owner');
    await tester.tap(find.text('عملية جديدة'));
    await settle(tester);
    expect(find.textContaining('ما تأخذه لنفسك أو لبيتك'), findsOneWidget);
    expect(find.textContaining('سداد العملاء سجّله'), findsNothing);

    await tester.tap(find.text('دخل نقدي').last);
    await settle(tester);
    expect(find.textContaining('سداد العملاء سجّله'), findsOneWidget);
    expect(find.textContaining('ما تأخذه لنفسك أو لبيتك'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('offline shows a quiet note and keeps the entry', (tester) async {
    offline = true;
    await show(tester, 'owner');
    expect(find.textContaining('تُسجَّل العمليات على جهازك'), findsOneWidget);
    await addOnScreen(
      tester,
      '2500',
      notice: 'حُفظت على جهازك',
      state: 'بانتظار الرفع',
    );
    expect(find.text('بانتظار الرفع'), findsOneWidget);
    expect(find.textContaining('حُفظت على جهازك'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a cashier is not offered to cancel a sent entry', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await spend('10');
      await repository.flush(_user);
    });
    await show(tester, 'cashier');
    // The summary above the list names the category too.
    await tester.tap(find.widgetWithText(ListTile, 'إيجار').first);
    await settle(tester);
    expect(find.text('إلغاء العملية'), findsNothing);
    expect(find.textContaining('اطلب ذلك من مالك المتجر'), findsOneWidget);
  });
}
