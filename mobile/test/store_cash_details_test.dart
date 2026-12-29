import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/finance/currency_info.dart';
import 'package:muthbat/core/finance/money.dart';
import 'package:muthbat/core/services/network_status.dart';
import 'package:muthbat/features/merchant/presentation/widgets/attachment_picker_widget.dart';
import 'package:muthbat/features/store_cash/data/cash_receipt_repository.dart';
import 'package:muthbat/features/store_cash/data/store_cash_entry.dart';
import 'package:muthbat/features/store_cash/data/store_cash_repository.dart';
import 'package:muthbat/features/store_cash/presentation/cash_entry_sheet.dart';
import 'package:muthbat/features/store_cash/presentation/store_cash_screen.dart';
import 'package:muthbat/shared/widgets/form_sheet_components.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/database_answer.dart';

const _user = 'c6900000-0000-0000-0000-000000000001';
const _other = 'c6900000-0000-0000-0000-000000000002';
const _biz = 'c6900000-0000-0000-0000-0000000000b1';

/// A picture of one dot, so a thumbnail can be decoded.
final _dot = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhg'
  'GAWjR9awAAAABJRU5ErkJggg==',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SupabaseClient client;
  late StoreCashRepository repository;
  late Directory folder;
  late String photo, serverPhoto;

  var offline = false;
  (String, String)? refusal;

  /// The last part of the path of each request, in order.
  final calls = <String>[];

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
    calls.add('${request.method} $name');
    if (request.method == 'GET') return reply(<Object>[]);
    // Photos stay waiting: the storage is not part of these tests.
    if (name == 'signed-document-upload') return reply({}, 500);
    if (refusal case (final code, final message)) {
      return reply({'code': code, 'message': message}, 400);
    }
    return reply('srv-new');
  }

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
    folder = await Directory.systemTemp.createTemp('store-cash-details-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
    photo = (File('${folder.path}/mine.png')..writeAsBytesSync(_dot)).path;
    serverPhoto = (File(
      '${folder.path}/server.png',
    )..writeAsBytesSync(_dot)).path;
  });

  setUp(() async {
    offline = true;
    refusal = null;
    calls.clear();
    NetworkStatus.debugOnline = () async => !offline;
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
    await AppDatabase.instance.bindAccount(_user);
    final db = await AppDatabase.instance.database;
    await StoreCashRepository.createTable(db);
    await db.delete(StoreCashRepository.table);
    final stored = Directory('${folder.path}/muthbat_attachments');
    if (await stored.exists()) await stored.delete(recursive: true);
  });

  tearDown(() => NetworkStatus.debugOnline = null);

  List<File> storedPhotos() {
    final stored = Directory('${folder.path}/muthbat_attachments');
    return stored.existsSync()
        ? stored.listSync(recursive: true).whereType<File>().toList()
        : [];
  }

  final today = DateUtils.dateOnly(DateTime.now());
  final lastMonth = DateTime(today.year, today.month - 1, 15);

  Future<void> setRow(String id, Map<String, Object?> values) async =>
      (await AppDatabase.instance.database).update(
        StoreCashRepository.table,
        values,
        where: 'request_id=?',
        whereArgs: [id],
      );

  Future<String> add({Map<String, Object?> extra = const {}}) async {
    final id = await repository.add(
      _user,
      businessId: _biz,
      kind: CashEntryKind.expense,
      category: 'rent',
      amount: Money.fromText('1500'),
      currency: 'YER',
      paymentMethod: 'bank_transfer',
      date: today,
      note: 'إيجار المحل',
      payee: 'المؤجر',
    );
    if (extra.isNotEmpty) await setRow(id, extra);
    return id;
  }

  /// An entry the server has.
  Future<String> sent([Map<String, Object?> extra = const {}]) async {
    final id = await add();
    await setRow(id, {
      'status': 'synced',
      'dispatched': 1,
      'server_id': 'srv-$id',
      ...extra,
    });
    return id;
  }

  Future<String> correct(
    String id, {
    String amount = '1600',
    String category = 'rent',
    String method = 'bank_transfer',
    DateTime? date,
    String payee = 'المؤجر',
    ReceiptChange receipt = ReceiptChange.keep,
    String reason = '',
  }) => repository.amend(
    _user,
    id,
    role: 'owner',
    category: category,
    amount: Money.fromText(amount),
    currency: 'YER',
    paymentMethod: method,
    date: date ?? today,
    note: 'إيجار المحل',
    payee: payee,
    receipt: receipt,
    reason: reason,
  );

  /// The server took the correction [next] of [id].
  Future<void> accepted(String id, String next) async {
    await setRow(next, {'status': 'synced', 'dispatched': 1});
    await setRow(id, {'amended': 1, 'voided': 1, 'amend_pending': 0});
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() => databaseAnswer(20));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> settleUntil(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.runAsync(() => databaseAnswer(40));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<T> real<T>(WidgetTester tester, Future<T> Function() work) async =>
      (await tester.runAsync(work)) as T;

  Future<Map<String, Object?>> row(WidgetTester tester, String id) => real(
    tester,
    () async => (await (await AppDatabase.instance.database).query(
      StoreCashRepository.table,
      where: 'request_id=?',
      whereArgs: [id],
    )).single,
  );

  Future<void> show(
    WidgetTester tester,
    String role, {
    double width = 390,
    // Tall: rows are built only as they come into view.
    double height = 2400,
  }) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        builder: (_, child) =>
            Directionality(textDirection: TextDirection.rtl, child: child!),
        home: StoreCashView(
          // A page of its own each time: it reads the list for its role.
          key: UniqueKey(),
          repository: repository,
          owner: _user,
          businessId: _biz,
          role: role,
          currencies: const ['YER'],
          receipts: CashReceiptRepository(client: client),
        ),
      ),
    );
    await settle(tester);
  }

  /// Finds only in the sheet: the list stays behind it.
  Finder inSheet(Finder finder) =>
      find.descendant(of: find.byType(FormSheet), matching: finder);
  Finder sheetText(String text) => inSheet(find.text(text));

  Future<void> openDetails(WidgetTester tester, String id) async {
    final tile = find.byKey(ValueKey(id));
    await tester.ensureVisible(tile);
    await tester.pump();
    await tester.tap(tile);
    await settle(tester);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.tap(sheetText('إغلاق'));
    await settle(tester);
  }

  Future<void> press(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pump();
    await tester.tap(finder);
    await settle(tester);
  }

  /// Cancelled and amended rows are hidden until asked for.
  Future<void> showCancelled(WidgetTester tester) async {
    await press(tester, find.byKey(const Key('cash-filters-open')));
    await press(tester, find.text('إظهار الملغاة والمعدَّلة'));
    await press(tester, find.text('عرض النتائج'));
  }

  Future<void> choosePhoto(WidgetTester tester) async {
    tester
        .widget<AttachmentPickerWidget>(find.byType(AttachmentPickerWidget))
        .onFileSelected(File(photo));
    await settle(tester);
  }

  /// Saves the open form with a new amount.
  Future<void> saveAmount(WidgetTester tester, String notice) async {
    await tester.enterText(find.byKey(const Key('cash-entry-amount')), '20');
    await tester.tap(find.text('حفظ'));
    await settleUntil(
      tester,
      () => find.textContaining(notice).evaluate().isNotEmpty,
    );
  }

  String changed(String before, String after) =>
      '\u2068$before\u2069 ← \u2068$after\u2069';

  const thumbnail = Key('cash-receipt-photo');
  const notArrived = 'صورة الفاتورة لم تصل بعد.';
  String shownPhoto(WidgetTester tester) =>
      (tester.widget<Image>(find.byKey(thumbnail)).image as FileImage)
          .file
          .path;

  testWidgets('a keeper is offered to edit a sent entry, a cashier is not', (
    tester,
  ) async {
    final id = await real(tester, sent);
    for (final role in ['owner', 'admin', 'accountant']) {
      await show(tester, role);
      await openDetails(tester, id);
      expect(sheetText('تعديل'), findsOneWidget, reason: role);
      expect(sheetText('إلغاء العملية'), findsOneWidget, reason: role);
      expect(tester.takeException(), isNull);
      await close(tester);
    }
    await show(tester, 'cashier');
    await openDetails(tester, id);
    expect(sheetText('تعديل'), findsNothing);
    expect(sheetText('حذف'), findsNothing);
    expect(sheetText('إلغاء العملية'), findsNothing);
    expect(inSheet(find.textContaining('اطلب ذلك من مالك المتجر')), findsOne);
  });

  testWidgets('a cashier can edit and delete an entry that was not sent', (
    tester,
  ) async {
    final waiting = await real(tester, add);
    final refused = await real(
      tester,
      () => add(extra: {'status': 'refused', 'error': 'سبب الرفض'}),
    );
    final beingSent = await real(tester, () => add(extra: {'dispatched': 1}));
    await show(tester, 'cashier');
    for (final id in [waiting, refused]) {
      await openDetails(tester, id);
      expect(sheetText('تعديل'), findsOneWidget);
      expect(sheetText('حذف'), findsOneWidget);
      expect(sheetText('إلغاء العملية'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.tapAt(const Offset(10, 10));
      await settle(tester);
    }
    // The server may have it, and would not take the change.
    await openDetails(tester, beingSent);
    expect(sheetText('تعديل'), findsNothing);
    expect(sheetText('حذف'), findsNothing);
    await close(tester);

    await openDetails(tester, waiting);
    await tester.tap(sheetText('تعديل'));
    await settle(tester);
    expect(find.text('تعديل مصروف'), findsOneWidget);
    await saveAmount(tester, 'حُفظت على جهازك');
    expect(
      (await row(tester, waiting))['amount_minor'],
      Money.fromText('20').minorUnits,
    );
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('the details name who recorded it for a keeper, and «أنت» for '
      "one's own", (tester) async {
    final (mine, theirs, unnamed) = await real(
      tester,
      () async => (
        await sent(),
        await sent({'created_by': _other, 'created_by_name': 'سالم'}),
        await sent({'created_by': _other}),
      ),
    );
    await show(tester, 'owner');
    await openDetails(tester, mine);
    expect(sheetText('سجّلها'), findsOneWidget);
    expect(sheetText('أنت'), findsOneWidget);
    expect(sheetText('المستفيد'), findsOneWidget);
    expect(sheetText('المؤجر'), findsOneWidget);
    await close(tester);
    await openDetails(tester, theirs);
    expect(sheetText('سالم'), findsOneWidget);
    expect(sheetText('أنت'), findsNothing);
    await close(tester);
    await openDetails(tester, unnamed);
    expect(sheetText('أحد أفراد فريق المتجر'), findsOneWidget);
    await close(tester);

    await show(tester, 'cashier');
    expect(find.byKey(ValueKey(theirs)), findsNothing);
    await openDetails(tester, mine);
    expect(sheetText('أنت'), findsOneWidget);
  });

  testWidgets('an amended entry says «عُدّلت» and opens its replacement', (
    tester,
  ) async {
    final (id, next) = await real(tester, () async {
      final id = await sent();
      final next = await correct(id);
      await accepted(id, next);
      return (id, next);
    });
    await show(tester, 'owner');
    await showCancelled(tester);
    await openDetails(tester, id);
    expect(sheetText('عُدّلت'), findsOneWidget);
    expect(sheetText('ملغاة'), findsNothing);
    expect(sheetText('سبب الإلغاء'), findsNothing);
    expect(sheetText('تعديل'), findsNothing);
    expect(sheetText('إلغاء العملية'), findsNothing);
    await press(tester, sheetText('عرض البديل'));
    expect(sheetText('بديل عن عملية معدَّلة'), findsOneWidget);
    expect(sheetText(formatMoneyAmount(1600, 'YER')), findsOneWidget);
    expect(next, isNot(id));
  });

  testWidgets('cancel and edit are hidden on a row being or already '
      'corrected', (tester) async {
    final (id, next) = await real(tester, () async {
      final id = await sent();
      return (id, await correct(id));
    });
    final done = await real(tester, () => sent({'amended': 1}));
    final cancelled = await real(tester, () => sent({'voided': 1}));
    final cancelling = await real(tester, () => sent({'void_pending': 1}));
    await show(tester, 'owner');
    await showCancelled(tester);
    for (final row in [id, done, cancelled, cancelling]) {
      await openDetails(tester, row);
      expect(sheetText('إلغاء العملية'), findsNothing, reason: row);
      expect(sheetText('تعديل'), findsNothing, reason: row);
      expect(find.byType(AttachmentPickerWidget), findsNothing);
      await close(tester);
    }
    await openDetails(tester, id);
    expect(sheetText('التعديل بانتظار الرفع'), findsOneWidget);
    await press(tester, sheetText('عرض البديل'));
    expect(sheetText('بديل عن عملية معدَّلة'), findsOneWidget);
    // Not sent yet: it can still be changed or dropped.
    expect(sheetText('تعديل'), findsOneWidget);
    expect(sheetText('حذف'), findsOneWidget);
    expect((await row(tester, next))['replaces_request_id'], id);
  });

  testWidgets('a refused correction does not make its original look amended', (
    tester,
  ) async {
    final id = await real(tester, () async {
      final id = await sent();
      final next = await correct(id);
      await setRow(next, {'status': 'refused', 'error': 'لا'});
      await setRow(id, {'amend_pending': 0});
      return id;
    });
    await show(tester, 'owner');
    await openDetails(tester, id);
    expect(sheetText('عرض البديل'), findsNothing);
    expect(sheetText('عُدّلت'), findsNothing);
    expect(sheetText('تعديل'), findsOneWidget);
  });

  testWidgets('a replacement shows what changed and the reason', (
    tester,
  ) async {
    final next = await real(tester, () async {
      final id = await sent({
        'entry_date': cashDate(lastMonth),
        'has_receipt': 1,
        'receipt_file_id': 'file-1',
      });
      final next = await correct(
        id,
        category: 'goods',
        method: 'cash',
        payee: '',
        receipt: ReceiptChange.none,
        reason: 'خطأ في المبلغ',
      );
      await accepted(id, next);
      return next;
    });
    await show(tester, 'owner');
    await openDetails(tester, next);
    String money(num v) => formatMoneyAmount(v.toDouble(), 'YER');
    String day(DateTime d) => DateFormat('yyyy/MM/dd').format(d);
    expect(sheetText('بديل عن عملية معدَّلة'), findsOneWidget);
    for (final change in [
      changed(money(1500), money(1600)),
      changed('إيجار', 'شراء بضاعة'),
      changed(day(lastMonth), day(today)),
      changed('بنك أو محفظة', 'نقدًا'),
      changed('المؤجر', '—'),
      changed('صورة مرفقة', '—'),
    ]) {
      expect(sheetText(change), findsOneWidget, reason: change);
    }
    // The note stayed as it was.
    expect(inSheet(find.textContaining('←')), findsNWidgets(6));
    expect(sheetText('خطأ في المبلغ'), findsOneWidget);
    expect(sheetText('سبب التعديل'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a change between two Latin names reads from the right', (
    tester,
  ) async {
    final next = await real(tester, () async {
      final id = await sent({'payee': 'MTN'});
      final next = await correct(id, amount: '1500', payee: 'YOU');
      await accepted(id, next);
      return next;
    });
    await show(tester, 'owner');
    await openDetails(tester, next);
    final text = changed('MTN', 'YOU');
    final paragraph = tester.renderObject<RenderParagraph>(sheetText(text));
    double left(String name) => paragraph
        .getBoxesForSelection(
          TextSelection(
            baseOffset: text.indexOf(name),
            extentOffset: text.indexOf(name) + name.length,
          ),
        )
        .first
        .left;
    // The arrow points left: what was before is on its right.
    expect(left('MTN'), greaterThan(left('YOU')));
  });

  testWidgets("a cashier is not led to another's correction", (tester) async {
    final id = await real(tester, () async {
      final id = await sent();
      final next = await correct(id);
      await accepted(id, next);
      await setRow(next, {'created_by': _other});
      return id;
    });
    await show(tester, 'cashier');
    await showCancelled(tester);
    await openDetails(tester, id);
    expect(sheetText('عُدّلت'), findsOneWidget);
    expect(sheetText('عرض البديل'), findsNothing);
  });

  testWidgets('a refused photo on a correction not sent yet can only be '
      'removed until it is sent', (tester) async {
    final next = await real(tester, () async {
      final id = await sent({
        'has_receipt': 1,
        'receipt_path': photo,
        'receipt_state': 'refused',
        'receipt_error': 'امتلأت مساحة التخزين في خطة المتجر.',
      });
      return correct(id);
    });
    await show(tester, 'owner');
    await openDetails(tester, next);
    expect(sheetText('إزالة الصورة'), findsOneWidget);
    expect(sheetText('إعادة المحاولة'), findsNothing);
    expect(sheetText('يمكن إعادة رفع الصورة بعد إرسال التعديل.'), findsOne);
  });

  testWidgets('a photo kept through a correction is not shown as changed', (
    tester,
  ) async {
    final next = await real(tester, () async {
      // Still waiting when corrected; uploaded to the replacement afterwards.
      final id = await sent({'has_receipt': 1, 'receipt_state': 'pending'});
      final next = await correct(id);
      await accepted(id, next);
      await setRow(id, {'receipt_state': 'none'});
      await setRow(next, {
        'has_receipt': 1,
        'receipt_file_id': 'file-1',
        'receipt_state': 'uploaded',
        'receipt_path': photo,
      });
      return next;
    });
    await show(tester, 'owner');
    await openDetails(tester, next);
    expect(inSheet(find.textContaining('←')), findsOneWidget);
    expect(sheetText('الصورة'), findsNothing);
  });

  testWidgets('a sent entry without a photo offers «إضافة صورة الفاتورة» to '
      'its recorder', (tester) async {
    final (mine, theirs, unsent, has) = await real(
      tester,
      () async => (
        await sent(),
        await sent({'created_by': _other}),
        await add(),
        await sent({'has_receipt': 1}),
      ),
    );
    await show(tester, 'owner');
    for (final (id, offered) in [
      (mine, true),
      (theirs, true),
      (unsent, false),
      // Promised and never arrived: the recorder's device may be gone.
      (has, true),
    ]) {
      await openDetails(tester, id);
      expect(
        sheetText('إضافة صورة الفاتورة'),
        offered ? findsOneWidget : findsNothing,
        reason: id,
      );
      expect(sheetText(notArrived), id == has ? findsOneWidget : findsNothing);
      if (id == has) expect(sheetText('بانتظار الرفع'), findsNothing);
      await close(tester);
    }
    await show(tester, 'cashier');
    await openDetails(tester, mine);
    expect(sheetText('إضافة صورة الفاتورة'), findsOneWidget);
    await close(tester);
    await openDetails(tester, has);
    expect(sheetText(notArrived), findsOneWidget);
    expect(sheetText('إضافة صورة الفاتورة'), findsOneWidget);
  });

  testWidgets('a photo that never arrived can be added again', (tester) async {
    final id = await real(tester, () => sent({'has_receipt': 1}));
    await show(tester, 'cashier');
    await openDetails(tester, id);
    expect(sheetText(notArrived), findsOneWidget);
    await choosePhoto(tester);
    await settleUntil(
      tester,
      () => find.byKey(thumbnail).evaluate().isNotEmpty,
    );
    expect((await row(tester, id))['receipt_state'], 'pending');
    expect(storedPhotos().length, 1);
    expect(sheetText(notArrived), findsNothing);
    expect(sheetText('بانتظار الرفع'), findsOneWidget);
  });

  testWidgets('a photo failure is told after the details are closed', (
    tester,
  ) async {
    final id = await real(tester, sent);
    await show(tester, 'owner');
    await openDetails(tester, id);
    await real(tester, () => setRow(id, {'voided': 1}));
    tester
        .widget<AttachmentPickerWidget>(find.byType(AttachmentPickerWidget))
        .onFileSelected(File(photo));
    // Closed while the photo is still being saved.
    await tester.tap(sheetText('إغلاق'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(FormSheet), findsNothing);
    const message = 'دورك في المتجر لا يسمح بإضافة صورة لهذه العملية.';
    expect(find.text(message), findsNothing);
    await settleUntil(tester, () => find.text(message).evaluate().isNotEmpty);
    expect(find.text(message), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('the details of an entry that is gone close', (tester) async {
    final id = await real(tester, add);
    await show(tester, 'owner');
    await openDetails(tester, id);
    await real(tester, () async {
      await (await AppDatabase.instance.database).delete(
        StoreCashRepository.table,
        where: 'request_id=?',
        whereArgs: [id],
      );
    });
    StoreCashRepository.changes.value++;
    await settle(tester);
    expect(find.byType(FormSheet), findsNothing);
    // Only the sheet: the page stays.
    expect(find.byType(StoreCashView), findsOneWidget);
  });

  testWidgets('a refused correction does not call itself a replacement', (
    tester,
  ) async {
    Future<(String, String)> refused() async {
      final id = await sent();
      final next = await correct(id);
      await setRow(next, {'status': 'refused', 'error': 'سبب الرفض'});
      await setRow(id, {'amend_pending': 0});
      return (id, next);
    }

    final (standing, gone) = await real(tester, () async {
      final (_, standing) = await refused();
      final (cancelled, gone) = await refused();
      await setRow(cancelled, {'voided': 1});
      return (standing, gone);
    });
    await show(tester, 'owner');
    await openDetails(tester, standing);
    expect(
      sheetText('تعديل لم يُقبل؛ العملية الأصلية ما زالت سارية.'),
      findsOneWidget,
    );
    expect(sheetText('بديل عن عملية معدَّلة'), findsNothing);
    await tester.tapAt(const Offset(10, 10));
    await settle(tester);
    // Cancelled or corrected elsewhere: the original does not stand.
    await openDetails(tester, gone);
    expect(sheetText('تعديل لم يُقبل.'), findsOneWidget);
    expect(inSheet(find.textContaining('ما زالت سارية')), findsNothing);
    expect(sheetText('بديل عن عملية معدَّلة'), findsNothing);
  });

  testWidgets('only an entry that is gone is struck out', (tester) async {
    final refused = await real(
      tester,
      () => add(extra: {'status': 'refused', 'error': 'سبب الرفض'}),
    );
    final cancelled = await real(tester, () async {
      final id = await sent();
      await setRow(id, {'voided': 1});
      return id;
    });
    await show(tester, 'owner');
    await showCancelled(tester);
    for (final (id, decoration) in [
      (refused, null),
      (cancelled, TextDecoration.lineThrough),
    ]) {
      await press(tester, find.byKey(ValueKey(id)));
      final amount = tester.widget<Text>(
        inSheet(find.textContaining('ر.ي')).first,
      );
      expect(amount.style!.decoration, decoration);
      await tester.tapAt(const Offset(10, 10));
      await settle(tester);
    }
  });

  testWidgets('the actions fit a narrow screen with large text', (
    tester,
  ) async {
    final page = find
        .descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        )
        .first;
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final cases = await real(
      tester,
      () async => [
        (await sent(), ['إلغاء العملية', 'تعديل', 'إغلاق']),
        (await add(), ['تعديل', 'حذف', 'إغلاق']),
        (
          await add(extra: {'status': 'refused', 'error': 'سبب الرفض'}),
          ['إعادة الإرسال', 'تعديل', 'حذف'],
        ),
        (await add(extra: {'dispatched': 1}), ['إلغاء العملية', 'إغلاق']),
      ],
    );
    await show(tester, 'owner', width: 320, height: 900);
    for (final (id, labels) in cases) {
      await tester.scrollUntilVisible(
        find.byKey(ValueKey(id)),
        120,
        scrollable: page,
      );
      await openDetails(tester, id);
      for (final label in labels) {
        final paragraph = tester.renderObject<RenderParagraph>(
          sheetText(label),
        );
        final lines = {
          for (final box in paragraph.getBoxesForSelection(
            TextSelection(baseOffset: 0, extentOffset: label.length),
          ))
            box.top,
        };
        expect(lines.length, 1, reason: label);
      }
      expect(tester.takeException(), isNull, reason: '$labels');
      await tester.tapAt(const Offset(10, 10));
      await settle(tester);
      tester.state<ScrollableState>(page).position.jumpTo(0);
      await tester.pump();
    }
  });

  testWidgets('a photo added from the details is kept by the app', (
    tester,
  ) async {
    final id = await real(tester, sent);
    await show(tester, 'cashier');
    await openDetails(tester, id);
    await choosePhoto(tester);
    await settleUntil(
      tester,
      () => find.byKey(thumbnail).evaluate().isNotEmpty,
    );
    final saved = await row(tester, id);
    expect(saved['receipt_state'], 'pending');
    expect(saved['receipt_path'], isNot(photo));
    // One copy of the app's, not two.
    expect(storedPhotos().length, 1);
    expect(sheetText('بانتظار الرفع'), findsOneWidget);
    expect(sheetText('إضافة صورة الفاتورة'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a photo the entry no longer takes is refused with a reason', (
    tester,
  ) async {
    final id = await real(tester, sent);
    await show(tester, 'owner');
    await openDetails(tester, id);
    await real(tester, () => setRow(id, {'voided': 1}));
    await choosePhoto(tester);
    const message = 'دورك في المتجر لا يسمح بإضافة صورة لهذه العملية.';
    await settleUntil(tester, () => find.text(message).evaluate().isNotEmpty);
    expect(find.text(message), findsOneWidget);
    expect(storedPhotos(), isEmpty);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a refused photo shows why, with «إعادة المحاولة» and '
      '«إزالة الصورة»', (tester) async {
    Future<String> refused() => sent({
      'has_receipt': 1,
      'receipt_path': photo,
      'receipt_state': 'refused',
      'receipt_error': 'امتلأت مساحة التخزين في خطة المتجر.',
    });
    final (retried, removed) = await real(
      tester,
      () async => (await refused(), await refused()),
    );
    await show(tester, 'cashier');
    await openDetails(tester, retried);
    expect(sheetText('امتلأت مساحة التخزين في خطة المتجر.'), findsOneWidget);
    expect(sheetText('إزالة الصورة'), findsOneWidget);
    expect(sheetText('إضافة صورة الفاتورة'), findsNothing);
    expect(shownPhoto(tester), photo);
    await press(tester, sheetText('إعادة المحاولة'));
    expect((await row(tester, retried))['receipt_state'], 'pending');
    expect(sheetText('بانتظار الرفع'), findsOneWidget);
    expect(sheetText('إعادة المحاولة'), findsNothing);
    await close(tester);

    await openDetails(tester, removed);
    await press(tester, sheetText('إزالة الصورة'));
    expect((await row(tester, removed))['has_receipt'], 0);
    expect(find.byKey(thumbnail), findsNothing);
    expect(sheetText('إضافة صورة الفاتورة'), findsOneWidget);
  });

  testWidgets("a refused photo beside the server's offers only removal", (
    tester,
  ) async {
    const why = 'لهذه العملية صورة مرفوعة من قبل.';
    final id = await real(
      tester,
      () => sent({
        'has_receipt': 1,
        'receipt_file_id': 'file-1',
        'receipt_path': photo,
        'receipt_server_path': serverPhoto,
        'receipt_state': 'refused',
        'receipt_error': why,
      }),
    );
    await show(tester, 'owner');
    await openDetails(tester, id);
    await settleUntil(
      tester,
      () => find.byKey(thumbnail).evaluate().isNotEmpty,
    );
    expect(shownPhoto(tester), serverPhoto);
    expect(sheetText(why), findsOneWidget);
    expect(sheetText('إعادة المحاولة'), findsNothing);
    await press(tester, sheetText('إزالة الصورة'));
    expect((await row(tester, id))['receipt_state'], 'uploaded');
    expect(sheetText(why), findsNothing);
    expect(sheetText('إزالة الصورة'), findsNothing);
  });

  testWidgets('an uploaded photo opens full screen', (tester) async {
    // As a read from another device leaves it: a file, and no state.
    final id = await real(
      tester,
      () => sent({
        'has_receipt': 1,
        'receipt_file_id': 'file-1',
        'receipt_path': photo,
      }),
    );
    await show(tester, 'owner');
    await openDetails(tester, id);
    await settleUntil(
      tester,
      () => find.byKey(thumbnail).evaluate().isNotEmpty,
    );
    expect(sheetText('بانتظار الرفع'), findsNothing);
    expect(sheetText('إضافة صورة الفاتورة'), findsNothing);
    expect(sheetText('إزالة الصورة'), findsNothing);
    await press(tester, find.byKey(thumbnail));
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await press(tester, find.byIcon(Icons.close_rounded));
    expect(find.byType(InteractiveViewer), findsNothing);
  });

  testWidgets('a photo that cannot be loaded says so and can be loaded again', (
    tester,
  ) async {
    final id = await real(
      tester,
      () => sent({'has_receipt': 1, 'receipt_file_id': 'file-1'}),
    );
    await show(tester, 'owner');
    await openDetails(tester, id);
    const failure = 'تعذر تحميل الصورة. اتصل بالإنترنت ثم أعد المحاولة.';
    await settleUntil(tester, () => find.text(failure).evaluate().isNotEmpty);
    expect(sheetText(failure), findsOneWidget);
    expect(find.byKey(thumbnail), findsNothing);
    await real(tester, () => setRow(id, {'receipt_path': photo}));
    await press(tester, sheetText('إعادة التحميل'));
    await settleUntil(
      tester,
      () => find.byKey(thumbnail).evaluate().isNotEmpty,
    );
    expect(find.byKey(thumbnail), findsOneWidget);
    expect(sheetText(failure), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an accepted edit says «عُدّلت العملية.», whatever its photo', (
    tester,
  ) async {
    offline = false;
    final id = await real(
      tester,
      () => sent({
        'has_receipt': 1,
        'receipt_path': photo,
        'receipt_state': 'pending',
      }),
    );
    await show(tester, 'owner');
    await openDetails(tester, id);
    await tester.tap(sheetText('تعديل'));
    await settle(tester);
    expect(find.byType(CashEntrySheet), findsOneWidget);
    await saveAmount(tester, 'عُدّلت العملية.');
    expect(find.text('عُدّلت العملية.'), findsOneWidget);
    // The photo is still being tried, and nothing waits for it.
    await settleUntil(
      tester,
      () => calls.contains('POST signed-document-upload'),
    );
    await settle(tester);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a refused edit is reported on the replacement, and the server '
      'is read again', (tester) async {
    offline = false;
    final id = await real(tester, sent);
    await show(tester, 'owner');
    await openDetails(tester, id);
    await tester.tap(sheetText('تعديل'));
    await settle(tester);
    refusal = ('22023', 'Accounting period is closed');
    calls.clear();
    // The original carries no error: only the returned id does.
    await saveAmount(tester, 'أُقفلت الفترة');
    expect(find.textContaining('لم يقبل الخادم العملية'), findsOneWidget);
    await settle(tester);
    expect(calls, contains('GET store_cash_entries'));
    expect(
      calls.lastIndexOf('GET store_cash_entries'),
      greaterThan(calls.indexOf('POST amend_store_cash_entry')),
    );
    await tester.pump(const Duration(seconds: 10));
  });

  Future<void> askToCancel(WidgetTester tester, String id) async {
    await openDetails(tester, id);
    await tester.tap(sheetText('إلغاء العملية'));
    await settle(tester);
  }

  Future<void> confirmCancel(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(FilledButton, 'إلغاء العملية'));
    await settle(tester);
  }

  testWidgets('a refused cancellation reads the server again', (tester) async {
    offline = false;
    final id = await real(tester, sent);
    await show(tester, 'owner');
    refusal = ('22023', 'Accounting period is closed');
    await askToCancel(tester, id);
    calls.clear();
    await confirmCancel(tester);
    await settleUntil(
      tester,
      () => find.textContaining('أُقفلت الفترة').evaluate().isNotEmpty,
    );
    await settle(tester);
    expect(
      calls.lastIndexOf('GET store_cash_entries'),
      greaterThan(calls.indexOf('POST void_store_cash_entry')),
    );
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a cancellation that did not happen is not announced', (
    tester,
  ) async {
    offline = false;
    final id = await real(tester, sent);
    await show(tester, 'owner');
    await askToCancel(tester, id);
    // Corrected meanwhile.
    await real(tester, () => setRow(id, {'amended': 1, 'voided': 1}));
    await confirmCancel(tester);
    expect(find.textContaining('أُلغيت العملية'), findsNothing);
    expect(
      find.text('لم تُلغَ العملية؛ تغيّرت حالتها. راجعها من القائمة.'),
      findsOneWidget,
    );
    expect(find.text('عُدّلت'), findsOneWidget);
    expect((await row(tester, id))['void_pending'], 0);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets(
    'a cancellation that did not happen leads to the entry in its own '
    'month and currency',
    (tester) async {
      offline = false;
      final other = await real(tester, sent);
      final id = await real(
        tester,
        () => add(
          extra: {
            'dispatched': 1,
            'entry_date': cashDate(lastMonth),
            'currency_code': 'SAR',
          },
        ),
      );
      // Listed only as one that waits from another month and currency.
      offline = true;
      await show(tester, 'owner');
      await press(tester, find.text('الدخل'));
      await askToCancel(tester, id);
      await real(
        tester,
        () => setRow(id, {'status': 'synced', 'amended': 1, 'voided': 1}),
      );
      await confirmCancel(tester);
      expect(find.textContaining('راجعها من القائمة'), findsOneWidget);
      expect(find.text('تحتاج انتباهك من فترات أخرى'), findsNothing);
      expect(
        find.text(DateFormat('MMMM yyyy', 'ar').format(lastMonth)),
        findsOneWidget,
      );
      expect(find.byKey(ValueKey(id)), findsOneWidget);
      expect(find.text('عُدّلت'), findsOneWidget);
      expect(find.byKey(ValueKey(other)), findsNothing);
      await tester.pump(const Duration(seconds: 10));
    },
  );

  testWidgets('the reason for cancelling stops where the server cuts it', (
    tester,
  ) async {
    final id = await real(tester, sent);
    await show(tester, 'owner');
    await askToCancel(tester, id);
    final reason = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(reason, 'مَ' * 200);
    await tester.pump();
    expect(find.text('300/300'), findsOneWidget);
    await confirmCancel(tester);
    expect((await row(tester, id))['void_reason'], 'مَ' * 150);
    await tester.pump(const Duration(seconds: 10));
  });
}
