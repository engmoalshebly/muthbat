import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:muthbat/app/theme/app_colors.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/finance/currency_info.dart';
import 'package:muthbat/core/finance/money.dart';
import 'package:muthbat/core/services/network_status.dart';
import 'package:muthbat/features/store_cash/data/store_cash_entry.dart';
import 'package:muthbat/features/store_cash/data/store_cash_repository.dart';
import 'package:muthbat/features/store_cash/presentation/store_cash_overview.dart';
import 'package:muthbat/features/store_cash/presentation/store_cash_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/database_answer.dart';

const _user = 'c7000000-0000-0000-0000-000000000001';
const _other = 'c7000000-0000-0000-0000-000000000002';
const _biz = 'c7000000-0000-0000-0000-0000000000b1';

/// The page: the month's summary, search, filters and day totals.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late StoreCashRepository repository;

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
    final folder = await Directory.systemTemp.createTemp('store-cash-list-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
  });

  setUp(() async {
    NetworkStatus.debugOnline = () async => false;
    final client = SupabaseClient(
      'http://localhost:54321',
      'test-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient(
        (http.Request _) async => throw const SocketException('offline'),
      ),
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
  });

  tearDown(() => NetworkStatus.debugOnline = null);

  final today = DateUtils.dateOnly(DateTime.now());

  // The page opens on this month; what is tested sits in the one before, so
  // that no day of the calendar changes the result.
  final month = DateTime(today.year, today.month - 1);
  final before = DateTime(today.year, today.month - 2);
  late final beforeName = DateFormat('MMMM', 'ar').format(before);
  DateTime day(int d, [DateTime? of]) =>
      DateTime((of ?? month).year, (of ?? month).month, d);

  String money(String amount, [String currency = 'YER']) =>
      formatMoneyAmount(Money.fromText(amount).toDouble(), currency);
  String percent(String arrow, String value) =>
      '$arrow \u2066$value\u2069 عن $beforeName';

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() => databaseAnswer(20));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> setRow(String id, Map<String, Object?> values) async =>
      (await AppDatabase.instance.database).update(
        StoreCashRepository.table,
        values,
        where: 'request_id=?',
        whereArgs: [id],
      );

  /// An entry the server has, unless [extra] says otherwise.
  Future<String> add(
    WidgetTester tester,
    String amount, {
    String category = 'rent',
    CashEntryKind kind = CashEntryKind.expense,
    DateTime? date,
    String payee = '',
    String note = '',
    String method = 'cash',
    String currency = 'YER',
    Map<String, Object?> extra = const {},
  }) async => (await tester.runAsync(() async {
    final id = await repository.add(
      _user,
      businessId: _biz,
      kind: kind,
      category: category,
      amount: Money.fromText(amount),
      currency: currency,
      paymentMethod: method,
      date: date ?? day(10),
      payee: payee,
      note: note,
    );
    await setRow(id, {'status': 'synced', 'dispatched': 1, ...extra});
    return id;
  }))!;

  Future<void> press(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pump();
    await tester.tap(finder);
    await settle(tester);
  }

  Future<void> show(
    WidgetTester tester, {
    String role = 'owner',
    double width = 390,
    double height = 1600,
    double textScale = 1,
    List<String> currencies = const ['YER'],
    bool previousMonth = true,
  }) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: child!,
          ),
        ),
        home: StoreCashView(
          repository: repository,
          owner: _user,
          businessId: _biz,
          role: role,
          currencies: currencies,
        ),
      ),
    );
    await settle(tester);
    if (previousMonth) await press(tester, find.byTooltip('الشهر السابق'));
  }

  Finder row(String id) => find.byKey(ValueKey(id));
  Finder within(String key, Finder finder) =>
      find.descendant(of: find.byKey(Key(key)), matching: finder);
  Finder categoryRow(String code) => find.byKey(Key('cash-category-$code'));

  Future<void> type(WidgetTester tester, String text) async {
    await tester.enterText(find.byKey(const Key('cash-search')), text);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
  }

  /// Taps [item] in the filter sheet and closes it.
  Future<void> choose(WidgetTester tester, String item) async {
    await press(tester, find.byKey(const Key('cash-filters-open')));
    await press(
      tester,
      find.descendant(
        of: find.byType(CashFilterSheet),
        matching: find.text(item),
      ),
    );
    await press(tester, find.text('عرض النتائج'));
    expect(find.byType(CashFilterSheet), findsNothing);
  }

  int? badge(WidgetTester tester) {
    final badge = tester.widget<Badge>(find.byType(Badge));
    return badge.isLabelVisible
        ? int.parse((badge.label! as Text).data!)
        : null;
  }

  testWidgets('the month shows its change against the month before', (
    tester,
  ) async {
    await add(tester, '1000', date: day(5, before));
    await add(
      tester,
      '2000',
      kind: CashEntryKind.income,
      category: 'sales',
      date: day(5, before),
    );
    await add(tester, '1120');
    await add(tester, '1900', kind: CashEntryKind.income, category: 'sales');
    await show(tester);
    final rise = within(
      'cash-summary-expenses',
      find.text(percent('▲', '12%')),
    );
    expect(rise, findsOneWidget);
    // Red is kept for what went wrong; on the green card all is white.
    expect(tester.widget<Text>(rise).style!.color, AppColors.onSummary);
    expect(
      within('cash-summary-income', find.text(percent('▼', '5%'))),
      findsOneWidget,
    );
  });

  testWidgets('a rise in income is told, and one above 999% is capped', (
    tester,
  ) async {
    await add(tester, '10', date: day(5, before));
    await add(
      tester,
      '10',
      kind: CashEntryKind.income,
      category: 'sales',
      date: day(5, before),
    );
    await add(tester, '1000');
    await add(tester, '20', kind: CashEntryKind.income, category: 'sales');
    await show(tester);
    expect(find.text(percent('▲', '+999%')), findsOneWidget);
    expect(
      within('cash-summary-income', find.text(percent('▲', '100%'))),
      findsOneWidget,
    );
  });

  testWidgets('an unchanged total is told without an arrow', (tester) async {
    await add(tester, '100', date: day(5, before));
    await add(tester, '100');
    await show(tester);
    final same = find.text('\u20660%\u2069 عن $beforeName');
    expect(same, findsOneWidget);
    expect(find.textContaining('▲'), findsNothing);
    expect(find.textContaining('▼'), findsNothing);
  });

  testWidgets('no comparison is shown when the month before is empty', (
    tester,
  ) async {
    await add(tester, '100');
    await show(tester);
    expect(find.textContaining('عن $beforeName'), findsNothing);
  });

  testWidgets('searching narrows the list and says when nothing matches', (
    tester,
  ) async {
    final rent = await add(tester, '15000', payee: 'المؤجر');
    final power = await add(tester, '200', category: 'utilities');
    await show(tester);
    await type(tester, '١٥,٠٠٠');
    expect(row(rent), findsOneWidget);
    expect(row(power), findsNothing);
    // The whole month's summary makes room for the results.
    expect(find.byKey(const Key('cash-summary-expenses')), findsNothing);
    expect(categoryRow('utilities'), findsNothing);
    await type(tester, 'زززز');
    expect(find.text('لا توجد عمليات مطابقة'), findsOneWidget);
    await press(tester, find.text('مسح البحث'));
    expect(row(rent), findsOneWidget);
    expect(row(power), findsOneWidget);
    expect(
      within('cash-summary-expenses', find.text(money('15200'))),
      findsOneWidget,
    );
    expect(categoryRow('utilities'), findsOneWidget);
    expect(find.text('لا توجد عمليات مطابقة'), findsNothing);
  });

  testWidgets('results show above the keyboard while searching', (
    tester,
  ) async {
    for (final category in ['rent', 'goods', 'maintenance', 'fees']) {
      await add(tester, '100', category: category);
    }
    final found = await add(tester, '40', payee: 'Ali', date: day(1));
    await show(tester, width: 411, height: 914);
    expect(find.byKey(const Key('cash-summary-expenses')), findsOneWidget);
    expect(find.byType(FloatingActionButton), findsOneWidget);

    await tester.tap(find.byKey(const Key('cash-search')));
    tester.view.viewInsets = const FakeViewPadding(bottom: 336);
    await type(tester, 'Ali');
    await settle(tester);
    expect(tester.getBottomLeft(row(found)).dy, lessThan(914 - 336));
    expect(find.byType(FloatingActionButton), findsNothing);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isTrue,
    );

    tester.view.viewInsets = FakeViewPadding.zero;
    await press(tester, find.byTooltip('مسح البحث'));
    expect(find.byKey(const Key('cash-summary-expenses')), findsOneWidget);
    expect(categoryRow('rent'), findsOneWidget);
    expect(find.byType(FloatingActionButton), findsOneWidget);
  });

  testWidgets('the keyboard does not come back after a form is closed', (
    tester,
  ) async {
    final id = await add(tester, '100', payee: 'Ali');
    await show(tester);
    bool typing() => tester
        .widget<EditableText>(
          find.descendant(
            of: find.byKey(const Key('cash-search')),
            matching: find.byType(EditableText),
          ),
        )
        .focusNode
        .hasFocus;

    await tester.tap(find.byKey(const Key('cash-search')));
    await type(tester, 'Ali');
    await press(tester, find.byTooltip('مسح البحث'));
    expect(typing(), isTrue);
    await press(tester, find.text('عملية جديدة'));
    await press(tester, find.text('إلغاء'));
    expect(typing(), isFalse);

    await tester.tap(find.byKey(const Key('cash-search')));
    await tester.pump();
    expect(typing(), isTrue);
    await press(tester, row(id));
    await press(tester, find.text('إغلاق'));
    expect(typing(), isFalse);
  });

  testWidgets('typing waits 300 ms, and a reload keeps the text', (
    tester,
  ) async {
    final rent = await add(tester, '100', payee: 'المؤجر');
    final power = await add(tester, '200', category: 'utilities');
    await show(tester);
    await tester.enterText(find.byKey(const Key('cash-search')), 'المؤجر');
    await tester.pump(const Duration(milliseconds: 100));
    expect(row(power), findsOneWidget);
    StoreCashRepository.changes.value++;
    await settle(tester);
    expect(find.text('المؤجر'), findsWidgets);
    expect(row(rent), findsOneWidget);
    expect(row(power), findsNothing);

    // Cleared while another wait runs: the old words do not come back.
    await tester.enterText(find.byKey(const Key('cash-search')), 'المؤجرين');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byTooltip('مسح البحث'));
    await settle(tester);
    expect(row(power), findsOneWidget);
    expect(row(rent), findsOneWidget);
  });

  testWidgets('tapping a category in the summary filters by it, and tapping '
      'again clears', (tester) async {
    final other = await add(tester, '100', category: 'other');
    final rent = await add(tester, '200');
    final otherIncome = await add(
      tester,
      '300',
      kind: CashEntryKind.income,
      category: 'other',
    );
    await show(tester);
    await press(tester, categoryRow('other'));
    expect(
      find.descendant(
        of: categoryRow('other'),
        matching: find.textContaining(money('100'), findRichText: true),
      ),
      findsOneWidget,
    );
    expect(row(other), findsOneWidget);
    expect(row(rent), findsNothing);
    expect(row(otherIncome), findsNothing);
    expect(categoryRow('rent'), findsOneWidget);
    await press(tester, categoryRow('other'));
    expect(row(rent), findsOneWidget);
    expect(row(other), findsOneWidget);
    expect(row(otherIncome), findsOneWidget);
  });

  testWidgets('the type and payment menus filter, and each can be cleared', (
    tester,
  ) async {
    final rent = await add(tester, '100');
    final power = await add(
      tester,
      '200',
      category: 'utilities',
      method: 'bank_transfer',
    );
    final sale = await add(
      tester,
      '300',
      kind: CashEntryKind.income,
      category: 'sales',
    );
    await show(tester);
    await choose(tester, 'بنك أو محفظة');
    expect(row(power), findsOneWidget);
    expect(row(rent), findsNothing);
    await choose(tester, 'كل الطرق');
    expect(row(rent), findsOneWidget);

    await choose(tester, 'إيجار');
    expect(row(rent), findsOneWidget);
    expect(row(power), findsNothing);
    await choose(tester, 'إيجار');
    expect(row(power), findsOneWidget);
    expect(row(sale), findsOneWidget);

    // A category does not outlive a kind that cannot hold it.
    await choose(tester, 'إيجار');
    await press(tester, find.text('الدخل'));
    expect(row(sale), findsOneWidget);
    expect(find.text('لا توجد عمليات مطابقة'), findsNothing);
    // Filters that match nothing are cleared by their own button.
    await choose(tester, 'بنك أو محفظة');
    expect(find.text('لا توجد عمليات مطابقة'), findsOneWidget);
    expect(find.text('مسح البحث'), findsNothing);
    await press(tester, find.text('مسح التصفية'));
    expect(row(rent), findsOneWidget);
    expect(row(sale), findsOneWidget);
  });

  testWidgets('the filter button counts what is on, and the sheet clears it', (
    tester,
  ) async {
    final rent = await add(tester, '100');
    final power = await add(tester, '200', category: 'utilities');
    await show(tester);
    expect(badge(tester), isNull);
    await press(tester, categoryRow('rent'));
    expect(badge(tester), 1);
    await choose(tester, 'نقدًا');
    expect(badge(tester), 2);
    expect(row(rent), findsOneWidget);
    expect(row(power), findsNothing);
    await press(tester, find.byKey(const Key('cash-filters-open')));
    await press(tester, find.text('مسح'));
    await press(tester, find.text('عرض النتائج'));
    expect(badge(tester), isNull);
    expect(row(power), findsOneWidget);
  });

  testWidgets('dragging the card turns the month, and stops at this one', (
    tester,
  ) async {
    await add(tester, '100', date: day(5, before));
    await show(tester);
    String shown(DateTime m) => DateFormat('MMMM yyyy', 'ar').format(m);
    final card = find.byKey(const Key('cash-month-card'));
    Future<void> drag(double by) async {
      await tester.fling(card, Offset(by, 0), 1000);
      await settle(tester);
    }

    // Right to left: the month before is on the right.
    await drag(-200);
    expect(find.text(shown(before)), findsOneWidget);
    await drag(200);
    expect(find.text(shown(month)), findsOneWidget);
    await drag(200);
    await drag(200);
    expect(find.text(shown(DateTime(today.year, today.month))), findsOneWidget);
  });

  testWidgets('the categories keep to one line, whatever their number', (
    tester,
  ) async {
    const codes = [
      'rent',
      'goods',
      'salaries',
      'utilities',
      'transport',
      'maintenance',
      'fees',
    ];
    for (final (i, code) in codes.indexed) {
      // The last is far under one percent.
      await add(tester, i == 6 ? '1' : '${9000 - i * 1000}', category: code);
    }
    await show(tester);
    // Every share is really painted, the smallest too.
    final bar = find.descendant(
      of: find.byKey(const Key('cash-category-bar')),
      matching: find.byType(DecoratedBox),
    );
    expect(bar, findsNWidgets(7));
    for (final share in bar.evaluate()) {
      expect(share.size!.height, 10);
      expect(share.size!.width, greaterThan(0));
    }
    final top = tester.getTopLeft(categoryRow('rent')).dy;
    for (final code in codes) {
      expect(tester.getTopLeft(categoryRow(code)).dy, top, reason: code);
    }
    expect(
      find.descendant(
        of: categoryRow('fees'),
        matching: find.textContaining('<1%', findRichText: true),
      ),
      findsOneWidget,
    );
    // Out of sight at the end of the line, it is brought in when chosen.
    expect(tester.getTopLeft(categoryRow('fees')).dx, lessThan(0));
    await choose(tester, 'رسوم وضرائب');
    expect(tester.getTopLeft(categoryRow('fees')).dx, greaterThan(0));
    expect(tester.getTopRight(categoryRow('fees')).dx, lessThan(390));
    expect(tester.takeException(), isNull);
  });

  testWidgets('income carries a plus beside its digits', (tester) async {
    await add(tester, '300', kind: CashEntryKind.income, category: 'sales');
    await show(tester);
    expect(find.text('\u2066+300\u2069 ر.ي'), findsOneWidget);
  });

  testWidgets('the add button folds going down and opens coming back', (
    tester,
  ) async {
    for (var i = 1; i < 25; i++) {
      await add(tester, '$i', date: day(i));
    }
    await show(tester, height: 800);
    bool open() => tester
        .widget<FloatingActionButton>(find.byType(FloatingActionButton))
        .isExtended;
    final list = find.byType(CustomScrollView);
    expect(open(), isTrue);
    await tester.drag(list, const Offset(0, -400));
    await settle(tester);
    expect(open(), isFalse);
    expect(find.byTooltip('عملية جديدة'), findsOneWidget);
    await tester.drag(list, const Offset(0, 100));
    await settle(tester);
    expect(open(), isTrue);
  });

  testWidgets('another month clears the category and keeps the search', (
    tester,
  ) async {
    await add(tester, '100', payee: 'المؤجر', date: day(5, before));
    final old = await add(
      tester,
      '50',
      category: 'utilities',
      payee: 'المؤجر',
      date: day(6, before),
    );
    // Newer than the match, so it would be built above it.
    final unmatched = await add(
      tester,
      '70',
      category: 'utilities',
      payee: 'سالم',
      date: day(7, before),
    );
    await add(tester, '100', payee: 'المؤجر');
    await show(tester);
    await press(tester, categoryRow('rent'));
    await type(tester, 'المؤجر');
    await press(tester, find.byTooltip('الشهر السابق'));
    expect(row(old), findsOneWidget);
    expect(row(unmatched), findsNothing);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('cash-search')))
          .controller!
          .text,
      'المؤجر',
    );
    await press(tester, find.byTooltip('مسح البحث'));
    expect(row(unmatched), findsOneWidget);
  });

  testWidgets('another currency has its own summary and clears the category', (
    tester,
  ) async {
    await add(tester, '100');
    final dollars = await add(
      tester,
      '7',
      category: 'utilities',
      currency: 'SAR',
    );
    await show(tester, currencies: ['YER', 'SAR']);
    // Another month has nothing in either currency; say which was looked at.
    await press(tester, find.byTooltip('الشهر السابق'));
    expect(
      find.text('لا توجد عمليات بهذه العملة في هذا الشهر'),
      findsOneWidget,
    );
    await press(tester, find.byTooltip('الشهر التالي'));
    await press(tester, categoryRow('rent'));
    await press(tester, find.text(CurrencyCatalog.nameOf('SAR')));
    expect(row(dollars), findsOneWidget);
    expect(
      within('cash-summary-expenses', find.text(money('7', 'SAR'))),
      findsOneWidget,
    );
  });

  testWidgets('a saved entry is shown whatever was filtered', (tester) async {
    final power = await add(
      tester,
      '200',
      category: 'utilities',
      payee: 'المؤسسة',
      date: today,
    );
    final sale = await add(
      tester,
      '300',
      kind: CashEntryKind.income,
      category: 'sales',
      date: today,
    );
    await show(tester, previousMonth: false);
    await press(tester, categoryRow('utilities'));
    await type(tester, 'المؤسسة');
    await tester.tap(find.text('عملية جديدة'));
    await settle(tester);
    await tester.enterText(find.byKey(const Key('cash-entry-amount')), '41');
    await press(tester, find.text('حفظ'));
    await settle(tester);
    expect(
      find.descendant(
        of: find.byType(ListTile),
        matching: find.text(money('41')),
      ),
      findsOneWidget,
    );
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('cash-search')))
          .controller!
          .text,
      isEmpty,
    );
    // The kind the category had set goes back with it.
    expect(row(sale), findsOneWidget);
    expect(row(power), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('each day shows its total', (tester) async {
    await add(tester, '15000', date: day(12));
    await add(tester, '500', date: day(12));
    await add(
      tester,
      '400',
      kind: CashEntryKind.income,
      category: 'sales',
      date: day(12),
    );
    await add(
      tester,
      '900',
      kind: CashEntryKind.income,
      category: 'sales',
      date: day(3),
    );
    // Refused: shown, but in no total.
    await add(tester, '77', date: day(12), extra: {'status': 'refused'});
    await show(tester);
    String label(int d) => DateFormat('EEEE d MMMM', 'ar').format(day(d));
    String name(int d) {
      if (day(d) == today) return 'اليوم';
      if (day(d) == DateTime(today.year, today.month, today.day - 1)) {
        return 'أمس';
      }
      return label(d);
    }

    expect(
      find.text('${money('15500')} · دخل ${money('400')}'),
      findsOneWidget,
    );
    expect(find.text(name(12)), findsOneWidget);
    expect(find.text(name(3)), findsOneWidget);
    expect(find.text('دخل ${money('900')}'), findsOneWidget);
  });

  testWidgets('a row shows the payee, the payment method and a mark for a '
      'photo', (tester) async {
    final uploaded = await add(
      tester,
      '1',
      payee: 'مؤسسة الكهرباء',
      note: 'فاتورة',
      extra: {'has_receipt': 1, 'receipt_file_id': 'f1'},
    );
    final waiting = await add(
      tester,
      '2',
      method: 'bank_transfer',
      extra: {
        'has_receipt': 1,
        'receipt_state': 'pending',
        'receipt_path': '/nowhere.jpg',
      },
    );
    final refused = await add(
      tester,
      '3',
      extra: {
        'has_receipt': 1,
        'receipt_state': 'refused',
        'receipt_path': '/nowhere.jpg',
      },
    );
    final missing = await add(tester, '4', extra: {'has_receipt': 1});
    final none = await add(tester, '5');
    await show(tester);
    Finder mark(String id, String label) => find.descendant(
      of: row(id),
      matching: find.byWidgetPredicate(
        (w) => w is Icon && w.semanticLabel == label,
      ),
    );
    Finder line(String id, String text) =>
        find.descendant(of: row(id), matching: find.text(text));
    expect(
      line(uploaded, '\u2068مؤسسة الكهرباء\u2069 · نقدًا'),
      findsOneWidget,
    );
    expect(line(uploaded, 'فاتورة'), findsOneWidget);
    expect(line(waiting, 'بنك أو محفظة'), findsOneWidget);
    expect(mark(uploaded, 'صورة مرفقة'), findsOneWidget);
    expect(mark(waiting, 'صورة بانتظار الرفع'), findsOneWidget);
    expect(mark(refused, 'لم يقبل الخادم الصورة'), findsOneWidget);
    expect(mark(missing, 'صورة الفاتورة لم تصل بعد'), findsOneWidget);
    expect(
      find.descendant(
        of: row(none),
        matching: find.byWidgetPredicate(
          (w) => w is Icon && w.semanticLabel != null,
        ),
      ),
      findsNothing,
    );
  });

  testWidgets('cancelled and amended entries are hidden until asked for', (
    tester,
  ) async {
    final cancelled = await add(tester, '1', extra: {'voided': 1});
    final amended = await add(tester, '2', extra: {'voided': 1, 'amended': 1});
    await show(tester);
    expect(row(cancelled), findsNothing);
    expect(row(amended), findsNothing);
    // The month is not empty, only hidden.
    expect(find.text('لا توجد عمليات في هذا الشهر'), findsNothing);
    expect(find.text('كل عمليات هذا الشهر ملغاة أو معدَّلة'), findsOneWidget);
    // The month says how to see them: the switch is out of sight.
    await press(tester, find.text('عرضها'));
    expect(row(cancelled), findsOneWidget);
    expect(row(amended), findsOneWidget);
    expect(badge(tester), 1);
    await choose(tester, 'إظهار الملغاة والمعدَّلة');
    expect(badge(tester), isNull);
    expect(row(cancelled), findsNothing);
  });

  testWidgets('an empty month and an empty record say different things', (
    tester,
  ) async {
    await show(tester, previousMonth: false);
    expect(find.text('لا توجد عمليات على هذا الجهاز بعد'), findsOneWidget);
    expect(find.byType(CashCategoryStrip), findsNothing);
    await add(tester, '100', date: day(5, before));
    StoreCashRepository.changes.value++;
    await settle(tester);
    expect(find.text('لا توجد عمليات في هذا الشهر'), findsOneWidget);
    expect(find.text('لا توجد عمليات على هذا الجهاز بعد'), findsNothing);
  });

  testWidgets('entries that need attention stay under search and filters', (
    tester,
  ) async {
    await add(tester, '100');
    final waiting = await add(
      tester,
      '5',
      date: day(5, before),
      extra: {'status': 'pending', 'dispatched': 0},
    );
    await show(tester);
    void stays(String under) {
      expect(find.text('لا توجد عمليات مطابقة'), findsOneWidget, reason: under);
      expect(
        find.text('تحتاج انتباهك من فترات أخرى'),
        findsOneWidget,
        reason: under,
      );
      expect(row(waiting), findsOneWidget, reason: under);
    }

    await type(tester, 'زززز');
    stays('search');
    await type(tester, '');
    // It is a cash expense: neither filter would let it through.
    await press(tester, find.text('الدخل'));
    stays('kind');
    await press(tester, find.text('الكل'));
    await choose(tester, 'بنك أو محفظة');
    stays('payment method');
  });

  testWidgets('a cashier sees the summary of their own entries only', (
    tester,
  ) async {
    await add(tester, '100');
    final theirs = await add(tester, '900', extra: {'created_by': _other});
    await show(tester, role: 'cashier');
    expect(row(theirs), findsNothing);
    expect(
      within('cash-summary-expenses', find.text(money('100'))),
      findsOneWidget,
    );
    expect(find.text('ما سجّلته مصروفًا'), findsOneWidget);
    expect(find.text('تشمل ما سجّلته أنت فقط'), findsOneWidget);
  });

  testWidgets('rows are built as they come into view', (tester) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 200; i++) {
        final id = await repository.add(
          _user,
          businessId: _biz,
          kind: CashEntryKind.expense,
          category: 'rent',
          amount: Money.fromText('1'),
          currency: 'YER',
          paymentMethod: 'cash',
          date: day(10),
        );
        await setRow(id, {'status': 'synced', 'dispatched': 1});
      }
    });
    await show(tester, height: 900);
    expect(find.byType(ListTile).evaluate().length, lessThan(30));
  });

  testWidgets(
    'a narrow page with large text and long names does not overflow',
    (tester) async {
      const long =
          'مؤسسة الكهرباء والمياه والاتصالات العامة فرع المنطقة الشمالية';
      await add(
        tester,
        '900000000',
        category: 'utilities',
        date: day(5, before),
      );
      final big = await add(
        tester,
        '999999999.99',
        category: 'utilities',
        payee: long,
        note: long,
        method: 'bank_transfer',
        extra: {'has_receipt': 1, 'receipt_file_id': 'f'},
      );
      await add(
        tester,
        '888888888',
        kind: CashEntryKind.income,
        category: 'sales',
        payee: long,
      );
      await add(tester, '1', extra: {'voided': 1});
      await show(tester, width: 320, height: 2400, textScale: 1.3);
      expect(tester.takeException(), isNull);
      expect(row(big), findsOneWidget);
      await press(tester, categoryRow('utilities'));
      expect(tester.takeException(), isNull);
      await press(tester, find.byKey(const Key('cash-filters-open')));
      expect(tester.takeException(), isNull);
    },
  );
}
