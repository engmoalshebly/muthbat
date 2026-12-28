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
  (String, String)? refusal;
  var offline = false;
  var clock = 0;

  /// The arguments of each call, and what each read asked for.
  final bodies = <Map<String, dynamic>>[];
  final reads = <Map<String, String>>[];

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
  });

  setUp(() async {
    server.clear();
    calls.clear();
    refusal = null;
    offline = false;
    bodies.clear();
    reads.clear();
    oldServer = false;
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
        if (request.method == 'GET') {
          reads.add(request.url.queryParameters);
          if (oldServer &&
              request.url.queryParameters['select']!.contains('payee')) {
            return reply({
              'code': '42703',
              'message': 'column does not exist',
            }, 400);
          }
          return reply(server.values.toList());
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
      final id = await pay('  مؤسسة الكهرباء ', receiptPath: '/tmp/a.jpg');
      final saved = await entry(id);
      expect(saved.payee, 'مؤسسة الكهرباء');
      expect(saved.hasReceipt, isTrue);
      expect(saved.receiptPath, '/tmp/a.jpg');
      expect(saved.receiptState, ReceiptState.pending);
      expect(saved.serverId, isNull);

      await repository.flush(_user);
      expect(bodies.single['p_payee'], 'مؤسسة الكهرباء');
      expect(bodies.single['p_has_receipt'], isTrue);
      final sent = await entry(id);
      expect(sent.serverId, 'srv-$id');
      // Nothing uploads it yet, so it still waits.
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
      final id = await pay('سالم', receiptPath: '/tmp/a.jpg');
      final later = await pay('علي');
      await repository.flush(_user);
      final db = await AppDatabase.instance.database;
      // A photo added after sending, one the server refused, and a correction
      // still to be sent.
      await db.update(
        StoreCashRepository.table,
        {
          'has_receipt': 1,
          'receipt_path': '/tmp/b.jpg',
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
      expect(first.receiptPath, '/tmp/a.jpg');
      expect(first.receiptState, ReceiptState.pending);
      expect(first.hasReceipt, isTrue);

      final second = await entry(later);
      expect(second.receiptPath, '/tmp/b.jpg');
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
    final first = server.remove(original)!;
    server[original] = first;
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
    final waiting = await pay('سالم', receiptPath: '/tmp/a.jpg');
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
    await tester.tap(find.text('إيجار').first);
    await settle(tester);
    expect(find.text('إلغاء العملية'), findsNothing);
    expect(find.textContaining('اطلب ذلك من مالك المتجر'), findsOneWidget);
  });
}
