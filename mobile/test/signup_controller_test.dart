import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/sync/sync_engine.dart';
import 'package:muthbat/features/auth/presentation/controllers/auth_controller.dart'
    as app;
import 'package:muthbat/features/auth/presentation/widgets/auth_message_banner.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Sign-up through the real controller, with the server's answers faked.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const user = 'f3100000-0000-0000-0000-000000000001';
  const password = 'Test-password-938!';
  late app.AuthController auth;
  var signInWorks = true;
  var codeAccepted = true;
  var sessionEnds = false;

  String jwt() {
    String enc(Object v) =>
        base64Url.encode(utf8.encode(jsonEncode(v))).replaceAll('=', '');
    final exp = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
    return '${enc({'alg': 'HS256', 'typ': 'JWT'})}.${enc({'sub': user, 'exp': exp})}.test';
  }

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    final folder = await Directory.systemTemp.createTemp('signup-');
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
        http.Response reply(Object? v, [int status = 200]) => http.Response(
          jsonEncode(v),
          status,
          headers: {'content-type': 'application/json'},
          request: request,
        );
        switch (request.url.path.split('/').last) {
          case 'send-whatsapp-otp':
            return reply({'success': true, 'challengeId': 'challenge'}, 201);
          case 'verify-whatsapp-otp':
            if (sessionEnds) {
              await Supabase.instance.client.auth.signOut();
              await Future<void>.delayed(const Duration(milliseconds: 200));
            }
            return codeAccepted
                ? reply({'success': true})
                : reply({
                    'error': {'code': 'invalid_otp', 'message': 'invalid'},
                  }, 400);
          case 'token':
            if (!signInWorks) return reply({'msg': 'unavailable'}, 500);
            return reply({
              'access_token': jwt(),
              'refresh_token': 'test-refresh',
              'expires_in': 3600,
              'token_type': 'bearer',
              'user': {
                'id': user,
                'aud': 'authenticated',
                'role': 'authenticated',
                'phone': '+967700000001',
                'created_at': '2026-01-01T00:00:00Z',
                'app_metadata': {},
                'user_metadata': {
                  'display_name': 'متجر جديد',
                  'user_type': 'merchant',
                },
              },
            });
        }
        return reply([]);
      }),
    );
    await SyncEngine.instance.pauseAndDrain();
  });

  setUp(() async {
    signInWorks = true;
    codeAccepted = true;
    sessionEnds = false;
    auth = app.AuthController();
    await auth.ready;
    expect(
      await auth.registerStart(
        name: 'متجر جديد',
        phone: '+967700000001',
        password: password,
        userType: 'merchant',
      ),
      isTrue,
    );
    expect(auth.currentState.status, app.AuthStatus.otpSent);
  });
  tearDown(() async {
    await Future<void>.delayed(const Duration(milliseconds: 300));
    auth.dispose();
    await Supabase.instance.client.auth.signOut(scope: SignOutScope.local);
    await SyncEngine.instance.pauseAndDrain();
    await AppDatabase.instance.lockAccount();
  });
  tearDownAll(() => Supabase.instance.dispose());

  test('a new merchant is signed in and sent to set up the store', () async {
    expect(await auth.verifySignupOtp('123456'), isTrue);
    final state = auth.currentState;
    expect(state.status, app.AuthStatus.authenticated);
    expect(state.userId, user);
    expect(state.requiresBusinessSetup, isTrue);
    expect(state.pendingPassword, isEmpty);
  });

  test('a refused code can be entered again', () async {
    codeAccepted = false;
    expect(await auth.verifySignupOtp('123456'), isFalse);
    expect(auth.currentState.status, app.AuthStatus.otpSent);
    expect(auth.currentState.errorCode, AuthErrorCode.invalidOtp);
    codeAccepted = true;
    expect(await auth.verifySignupOtp('123456'), isTrue);
  });

  test('an earlier session ending does not undo a sign-up', () async {
    sessionEnds = true;
    expect(await auth.verifySignupOtp('123456'), isTrue);
    expect(auth.currentState.status, app.AuthStatus.authenticated);
  });

  test('a created account that did not open asks to sign in', () async {
    signInWorks = false;
    expect(await auth.verifySignupOtp('123456'), isFalse);
    expect(auth.currentState.errorCode, AuthErrorCode.signInNeeded);
    expect(auth.currentState.phoneNumber, '+967700000001');
  });
}
