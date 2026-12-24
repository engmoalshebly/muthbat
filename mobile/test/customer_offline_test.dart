import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/core/config/supabase_config.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/database/saved_pages.dart';
import 'package:muthbat/core/security/cloud_session.dart';
import 'package:muthbat/features/auth/presentation/controllers/auth_controller.dart';
import 'package:muthbat/features/customer/data/customer_outbox.dart';
import 'package:muthbat/features/customer/data/customer_repository.dart';
import 'package:muthbat/features/customer/data/models/customer_summary_model.dart';
import 'package:muthbat/features/customer/presentation/controllers/customer_controller.dart';
import 'package:muthbat/features/customer/presentation/screens/customer_account_ledger_screen.dart';
import 'package:muthbat/features/customer/presentation/screens/customer_home_screen.dart';
import 'package:muthbat/features/shop_requests/data/shop_local_store.dart';
import 'package:muthbat/features/shop_requests/data/shop_request_repository.dart';
import 'package:muthbat/features/shop_requests/presentation/shop_request_chat_screen.dart';
import 'package:muthbat/features/shop_requests/presentation/shop_requests_screen.dart';
import 'package:muthbat/shared/widgets/offline_note.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide AuthState;

const owner = 'd2400000-0000-0000-0000-000000000001';
const noNetwork = SocketException('Failed host lookup');

/// A customer whose phone cannot reach the server.
class _Repository extends CustomerRepository {
  Object? failure = noNetwork;
  @override
  String? get userId => owner;
  @override
  Future<void> flushOutbox() async {}
  @override
  Future<void> refreshPhoneLinks() async {
    if (failure != null) throw failure!;
  }

  @override
  Future<CustomerReadSnapshot> fetchHomeSnapshot() async {
    if (failure != null) throw failure!;
    return noDebts;
  }

  @override
  Future<List<Map<String, dynamic>>> fetchLedgerPage({
    required String businessCustomerId,
    required String currency,
    required int offset,
  }) async => throw failure!;
}

const noDebts = CustomerReadSnapshot(
  customerId: 'customer',
  updatedAt: '2026-12-24T08:00:00Z',
  summaries: [],
  requests: [],
  entries: [],
);

class _Shops implements ShopRequestRepository {
  Object? failure = noNetwork;
  List<ShopRequest> rows = [];
  List<ShopMessage> thread = [];
  T _answer<T>(T value) => failure == null ? value : throw failure!;
  @override
  String? get userId => owner;
  @override
  Future<List<ShopRequest>> customerRequests({
    String? businessCustomerId,
  }) async => _answer(rows);
  @override
  Future<ShopRequest?> request(String id) async =>
      _answer(rows.where((r) => r.id == id).firstOrNull);
  @override
  Future<List<ShopMessage>> messages(String requestId) async => _answer(thread);
  @override
  dynamic noSuchMethod(Invocation invocation) => throw noNetwork;
}

