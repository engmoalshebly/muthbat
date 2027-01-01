import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:muthbat/app/router/app_routes.dart';
import 'package:muthbat/app/router/auth_route_guard.dart';
import 'package:muthbat/core/config/supabase_config.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/sync/sync_engine.dart';
import 'package:muthbat/features/auth/presentation/controllers/auth_controller.dart'
    as app;
import 'package:muthbat/features/merchant/data/merchant_repository.dart';
import 'package:muthbat/features/merchant/data/models/business_customer_model.dart';
import 'package:muthbat/features/merchant/presentation/controllers/merchant_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/database_answer.dart';

const _user = 'f4100000-0000-0000-0000-000000000001';
const _other = 'f4100000-0000-0000-0000-000000000002';
const _local = 'biz-new-store';
const _server = 'f4100000-0000-0000-0000-0000000000b1';
const _refusal = 'هذه البيانات لا تخص النشاط المفتوح.';

class _Auth extends StateNotifier<app.AuthState> implements app.AuthController {
  _Auth(super.state);
  void set(app.AuthState next) => state = next;
  @override
  bool get canRenewSession => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

app.AuthState _state(String business) => app.AuthState(
  status: app.AuthStatus.authenticated,
  userId: _user,
  userType: 'merchant',
  activeBusinessId: business,
  businessRole: 'owner',
  businessAccessChecked: true,
);

BusinessCustomerModel _customer(String business) => BusinessCustomerModel(
  id: 'c1',
  businessId: business,
  localDisplayName: 'سالم',
);

/// Saves only when the test says so.
class _SlowRepository extends MerchantRepository {
  _SlowRepository() : super(requestSync: () {});
  final started = Completer<void>();
  final save = Completer<void>();
  @override
  Future<BusinessCustomerModel> addCustomer({
    required String businessId,
    required String localDisplayName,
    String? phone,
    String? localNote,
    double? creditLimit,
    int? defaultDueDays,
  }) async {
    started.complete();
    await save.future;
    return _customer(businessId);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = AppDatabase.instance;

  Future<void> addStore(String id) async {
    await (await store.database).insert('local_businesses', {
      'id': id,
      'owner_user_id': _user,
      'name': 'متجر جديد',
      'currency_code': 'YER',
    });
  }

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    final folder = await Directory.systemTemp.createTemp('first-customer-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
    await Supabase.initialize(
      url: 'https://example.test',
      publishableKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(
        autoRefreshToken: false,
        persistSession: false,
        detectSessionInUri: false,
      ),
      httpClient: MockClient(
        (request) async => http.Response('[]', 200, request: request),
      ),
    );
    await SyncEngine.instance.pauseAndDrain();
    await store.bindAccount(_user);
  });
  setUp(() async {
    final db = await store.database;
    await db.delete('local_businesses');
    await db.delete('local_id_map');
  });
  tearDownAll(() => store.lockAccount());

  group('the account', () {
    Future<app.AuthController> signedIn(String business) async {
      await addStore(business);
      final auth = app.AuthController();
      await auth.ready;
      // ignore: invalid_use_of_protected_member
      auth.state = _state(business);
      addTearDown(auth.dispose);
      return auth;
    }

    test('takes the server id as soon as the store is sent', () async {
      final auth = await signedIn(_local);
      await store.reconcileBusinessId(localId: _local, serverId: _server);
      await pumpEventQueue();
      expect(auth.currentState.activeBusinessId, _server);
      expect(auth.currentState.businessRole, 'owner');
      expect(auth.currentState.status, app.AuthStatus.authenticated);
    });

    test('keeps its store when another one is sent', () async {
      final auth = await signedIn('biz-other');
      await store.reconcileBusinessId(localId: _local, serverId: _server);
      await pumpEventQueue();
      expect(auth.currentState.activeBusinessId, 'biz-other');
    });

    test('ignores the store of an account no longer open', () async {
      final auth = await signedIn(_local);
      // ignore: invalid_use_of_protected_member
      auth.state = auth.currentState.copyWith(userId: _other);
      await store.reconcileBusinessId(localId: _local, serverId: _server);
      await pumpEventQueue();
      expect(auth.currentState.activeBusinessId, _local);
    });
  });

  group('the customer page', () {
    setUp(() => SupabaseConfig.cloudReady = true);
    tearDown(() => SupabaseConfig.cloudReady = false);

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(() => databaseAnswer(5));
        await tester.pump();
      }
    }

    Future<void> open(WidgetTester tester, _Auth auth, String customerOf) =>
        tester.pumpWidget(
          ProviderScope(
            overrides: [app.authControllerProvider.overrideWith((_) => auth)],
            child: MaterialApp(
              home: AuthRouteGuard(
                settings: RouteSettings(
                  name: AppRoutes.customerLedger,
                  arguments: _customer(customerOf),
                ),
                builder: (_) => const Scaffold(body: TextField()),
              ),
            ),
          ),
        );

    Future<void> sent(WidgetTester tester) => tester.runAsync(
      () => store.saveIdMapping(
        localId: _local,
        serverId: _server,
        entityType: 'business',
      ),
    );

    testWidgets('opens when the customer already has the server id', (
      tester,
    ) async {
      await sent(tester);
      await open(tester, _Auth(_state(_local)), _server);
      expect(find.text(_refusal), findsNothing);
      await settle(tester);
      expect(find.byType(TextField), findsOneWidget);
    });

    testWidgets('opens when the customer still has the phone id', (
      tester,
    ) async {
      await sent(tester);
      await open(tester, _Auth(_state(_server)), _local);
      await settle(tester);
      expect(find.byType(TextField), findsOneWidget);
    });

    testWidgets('stays open, text and all, when the store is sent', (
      tester,
    ) async {
      final auth = _Auth(_state(_local));
      await open(tester, auth, _local);
      await tester.enterText(find.byType(TextField), '15000');
      await sent(tester);
      auth.set(_state(_server));
      await tester.pump();
      expect(find.text('15000'), findsOneWidget);
      await settle(tester);
      expect(find.text('15000'), findsOneWidget);
      expect(find.text(_refusal), findsNothing);
    });

    testWidgets('is refused for a store that is not this one', (tester) async {
      await sent(tester);
      for (final (active, customerOf) in [
        ('biz-unsent', _server),
        (_server, 'biz-unsent'),
        (_server, _other),
        (_local, 'biz-unsent'),
      ]) {
        await tester.pumpWidget(const SizedBox());
        await open(tester, _Auth(_state(active)), customerOf);
        expect(find.byType(TextField), findsNothing);
        await settle(tester);
        expect(find.byType(TextField), findsNothing);
        expect(
          find.text(_refusal),
          findsOneWidget,
          reason: '$active/$customerOf',
        );
      }
    });
  });

  test('a customer saved while the store is sent is still returned', () async {
    await addStore(_local);
    final repository = _SlowRepository();
    final controller = MerchantController(
      repository,
      activeBusinessId: _local,
      requestSync: () {},
    );
    final adding = controller.addCustomer(name: 'سالم');
    await repository.started.future;
    // The store's new id replaces this controller.
    controller.dispose();
    repository.save.complete();
    expect((await adding)?.localDisplayName, 'سالم');
  });
}
