import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/finance/money.dart';
import 'package:muthbat/features/merchant/presentation/widgets/attachment_picker_widget.dart';
import 'package:muthbat/features/store_cash/data/store_cash_entry.dart';
import 'package:muthbat/features/store_cash/data/store_cash_repository.dart';
import 'package:muthbat/features/store_cash/presentation/cash_entry_sheet.dart';
import 'package:muthbat/shared/widgets/home_components.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/database_answer.dart';

const _user = 'c6700000-0000-0000-0000-000000000002';
const _biz = 'c6700000-0000-0000-0000-0000000000b2';

/// A picture of one dot, so a thumbnail can be decoded.
final _dot = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhg'
  'GAWjR9awAAAABJRU5ErkJggg==',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late StoreCashRepository repository;
  late Directory folder;
  late String photo;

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
    folder = await Directory.systemTemp.createTemp('store-cash-form-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
    photo = (File('${folder.path}/a.png')..writeAsBytesSync(_dot)).path;
  });

  setUp(() async {
    // Nothing here sends: the form only writes on the device.
    repository = StoreCashRepository(
      client: SupabaseClient(
        'http://localhost:54321',
        'test-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
      ),
    );
    await AppDatabase.instance.bindAccount(_user);
    final db = await AppDatabase.instance.database;
    await StoreCashRepository.createTable(db);
    await db.delete(StoreCashRepository.table);
    final stored = Directory('${folder.path}/muthbat_attachments');
    if (await stored.exists()) await stored.delete(recursive: true);
  });

  /// The photos the app keeps of its own.
  List<File> storedPhotos() {
    final stored = Directory('${folder.path}/muthbat_attachments');
    return stored.existsSync()
        ? stored.listSync(recursive: true).whereType<File>().toList()
        : [];
  }

  /// Separators differ between the two on Windows.
  String nameOf(String path) => File(path).uri.pathSegments.last;

  Future<String> add({
    String payee = '',
    CashEntryKind kind = CashEntryKind.expense,
    DateTime? date,
    String? receiptPath,
  }) => repository.add(
    _user,
    businessId: _biz,
    kind: kind,
    category: kind == CashEntryKind.expense ? 'rent' : 'sales',
    amount: Money.fromText('1500'),
    currency: 'YER',
    paymentMethod: 'bank_transfer',
    date: date ?? DateTime(2026, 12, 20),
    note: 'إيجار المحل',
    payee: payee,
    receiptPath: receiptPath,
  );

  Future<void> setRow(String id, Map<String, Object?> values) async =>
      (await AppDatabase.instance.database).update(
        StoreCashRepository.table,
        values,
        where: 'request_id=?',
        whereArgs: [id],
      );

  Future<List<Map<String, Object?>>> rows() async =>
      (await AppDatabase.instance.database).query(StoreCashRepository.table);

  /// An entry the server has.
  Future<StoreCashEntry> sent({
    String payee = '',
    DateTime? date,
    Map<String, Object?> extra = const {},
  }) async {
    final id = await add(payee: payee, date: date);
    await setRow(id, {
      'status': 'synced',
      'dispatched': 1,
      'server_id': 'srv-$id',
      ...extra,
    });
    return (await repository.find(_user, id))!;
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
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

  /// What the sheet was closed with.
  late bool closed;
  String? result;

  Future<void> open(
    WidgetTester tester, {
    StoreCashEntry? editing,
    CashEntryKind kind = CashEntryKind.expense,
    String role = 'owner',
  }) async {
    closed = false;
    result = null;
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        builder: (_, child) =>
            Directionality(textDirection: TextDirection.rtl, child: child!),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showModalBottomSheet<String>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => CashEntrySheet(
                    repository: repository,
                    owner: _user,
                    businessId: _biz,
                    role: role,
                    currencies: const ['YER'],
                    initialKind: kind,
                    editing: editing,
                  ),
                );
                closed = true;
              },
              child: const Text('افتح'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('افتح'));
    await settle(tester);
  }

  Finder field(String key) => find.byKey(Key('cash-entry-$key'));

  String typed(WidgetTester tester, String key) =>
      tester.widget<TextField>(field(key)).controller!.text;

  Future<void> save(WidgetTester tester, [bool Function()? done]) async {
    await tester.tap(find.text('حفظ'));
    await settleUntil(tester, done ?? () => closed);
    await settle(tester);
  }

  Future<void> choosePhoto(WidgetTester tester, String path) async {
    tester
        .widget<AttachmentPickerWidget>(find.byType(AttachmentPickerWidget))
        .onFileSelected(File(path));
    await tester.pump();
  }

  Future<void> removeOldPhoto(WidgetTester tester) async {
    final button = find.byTooltip('حذف المرفق');
    await tester.ensureVisible(button);
    await tester.pump();
    await tester.tap(button);
    await tester.pump();
  }

  Future<T> real<T>(WidgetTester tester, Future<T> Function() work) async =>
      (await tester.runAsync(work)) as T;

  testWidgets('the form takes a payee and suggests earlier ones', (
    tester,
  ) async {
    await real(tester, () async {
      await add(payee: 'مؤسسة الكهرباء');
      await add(payee: 'سالم');
      await add(payee: 'زبون', kind: CashEntryKind.income);
    });
    await open(tester);
    expect(find.text('المستفيد (اختياري)'), findsOneWidget);
    expect(tester.widget<TextField>(field('payee')).maxLength, 80);
    expect(find.widgetWithText(ActionChip, 'سالم'), findsOneWidget);
    expect(find.widgetWithText(ActionChip, 'مؤسسة الكهرباء'), findsOneWidget);
    expect(find.widgetWithText(ActionChip, 'زبون'), findsNothing);

    await tester.ensureVisible(field('payee'));
    await tester.enterText(field('payee'), 'مؤ');
    await settle(tester);
    expect(find.widgetWithText(ActionChip, 'سالم'), findsNothing);
    final chip = find.widgetWithText(ActionChip, 'مؤسسة الكهرباء');
    await tester.ensureVisible(chip);
    await tester.pump();
    await tester.tap(chip);
    await settle(tester);
    expect(typed(tester, 'payee'), 'مؤسسة الكهرباء');
    expect(find.byType(ActionChip), findsNothing);

    await tester.enterText(field('amount'), '20');
    await save(tester);
    final saved = await real(tester, () => repository.find(_user, result!));
    expect(saved!.payee, 'مؤسسة الكهرباء');
    expect(tester.takeException(), isNull);
  });

  testWidgets('income asks «من (اختياري)» instead of «المستفيد (اختياري)»', (
    tester,
  ) async {
    await open(tester);
    expect(find.text('من (اختياري)'), findsNothing);
    await tester.tap(find.text('دخل نقدي'));
    await settle(tester);
    expect(find.text('من (اختياري)'), findsOneWidget);
    expect(find.text('المستفيد (اختياري)'), findsNothing);
    expect(find.text('سبب التعديل (اختياري)'), findsNothing);
    expect(find.text('صورة الفاتورة (اختياري)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('editing opens filled, hides the kind switch and asks for a '
      'reason', (tester) async {
    final entry = await real(tester, () => sent(payee: 'المؤجر'));
    await open(tester, editing: entry);
    expect(find.text('تعديل مصروف'), findsOneWidget);
    expect(find.byType(SegmentedPills<CashEntryKind>), findsNothing);
    expect(typed(tester, 'amount'), '1500');
    expect(typed(tester, 'payee'), 'المؤجر');
    expect(typed(tester, 'note'), 'إيجار المحل');
    expect(typed(tester, 'reason'), '');
    expect(find.text('سبب التعديل (اختياري)'), findsOneWidget);
    expect(tester.widget<TextField>(field('reason')).maxLength, 300);
    expect(find.text('2026/12/20'), findsOneWidget);

    await tester.enterText(field('amount'), '1600');
    await tester.ensureVisible(field('reason'));
    await tester.enterText(field('reason'), 'خطأ في المبلغ');
    await save(tester);
    expect(result, isNot(entry.requestId));
    final next = (await real(tester, () => repository.find(_user, result!)))!;
    expect(next.replacesRequestId, entry.requestId);
    expect(next.amountMinor, Money.fromText('1600').minorUnits);
    expect(next.category, 'rent');
    expect(next.paymentMethod, 'bank_transfer');
    expect(next.payee, 'المؤجر');
    expect(next.amendReason, 'خطأ في المبلغ');
    expect(cashDate(next.date), '2026-12-20');
  });

  testWidgets('saving an edit with nothing changed closes without a new row', (
    tester,
  ) async {
    final entry = await real(tester, () => sent(payee: 'المؤجر'));
    await open(tester, editing: entry);
    // A reason alone changes nothing.
    await tester.ensureVisible(field('reason'));
    await tester.enterText(field('reason'), 'بلا تغيير');
    await save(tester);
    expect(result, isNull);
    final all = await real(tester, rows);
    expect(all.single['amend_pending'], 0);
  });

  testWidgets('removing the photo while editing sends ReceiptChange.none', (
    tester,
  ) async {
    // Its file is on the server only.
    final entry = await real(
      tester,
      () => sent(
        extra: {
          'has_receipt': 1,
          'receipt_file_id': 'file-1',
          'receipt_state': 'uploaded',
        },
      ),
    );
    await open(tester, editing: entry);
    expect(find.text('توجد صورة مرفقة'), findsOneWidget);
    expect(find.byType(AttachmentPickerWidget), findsNothing);
    await removeOldPhoto(tester);
    expect(find.text('توجد صورة مرفقة'), findsNothing);
    expect(find.byType(AttachmentPickerWidget), findsOneWidget);
    await save(tester);
    final all = await real(tester, rows);
    final next = all.singleWhere((r) => r['request_id'] == result);
    expect(next['receipt_change'], ReceiptChange.none.name);
    expect(next['has_receipt'], 0);
  });

  testWidgets('a chosen photo is saved as a copy of the app', (tester) async {
    await open(tester);
    await choosePhoto(tester, photo);
    // Nothing is copied before saving, so closing leaves nothing behind.
    await settle(tester);
    expect(storedPhotos(), isEmpty);
    await tester.enterText(field('amount'), '20');
    await save(tester);
    final saved = (await real(tester, () => repository.find(_user, result!)))!;
    expect(saved.receiptPath, isNot(photo));
    expect(saved.receiptState, ReceiptState.pending);
    expect(nameOf(storedPhotos().single.path), nameOf(saved.receiptPath!));
  });

  testWidgets('a new photo while editing replaces the one shown', (
    tester,
  ) async {
    final entry = await real(
      tester,
      () => sent(
        extra: {
          'has_receipt': 1,
          'receipt_path': photo,
          'receipt_state': 'uploaded',
        },
      ),
    );
    await open(tester, editing: entry);
    expect(find.byKey(const Key('cash-entry-old-photo')), findsOneWidget);
    await removeOldPhoto(tester);
    await choosePhoto(tester, photo);
    await save(tester);
    final all = await real(tester, rows);
    final next = all.singleWhere((r) => r['request_id'] == result);
    expect(next['receipt_change'], ReceiptChange.replace.name);
    expect(
      nameOf(next['receipt_path']! as String),
      nameOf(storedPhotos().single.path),
    );
  });

  testWidgets('a refused edit says why and keeps no photo', (tester) async {
    final entry = await real(tester, sent);
    await open(tester, editing: entry, role: 'cashier');
    await choosePhoto(tester, photo);
    await tester.enterText(field('amount'), '20');
    const message = 'دورك في المتجر لا يسمح بتعديل هذه العملية.';
    await save(tester, () => find.text(message).evaluate().isNotEmpty);
    expect(find.text(message), findsOneWidget);
    await settleUntil(tester, () => storedPhotos().isEmpty);
    expect(storedPhotos(), isEmpty);
    expect(closed, isFalse);
  });

  testWidgets('an entry being corrected already cannot be edited', (
    tester,
  ) async {
    final entry = await real(tester, sent);
    await real(tester, () => setRow(entry.requestId, {'amend_pending': 1}));
    await open(tester, editing: entry);
    await tester.enterText(field('amount'), '20');
    const message =
        'لا يمكن تعديل هذه العملية الآن. انتظر اكتمال رفعها ثم أعد المحاولة.';
    await save(tester, () => find.text(message).evaluate().isNotEmpty);
    expect(find.text(message), findsOneWidget);
    expect(closed, isFalse);
  });

  testWidgets('an entry older than the date picker opens with its date', (
    tester,
  ) async {
    final entry = await real(tester, () => sent(date: DateTime(2020, 3, 5)));
    await open(tester, editing: entry);
    await tester.ensureVisible(find.text('2020/03/05'));
    await tester.pump();
    await tester.tap(find.text('2020/03/05'));
    await settle(tester);
    expect(find.byType(DatePickerDialog), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('editing an unsent correction keeps its reason', (tester) async {
    final entry = await real(tester, () async {
      final original = await sent();
      final id = await repository.amend(
        _user,
        original.requestId,
        role: 'owner',
        category: 'goods',
        amount: Money.fromText('10'),
        currency: 'YER',
        paymentMethod: 'cash',
        date: DateTime(2026, 12, 20),
        reason: 'السبب الأول',
      );
      return (await repository.find(_user, id))!;
    });
    await open(tester, editing: entry);
    expect(typed(tester, 'reason'), 'السبب الأول');
  });
}