class _Auth extends StateNotifier<AuthState> implements AuthController {
  _Auth(super.state);
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _Customer extends StateNotifier<CustomerHomeState>
    implements CustomerController {
  _Customer(super.state);
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

Widget app(Widget home) => MaterialApp(
  theme: AppTheme.lightTheme,
  builder: (_, child) =>
      Directionality(textDirection: TextDirection.rtl, child: child!),
  home: home,
);

final signedInLocally = authControllerProvider.overrideWith(
  (ref) => _Auth(
    const AuthState(
      status: AuthStatus.localOnly,
      userId: owner,
      customerDisplayName: 'أحمد',
    ),
  ),
);

Widget home(CustomerHomeState state, {int tab = 0}) => ProviderScope(
  overrides: [
    signedInLocally,
    customerControllerProvider.overrideWith((ref) => _Customer(state)),
  ],
  child: app(CustomerHomeScreen(initialTab: tab)),
);

final savedRequest = ShopRequest(
  id: 'request-1',
  businessCustomerId: 'bc',
  businessId: 'shop',
  customerUserId: owner,
  subject: 'كيس أرز',
  status: ShopRequestStatus.accepted,
  createdAt: DateTime.utc(2026, 12, 20, 9),
  updatedAt: DateTime.utc(2026, 12, 21, 9),
);
final savedMessage = ShopMessage(
  id: 'message-1',
  requestId: 'request-1',
  senderUserId: 'merchant',
  senderWorkspace: 'merchant',
  body: 'جاهز للاستلام',
  createdAt: DateTime.utc(2026, 12, 21, 9),
);
const targets = [ShopRequestTarget(businessCustomerId: 'bc', name: 'بقالتي')];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final local = ShopLocalStore();

  setUpAll(() async {
    await initializeDateFormatting('ar');
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    // In this isolate, so the database also answers inside widget tests.
    AppDatabase.debugDatabaseFactory = databaseFactoryFfiNoIsolate;
    final folder = await Directory.systemTemp.createTemp('customer-offline-');
    await databaseFactoryFfiNoIsolate.setDatabasesPath(folder.path);
    await AppDatabase.instance.bindAccount(owner);
  });
  tearDownAll(() => AppDatabase.instance.lockAccount());
  setUp(() async {
    final db = await AppDatabase.instance.database;
    for (final table in ['customer_outbox', 'customer_snapshots']) {
      await db.execute('DROP TABLE IF EXISTS $table');
    }
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  void useTallScreen(WidgetTester tester) {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  group('Home', () {
    for (final failure in [noNetwork, CloudSessionRequired()]) {
      test('keeps an empty saved account (${failure.runtimeType})', () async {
        final repository = _Repository()..failure = failure;
        await repository.local.saveHome(owner, noDebts);
        final controller = CustomerController(repository);
        await controller.load();
        expect(controller.state.errorMessage, isNull);
        expect(controller.state.phoneLinkError, isNull);
        expect(controller.state.isOffline, isTrue);
        expect(controller.state.updatedAt, noDebts.updatedAt);
        expect(controller.state.hasCustomerAccount, isTrue);

        repository.failure = null;
        await controller.load(force: true);
        expect(controller.state.isOffline, isFalse);
        expect(controller.state.isCached, isFalse);
        controller.dispose();
      });
    }

    test('a real failure is still reported, in Arabic', () async {
      final repository = _Repository()
        ..failure = const PostgrestException(message: 'boom', code: 'XX000');
      final controller = CustomerController(repository);
      await controller.load();
      expect(controller.state.isOffline, isFalse);
      expect(controller.state.errorMessage, isNot(contains('boom')));
      expect(controller.state.errorMessage, contains('تعذر'));
      controller.dispose();
    });

    const saved = CustomerHomeState(
      isCached: true,
      isOffline: true,
      updatedAt: '2026-12-24T08:00:00Z',
      customerId: 'customer',
    );
    for (final (tab, text) in [
      (0, 'لا توجد بقالات مرتبطة بعد'),
      (1, 'لا توجد متاجر مرتبطة بحسابك بعد'),
      (2, 'لا توجد قيود جديدة'),
    ]) {
      testWidgets('tab $tab opens offline without debts', (tester) async {
        useTallScreen(tester);
        await tester.pumpWidget(home(saved, tab: tab));
        await settle(tester);
        expect(find.text(text), findsOneWidget);
        expect(find.text(OfflineNote.savedCopy), findsOneWidget);
        expect(find.textContaining('تعذر'), findsNothing);
      });
    }

    testWidgets('a failed refresh keeps the saved empty account', (
      tester,
    ) async {
      useTallScreen(tester);
      await tester.pumpWidget(
        home(saved.copyWith(isOffline: false, errorMessage: 'خطأ')),
      );
      await settle(tester);
      expect(find.text('لا توجد بقالات مرتبطة بعد'), findsOneWidget);
      expect(find.text('تعذر التحديث؛ نعرض آخر بيانات محفوظة'), findsOneWidget);
    });

    testWidgets('does not claim "no stores" before the first download', (
      tester,
    ) async {
      useTallScreen(tester);
      await tester.pumpWidget(home(const CustomerHomeState(isOffline: true)));
      await settle(tester);
      expect(find.text('تظهر حساباتك هنا بعد أول اتصال'), findsOneWidget);
      expect(find.text('لا توجد بقالات مرتبطة بعد'), findsNothing);
      expect(find.textContaining('تعذر'), findsNothing);
    });
  });

  for (final (count, text) in [
    (0, 'لا توجد حركات بهذه العملة.'),
    (
      3,
      'لم يُنزّل هذا الكشف على جهازك بعد. يُنزّل تلقائيًا عند توفر الإنترنت.',
    ),
  ]) {
    testWidgets('statement of an account with $count entries offline', (
      tester,
    ) async {
      useTallScreen(tester);
      await tester.pumpWidget(
        ProviderScope(
          child: app(
            CustomerAccountLedgerScreen(
              summary: CustomerBusinessSummary(
                businessCustomerId: 'bc',
                businessId: 'shop',
                businessName: 'بقالتي',
                currencyCode: 'YER',
                currentBalance: 0,
                entryCount: count,
              ),
              repository: _Repository(),
            ),
          ),
        ),
      );
      await settle(tester);
      expect(find.text(text), findsOneWidget);
      expect(find.textContaining('تعذر'), findsNothing);
    });
  }

  group('Store messages', () {
    testWidgets('saved requests open and a new one waits for a connection', (
      tester,
    ) async {
      useTallScreen(tester);
      SupabaseConfig.cloudReady = true;
      addTearDown(() => SupabaseConfig.cloudReady = false);
      await tester.runAsync(() => local.saveRequests(owner, [savedRequest]));
      final shops = _Shops();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [signedInLocally],
          child: app(
            ShopRequestsScreen.customer(targets: targets, repository: shops),
          ),
        ),
      );
      await settle(tester);
      expect(find.text('كيس أرز'), findsOneWidget);
      expect(find.textContaining('تعذر'), findsNothing);

      await tester.tap(find.text('طلب جديد'));
      await settle(tester);
      await tester.enterText(find.byType(TextField).last, 'علبة زيت');
      await tester.tap(find.text('إرسال الطلب'));
      await settle(tester);
      // The conversation opens with the message waiting in it.
      expect(find.byType(ShopRequestChatScreen), findsOneWidget);
      expect(find.text('تُرسل عند الاتصال'), findsOneWidget);
      expect(find.text('بانتظار الإرسال'), findsOneWidget);
      final queued = await tester.runAsync(() => local.queued(owner));
      expect(queued!.single.body, 'علبة زيت');
      expect(queued.single.businessCustomerId, 'bc');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a saved conversation opens and accepts a reply', (
      tester,
    ) async {
      useTallScreen(tester);
      await tester.runAsync(
        () => local.saveThread(owner, (
          request: savedRequest,
          messages: [savedMessage],
          entries: const {},
        )),
      );
      final shops = _Shops();
      await tester.pumpWidget(
        app(
          ShopRequestChatScreen(
            requestId: 'request-1',
            workspace: 'customer',
            repository: shops,
          ),
        ),
      );
      await settle(tester);
      expect(find.text('جاهز للاستلام'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'سآتي غدًا');
      await tester.pump();
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.tap(find.byIcon(Icons.send_rounded));
      await settle(tester);
      expect(find.text('سآتي غدًا'), findsOneWidget);
      expect(find.text('تُرسل عند الاتصال'), findsOneWidget);
      expect(find.textContaining('تعذر'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a request hidden by the server is not kept', (tester) async {
      useTallScreen(tester);
      await tester.runAsync(
        () => local.saveThread(owner, (
          request: savedRequest,
          messages: [savedMessage],
          entries: const {},
        )),
      );
      await tester.pumpWidget(
        app(
          ShopRequestChatScreen(
            requestId: 'request-1',
            workspace: 'customer',
            repository: _Shops()..failure = null,
          ),
        ),
      );
      await settle(tester);
      expect(find.text('هذا الطلب غير متاح لحسابك.'), findsOneWidget);
      expect(find.text('جاهز للاستلام'), findsNothing);
      expect(
        await tester.runAsync(() => local.thread(owner, 'request-1')),
        isNull,
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the store reads its conversation again offline, in order', (
      tester,
    ) async {
      useTallScreen(tester);
      final answer = ShopMessage(
        id: 'message-2',
        requestId: 'request-1',
        senderUserId: owner,
        senderWorkspace: 'customer',
        body: 'سآتي غدًا',
        createdAt: DateTime.utc(2026, 12, 21, 10),
      );
      await tester.runAsync(
        () => SavedPages.write(owner, 'shop_requests:shop', {
          'rows': [savedRequest.toMap()],
        }),
      );
      final shops = _Shops()
        ..failure = null
        ..rows = [savedRequest]
        ..thread = [savedMessage, answer];
      Future<void> open() async {
        await tester.pumpWidget(
          app(
            ShopRequestChatScreen(
              key: UniqueKey(),
              requestId: 'request-1',
              workspace: 'merchant',
              businessId: 'shop',
              repository: shops,
            ),
          ),
        );
        await settle(tester);
      }

      await open();
      shops.failure = noNetwork;
      await open();
      final first = tester.getTopLeft(find.text('جاهز للاستلام')).dy;
      expect(first, lessThan(tester.getTopLeft(find.text('سآتي غدًا')).dy));
      expect(
        find.textContaining('ما دامت هذه المحادثة مفتوحة'),
        findsOneWidget,
      );
      expect(find.textContaining('تعذر'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    test('refreshing one store keeps the others', () async {
      ShopRequest of(String id, String account) => ShopRequest.fromMap({
        ...savedRequest.toMap(),
        'id': id,
        'business_customer_id': account,
      });
      // One store alone is not the whole list.
      await local.saveRequests(owner, [
        of('a', 'bc'),
      ], businessCustomerId: 'bc');
      expect(await local.requests(owner), isNull);
      await local.saveRequests(owner, [of('a', 'bc'), of('b', 'other')]);
      await local.saveRequests(owner, [
        of('c', 'bc'),
      ], businessCustomerId: 'bc');
      expect(
        (await local.requests(owner))!.map((r) => r.id),
        unorderedEquals(['b', 'c']),
      );
      expect(
        (await local.requests(owner, businessCustomerId: 'bc'))!.single.id,
        'c',
      );
    });

    test('queued messages are sent in order, once, with fixed ids', () async {
      final sent = <Map<String, dynamic>>[];
      var status = 200, confirmed = 0;
      String? code;
      final client = SupabaseClient(
        'https://example.test',
        'test-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((request) async {
          http.Response respond(Object? value, [int code = 200]) =>
              http.Response(
                jsonEncode(value),
                code,
                headers: {'content-type': 'application/json'},
                request: request,
              );
          if (request.url.path.endsWith('/token')) {
            String encode(Object value) => base64Url
                .encode(utf8.encode(jsonEncode(value)))
                .replaceAll('=', '');
            final exp = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
            return respond({
              'access_token':
                  '${encode({'alg': 'HS256'})}.${encode({'sub': owner, 'exp': exp})}.test',
              'refresh_token': 'refresh',
              'token_type': 'bearer',
              'expires_in': 3600,
              'user': {
                'id': owner,
                'aud': 'authenticated',
                'created_at': '2026-01-01T00:00:00Z',
                'app_metadata': {},
                'user_metadata': {},
              },
            });
          }
          if (request.url.path.endsWith('/submit_customer_action')) {
            confirmed++;
            return respond({'completed': true});
          }
          expect(request.url.path, endsWith('/send_shop_chat_message'));
          sent.add(jsonDecode(request.body) as Map<String, dynamic>);
          return status == 200
              ? respond('request-2')
              : respond({'code': code, 'message': 'refused'}, status);
        }),
      );
      await client.auth.signInWithPassword(
        email: 'a@example.test',
        password: 'test',
      );
      final repository = CustomerRepository(client: client);
      await local.enqueue(
        owner,
        requestId: 'request-2',
        messageId: 'first',
        businessCustomerId: 'bc',
        body: ' علبة زيت ',
      );
      await local.enqueue(
        owner,
        requestId: 'request-2',
        messageId: 'second',
        body: 'والسكر',
        replyTo: 'first',
      );

      await CustomerOutbox().enqueue(owner, {
        'kind': 'confirm_entry',
        'target_id': 'entry',
      });

      // Too many at once is not a refusal: the conversation waits, and does
      // not hold back a confirmation written after it.
      (status, code) = (400, '54000');
      await repository.flushOutbox();
      expect(sent, hasLength(1));
      expect(confirmed, 1);
      expect((await local.queued(owner)).any((m) => m.failed), isFalse);

      (status, code) = (403, '42501');
      await repository.flushOutbox();
      final refused = await local.queued(owner);
      // The reply waits for its request instead of being refused as well.
      expect(sent, hasLength(2));
      expect(refused.map((m) => m.failed), [true, false]);
      await repository.flushOutbox();
      expect(sent, hasLength(2));
      expect(refused.first.error, contains('لم يعد حسابك مرتبطًا'));

      (status, code) = (200, null);
      sent.clear();
      await repository.retryAction(refused.first.actionId);
      await repository.flushOutbox();
      expect(sent.map((p) => p['p_message_id']), ['first', 'second']);
      expect(sent.first['p_business_customer_id'], 'bc');
      expect(sent.first['p_body'], 'علبة زيت');
      expect(sent.first['p_workspace'], 'customer');
      expect(sent.last['p_reply_to'], 'first');
      expect(await local.queued(owner), isEmpty);
      await repository.flushOutbox();
      expect(sent, hasLength(2));
    });

    test('deleting an unsent request deletes everything in it', () async {
      for (final (id, request) in [('m1', 'r1'), ('m2', 'r1'), ('m3', 'r2')]) {
        await local.enqueue(
          owner,
          requestId: request,
          messageId: id,
          businessCustomerId: 'bc',
          body: 'نص',
        );
      }
      await CustomerRepository().discardShopRequest('r1');
      expect((await local.queued(owner)).single.requestId, 'r2');
    });
  });
}
