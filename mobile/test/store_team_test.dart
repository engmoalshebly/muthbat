import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:muthbat/app/router/app_routes.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/services/network_status.dart';
import 'package:muthbat/features/auth/presentation/controllers/auth_controller.dart'
    as app;
import 'package:muthbat/features/auth/presentation/widgets/workspace_switcher.dart';
import 'package:muthbat/features/store_team/data/store_team_repository.dart';
import 'package:muthbat/features/store_team/presentation/store_invites_screen.dart';
import 'package:muthbat/features/store_team/presentation/store_team_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _user = 'c6800000-0000-0000-0000-000000000001';
const _worker = 'c6800000-0000-0000-0000-000000000002';
const _biz = 'c6800000-0000-0000-0000-0000000000b1';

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

/// Finds the store after the invitation is accepted, as the server would.
class _Auth extends StateNotifier<app.AuthState> implements app.AuthController {
  _Auth()
    : super(
        const app.AuthState(
          status: app.AuthStatus.authenticated,
          userId: _user,
          userType: 'customer',
          businessAccessChecked: true,
        ),
      );
  @override
  app.AuthState get currentState => state;
  @override
  Future<String?> refreshCloudBusinessAccess({
    bool retryAfterDatabaseRecovery = true,
  }) async {
    state = state.copyWith(activeBusinessId: _biz, businessRole: 'cashier');
    return null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SupabaseClient client;
  late StoreTeamRepository repository;
  final calls = <(String, Map<String, dynamic>)>[];
  final refusals = <String, String>{};
  var members = <Map<String, dynamic>>[];
  var invites = <Map<String, dynamic>>[];
  var offline = false;

  setUpAll(() async {
    await initializeDateFormatting('ar');
    final font = FontLoader('Tajawal');
    for (final weight in ['Regular', 'Medium', 'Bold']) {
      final file = File('assets/fonts/Tajawal-$weight.ttf');
      font.addFont(file.readAsBytes().then(ByteData.sublistView));
    }
    await font.load();
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    final folder = await Directory.systemTemp.createTemp('store-team-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    calls.clear();
    refusals.clear();
    offline = false;
    members = [
      {
        'user_id': _worker,
        'role': 'cashier',
        'status': 'active',
        'since': '2026-12-20T10:00:00Z',
        'name': 'سعيد',
        'phone': '+967700000002',
      },
    ];
    invites = [
      {
        'id': 'c6800000-0000-0000-0000-0000000000a1',
        'role': 'accountant',
        'name': 'ليلى',
        'phone': '+967700000003',
        'expires_at': '2026-12-31T10:00:00Z',
      },
    ];
    NetworkStatus.debugOnline = () async => !offline;
    client = SupabaseClient(
      'http://localhost:54321',
      'test-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        if (offline) throw const SocketException('offline');
        final name = request.url.pathSegments.last;
        final body = const {"", "null"}.contains(request.body)
            ? <String, dynamic>{}
            : jsonDecode(request.body) as Map<String, dynamic>;
        calls.add((name, body));
        final refusal = refusals[name];
        final Object? answer = refusal != null
            ? {'code': '55000', 'message': refusal}
            : switch (name) {
                'store_team' => {'members': members, 'invites': invites},
                'my_store_invites' => [
                  {
                    'id': 'c6800000-0000-0000-0000-0000000000a2',
                    'store_name': 'بقالة النور',
                    'role': 'cashier',
                    'expires_at': '2026-12-31T10:00:00Z',
                  },
                ],
                _ => null,
              };
        return http.Response.bytes(
          utf8.encode(jsonEncode(answer)),
          refusal == null ? 200 : 400,
          headers: {'content-type': 'application/json'},
          request: request,
        );
      }),
    );
    await client.auth.recoverSession(_session(_user));
    await AppDatabase.instance.bindAccount(_user);
    repository = StoreTeamRepository(client: client);
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> show(WidgetTester tester, Widget home) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [app.authControllerProvider.overrideWith((_) => _Auth())],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          builder: (_, child) =>
              Directionality(textDirection: TextDirection.rtl, child: child!),
          home: home,
          onGenerateRoute: (settings) => MaterialPageRoute<void>(
            builder: (_) => Scaffold(body: Text('route:${settings.name}')),
          ),
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> showTeam(WidgetTester tester) =>
      show(tester, StoreTeamScreen(businessId: _biz, repository: repository));

  testWidgets('the owner sees the team and invites with a full number', (
    tester,
  ) async {
    await showTeam(tester);
    expect(find.text('سعيد'), findsOneWidget);
    expect(find.text('ليلى'), findsOneWidget);
    await tester.tap(find.text('دعوة موظف'));
    await settle(tester);
    await tester.tap(find.text('إرسال الدعوة'));
    await tester.pump();
    expect(find.text('أدخل اسم الموظف'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('invite-name')), 'منى');
    await tester.enterText(find.byKey(const Key('invite-phone')), '0700000004');
    await tester.tap(find.text('محاسب'));
    await tester.pump();
    await tester.tap(find.text('إرسال الدعوة'));
    await settle(tester);
    final sent = calls.singleWhere((c) => c.$1 == 'invite_store_member').$2;
    expect(sent, {
      'p_business_id': _biz,
      'p_phone': '+967700000004',
      'p_name': 'منى',
      'p_role': 'accountant',
    });
    expect(find.textContaining('أُرسلت الدعوة'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a refused invitation explains itself and keeps the form', (
    tester,
  ) async {
    refusals['invite_store_member'] = 'already_member';
    await showTeam(tester);
    await tester.tap(find.text('دعوة موظف'));
    await settle(tester);
    await tester.enterText(find.byKey(const Key('invite-name')), 'سعيد');
    await tester.enterText(find.byKey(const Key('invite-phone')), '700000002');
    await tester.tap(find.text('إرسال الدعوة'));
    await settle(tester);
    expect(find.text('هذا الشخص يعمل في متجرك بالفعل.'), findsOneWidget);
    expect(find.text('إرسال الدعوة'), findsOneWidget);
  });

  testWidgets('removing asks first', (tester) async {
    await showTeam(tester);
    await tester.tap(find.text('سعيد'));
    await settle(tester);
    await tester.tap(find.text('إزالة من الفريق'));
    await settle(tester);
    expect(calls.any((c) => c.$1 == 'update_store_member'), isFalse);
    await tester.tap(find.text('إزالة'));
    await settle(tester);
    final sent = calls.singleWhere((c) => c.$1 == 'update_store_member').$2;
    expect(sent['p_status'], 'removed');
    expect(sent['p_role'], 'cashier');
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('offline shows the saved team and no error', (tester) async {
    await tester.runAsync(() => repository.load(_biz));
    offline = true;
    await showTeam(tester);
    expect(find.text('سعيد'), findsOneWidget);
    expect(find.textContaining('آخر نسخة محفوظة'), findsOneWidget);
    calls.clear();
    await tester.tap(find.text('دعوة موظف'));
    await settle(tester);
    expect(find.text('إرسال الدعوة'), findsNothing);
    expect(calls, isEmpty);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('accepting opens the store', (tester) async {
    await show(tester, StoreInvitesScreen(repository: repository));
    expect(find.text('بقالة النور'), findsOneWidget);
    await tester.tap(find.text('قبول'));
    await settle(tester);
    final sent = calls.singleWhere((c) => c.$1 == 'respond_store_invite').$2;
    expect(sent['p_accept'], isTrue);
    expect(find.text('route:${AppRoutes.merchantHome}'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('someone who owns a store is told why they can not join', (
    tester,
  ) async {
    refusals['respond_store_invite'] = 'owns_a_store';
    await show(tester, StoreInvitesScreen(repository: repository));
    await tester.tap(find.text('قبول'));
    await settle(tester);
    expect(find.textContaining('يملك متجرًا'), findsOneWidget);
    expect(find.text('بقالة النور'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
  });

  test('staff see the store as a workplace, not as their own', () {
    const staff = app.AuthState(
      status: app.AuthStatus.authenticated,
      userId: _user,
      businessAccessChecked: true,
      activeBusinessId: _biz,
      businessRole: 'cashier',
    );
    expect(
      availableWorkspaces(staff, const []).map((w) => w.title),
      contains('المتجر الذي أعمل فيه'),
    );
  });
}
