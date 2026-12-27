import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/core/config/supabase_config.dart';
import 'package:muthbat/core/services/cloud_error_text.dart';
import 'package:muthbat/core/services/network_status.dart';
import 'package:muthbat/features/auth/presentation/controllers/auth_controller.dart';
import 'package:muthbat/features/local_ledger/local_entry_screen.dart';
import 'package:muthbat/features/local_ledger/local_ledger_screen.dart';
import 'package:muthbat/features/local_ledger/local_ledger_store.dart';
import 'package:muthbat/features/support/data/support_inbox_repository.dart';
import 'package:muthbat/features/support/presentation/account_services_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show AuthRetryableFetchException, FunctionsFetchException;
import 'support/database_answer.dart';

const _user = '11111111-1111-4111-8111-111111111111';

class _Auth extends StateNotifier<AuthState> implements AuthController {
  _Auth(super.state);
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _Services implements AccountServiceRepository {
  int reads = 0;
  @override
  Future<List<AccountServiceRequest>> list() async {
    reads++;
    return const [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('must not be called offline');
}

class _Inbox implements SupportInboxRepository {
  @override
  Future<bool> isAgent() async => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _app(Widget home, {String? userId}) => ProviderScope(
  overrides: [
    authControllerProvider.overrideWith(
      (ref) => _Auth(AuthState(status: AuthStatus.localOnly, userId: userId)),
    ),
  ],
  child: MaterialApp(
    theme: AppTheme.lightTheme,
    builder: (context, child) =>
        Directionality(textDirection: TextDirection.rtl, child: child!),
    home: home,
  ),
);

Future<LocalLedgerStore> _store(WidgetTester tester) async {
  final store = LocalLedgerStore(
    factory: databaseFactoryFfi,
    databasePath: inMemoryDatabasePath,
    viewer: () => _user,
  );
  addTearDown(() async => (await store.database).close());
  await tester.runAsync(() async {
    await store.create('دفتر البقالة', 'YER');
    await store.record(
      description: 'قيد',
      customerName: 'أحمد',
      type: 'debt',
      amount: '50',
    );
  });
  return store;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.runAsync(() => databaseAnswer(10));
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(sqfliteFfiInit);
  setUp(() => NetworkStatus.debugOnline = () async => false);
  tearDown(() {
    NetworkStatus.debugOnline = null;
    SupabaseConfig.cloudReady = false;
  });

  void screen(WidgetTester tester) {
    tester.view.physicalSize = const Size(390, 1500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  testWidgets('moving a notebook offline asks for internet, not an account', (
    tester,
  ) async {
    screen(tester);
    final store = await _store(tester);
    SupabaseConfig.cloudReady = true;
    await tester.pumpWidget(
      _app(LocalLedgerScreen(store: store), userId: _user),
    );
    await _settle(tester);
    await tester.tap(find.byTooltip('الحساب'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('نقل الدفتر إلى حساب تاجر'));
    await _settle(tester);
    expect(find.textContaining('هذه الخطوة تحتاج إلى إنترنت'), findsOneWidget);
    expect(find.byType(LocalAccountScreen), findsNothing);
    final doc = await tester.runAsync(store.current);
    expect(doc!['transfer_state'], 'local');
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('cancelling a transfer offline asks for internet, not sign-in', (
    tester,
  ) async {
    screen(tester);
    final store = await _store(tester);
    await tester.runAsync(() => store.reserveTransfer(_user));
    SupabaseConfig.cloudReady = true;
    await tester.pumpWidget(
      _app(LocalLedgerScreen(store: store), userId: _user),
    );
    await _settle(tester);
    await tester.tap(find.byTooltip('الحساب'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('إلغاء النقل والعودة إلى الدفتر'));
    await _settle(tester);
    expect(find.textContaining('هذه الخطوة تحتاج إلى إنترنت'), findsOneWidget);
    expect(find.textContaining('سجّل الدخول'), findsNothing);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a known account is asked to sign in, a new person to sign up', (
    tester,
  ) async {
    screen(tester);
    for (final (user, button) in [(_user, 'دخول'), (null, 'إنشاء الحساب')]) {
      await tester.pumpWidget(
        _app(
          LocalAccountScreen(key: ValueKey(user), businessName: 'البقالة'),
          userId: user,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.widgetWithText(FilledButton, button), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('support opened offline says so and opens no form', (
    tester,
  ) async {
    screen(tester);
    final services = _Services();
    await tester.pumpWidget(
      _app(
        AccountServicesScreen(
          initialKind: 'support',
          repository: services,
          inbox: _Inbox(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('يحتاجان إنترنت'), findsOneWidget);
    expect(find.text('إرسال الطلب'), findsNothing);
    expect(find.text('إعادة المحاولة'), findsNothing);
    expect(find.textContaining('بعد أول اتصال'), findsOneWidget);
    expect(services.reads, 0);

    await tester.tap(find.text('صدّر بياناتي'));
    await tester.pumpAndSettle();
    expect(find.text(needsInternetText), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));

    // Back online, the same page works.
    NetworkStatus.debugOnline = () async => true;
    await tester.tap(find.text('تحديث'));
    await tester.pumpAndSettle();
    expect(find.text('لم ترسل أي طلب بعد.'), findsOneWidget);
    await tester.tap(find.text('تواصل مع الدعم'));
    await tester.pumpAndSettle();
    expect(find.text('إرسال الطلب'), findsOneWidget);
  });

  testWidgets('the save button stays above the keyboard', (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = await _store(tester);
    final doc = await tester.runAsync(store.current);
    await tester.pumpWidget(
      _app(LocalEntryScreen(store: store, document: doc!)),
    );
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await tester.pumpAndSettle();
    expect(
      tester.getRect(find.text('حفظ الدين')).bottom,
      lessThanOrEqualTo(800 - 320),
    );

    // A refused save says why where it can be read while typing.
    await tester.tap(find.text('حفظ الدين'));
    await tester.pumpAndSettle();
    expect(
      tester.getRect(find.textContaining('اختر العميل أولًا')).bottom,
      lessThanOrEqualTo(800 - 320),
    );
    expect(tester.takeException(), isNull);
  });

  test('only unreachable-server errors count as network errors', () {
    expect(isNetworkError(const SocketException('x')), isTrue);
    expect(isNetworkError(TimeoutException('x')), isTrue);
    expect(
      isNetworkError(
        AuthRetryableFetchException(
          message: 'ClientException with SocketException: Failed host lookup',
        ),
      ),
      isTrue,
    );
    expect(isNetworkError(const FunctionsFetchException(details: 'x')), isTrue);
    expect(isNetworkError(const FormatException('x')), isFalse);
    expect(isNetworkError(StateError('x')), isFalse);
  });
}
