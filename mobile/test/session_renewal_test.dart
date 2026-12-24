import 'dart:convert';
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
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _user = 'f3100000-0000-0000-0000-000000000001';
const _other = 'f3100000-0000-0000-0000-000000000002';

class _Auth extends StateNotifier<app.AuthState> implements app.AuthController {
  _Auth(super.state, {required this.canRenewSession});
  @override
  bool canRenewSession;
  int renewals = 0;
  void set(app.AuthState next) => state = next;
  @override
  Future<void> renewSession() async => renewals++;
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

app.AuthState _state(
  app.AuthStatus status, {
  String role = 'owner',
  String user = _user,
  String? business = 'b1',
  bool checked = true,
}) => app.AuthState(
  status: status,
  userId: user,
  userType: 'merchant',
  activeBusinessId: business,
  businessRole: business == null ? null : role,
  businessAccessChecked: checked,
);

String _session({required int expiresIn}) {
  String enc(Object v) =>
      base64Url.encode(utf8.encode(jsonEncode(v))).replaceAll('=', '');
  final exp = DateTime.now().millisecondsSinceEpoch ~/ 1000 + expiresIn;
  return jsonEncode({
    'access_token':
        '${enc({'alg': 'HS256', 'typ': 'JWT'})}.${enc({'sub': _user, 'exp': exp})}.test',
    'refresh_token': 'test-refresh',
    'expires_in': expiresIn,
    'expires_at': exp,
    'token_type': 'bearer',
    'user': {
      'id': _user,
      'aud': 'authenticated',
      'role': 'authenticated',
      'phone': '+12025550173',
      'created_at': '2026-01-01T00:00:00Z',
      'app_metadata': <String, Object>{},
      'user_metadata': {'display_name': 'شخص', 'user_type': 'merchant'},
    },
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('route guard', () {
    setUp(() => SupabaseConfig.cloudReady = true);
    tearDown(() => SupabaseConfig.cloudReady = false);

    Future<void> open(WidgetTester tester, _Auth auth, String route) =>
        tester.pumpWidget(
          ProviderScope(
            overrides: [app.authControllerProvider.overrideWith((ref) => auth)],
            child: MaterialApp(
              home: AuthRouteGuard(
                settings: RouteSettings(name: route),
                builder: (_) => const Scaffold(body: TextField()),
              ),
            ),
          ),
        );

    testWidgets('the owner keeps the store settings without a session', (
      tester,
    ) async {
      for (final canRenew in [true, false]) {
        for (final route in [
          AppRoutes.businessProfileEdit,
          AppRoutes.currencySettings,
          AppRoutes.rejectedOperations,
          AppRoutes.automationSettings,
          AppRoutes.advancedAccounting,
        ]) {
          await tester.pumpWidget(const SizedBox());
          final auth = _Auth(
            _state(app.AuthStatus.localOnly),
            canRenewSession: canRenew,
          );
          await open(tester, auth, route);
          expect(find.byType(TextField), findsOneWidget, reason: route);
        }
      }
    });

    testWidgets('an accountant cannot open the management pages', (
      tester,
    ) async {
      final auth = _Auth(
        _state(app.AuthStatus.authenticated, role: 'accountant'),
        canRenewSession: true,
      );
      await open(tester, auth, AppRoutes.currencySettings);
      expect(find.byType(TextField), findsNothing);
    });

    for (final (role, route) in [('collector', AppRoutes.merchantHome)]) {
      testWidgets('$role: an expired token covers the screen, keeps its text', (
        tester,
      ) async {
        final auth = _Auth(
          _state(app.AuthStatus.authenticated, role: role),
          canRenewSession: true,
        );
        await open(tester, auth, route);
        await tester.enterText(find.byType(TextField), 'اسم جديد');

        auth.set(_state(app.AuthStatus.localOnly, role: role));
        await tester.pump();
        expect(find.text('تسجيل الدخول'), findsNothing);
        expect(find.byType(TextField), findsNothing, reason: 'covered');
        await tester.tap(find.text('إعادة المحاولة'));
        await tester.pump();
        expect(auth.renewals, 1);

        auth.set(_state(app.AuthStatus.authenticated, role: role));
        await tester.pump();
        expect(find.text('اسم جديد'), findsOneWidget);
        expect(find.text('إعادة المحاولة'), findsNothing);
      });

      testWidgets('$role: sign-in is offered when no session is left', (
        tester,
      ) async {
        final auth = _Auth(
          _state(app.AuthStatus.localOnly, role: role),
          canRenewSession: false,
        );
        await open(tester, auth, route);
        expect(find.text('تسجيل الدخول'), findsOneWidget);
        expect(find.byType(TextField), findsNothing);
      });
    }

    testWidgets('a failed membership lookup recovers', (tester) async {
      final auth = _Auth(
        _state(app.AuthStatus.authenticated, role: 'collector'),
        canRenewSession: true,
      );
      await open(tester, auth, AppRoutes.merchantHome);
      auth.set(
        _state(app.AuthStatus.authenticated, business: null, checked: false),
      );
      await tester.pump();
      expect(find.text('إعادة المحاولة'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      auth.set(_state(app.AuthStatus.authenticated, role: 'collector'));
      await tester.pump();
      expect(find.byType(TextField), findsOneWidget);
    });

    testWidgets('a refused membership and another account stay blocked', (
      tester,
    ) async {
      for (final next in [
        _state(app.AuthStatus.authenticated, business: null),
        _state(app.AuthStatus.authenticated, user: _other),
      ]) {
        final auth = _Auth(
          _state(app.AuthStatus.authenticated),
          canRenewSession: true,
        );
        await tester.pumpWidget(const SizedBox());
        await open(tester, auth, AppRoutes.merchantHome);
        auth.set(next);
        await tester.pump();
        expect(find.byType(TextField), findsNothing);
        expect(find.text('تسجيل الدخول'), findsOneWidget);
      }
    });
  });

  group('controller', () {
    var tokenCalls = 0;

    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      sqfliteFfiInit();
      AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
      final folder = await Directory.systemTemp.createTemp('session-renewal-');
      await databaseFactoryFfi.setDatabasesPath(folder.path);
      await Supabase.initialize(
        url: 'https://example.test',
        publishableKey: 'test-key',
        authOptions: const FlutterAuthClientOptions(
          autoRefreshToken: false,
          persistSession: false,
          detectSessionInUri: false,
        ),
        httpClient: MockClient((request) async {
          final path = request.url.path.split('/').last;
          if (path == 'token') {
            tokenCalls++;
            throw const FormatException('offline');
          }
          return http.Response(
            path == 'profiles' ? 'null' : '[]',
            200,
            headers: {'content-type': 'application/json'},
            request: request,
          );
        }),
      );
      await SyncEngine.instance.pauseAndDrain();
    });

    test('expiry tries one renewal, then keeps the session', () async {
      final db = AppDatabase.instance;
      await db.bindAccount(_user);
      await db.saveProfile({
        'id': _user,
        'display_name': 'شخص',
        'user_type': 'customer',
        'updated_at': '2026-01-01T00:00:00Z',
      });
      await db.rememberCustomer();
      SupabaseConfig.cloudReady = true;
      addTearDown(() => SupabaseConfig.cloudReady = false);
      // The client treats a token as expired 30 seconds early.
      await Supabase.instance.client.auth.setInitialSession(
        _session(expiresIn: 33),
      );
      final auth = app.AuthController();
      await auth.ready;
      expect(auth.state.status, app.AuthStatus.authenticated);
      tokenCalls = 0;
      // One renewal is several requests: the client backs off and retries it.
      final waited = Stopwatch()..start();
      while (auth.state.status != app.AuthStatus.localOnly &&
          waited.elapsed < const Duration(seconds: 15)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(auth.state.status, app.AuthStatus.localOnly);
      expect(tokenCalls, greaterThan(0));
      final calls = tokenCalls;
      await Future<void>.delayed(const Duration(seconds: 4));
      expect(tokenCalls, calls, reason: 'no renewal loop while offline');
      expect(auth.canRenewSession, isTrue);
      auth.dispose();
    });
  });
}
