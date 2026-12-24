import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/app/router/app_routes.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/core/config/supabase_config.dart';
import 'package:muthbat/features/auth/presentation/controllers/auth_controller.dart';
import 'package:muthbat/features/auth/presentation/screens/otp_verification_screen.dart';
import 'package:muthbat/features/auth/presentation/screens/reset_password_screen.dart';
import 'package:muthbat/features/auth/presentation/widgets/auth_message_banner.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _blocked = 'ابدأ طلب التحقق أولًا.';

/// Moves through the same states as the real controller, but each request
/// waits for [gate], so the test can look at the screen while it is running.
class _Auth extends StateNotifier<AuthState> implements AuthController {
  _Auth(super.state);
  Completer<AuthState> gate = Completer<AuthState>();

  Future<bool> _request() async {
    state = state.copyWith(status: AuthStatus.loading);
    final next = await gate.future;
    gate = Completer<AuthState>();
    state = next;
    return next.errorMessage == null;
  }

  @override
  Future<bool> verifySignupOtp(String code) => _request();
  @override
  Future<bool> verifyRecoveryOtp(String code) => _request();
  @override
  Future<bool> completePasswordReset({required String newPassword}) =>
      _request();
  @override
  Future<bool> resendOtp() => _request();
  @override
  void clearError() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

AuthState _sent(AuthPendingAction action) => AuthState(
  status: AuthStatus.otpSent,
  phoneNumber: '+967700000001',
  challengeId: 'challenge',
  pendingAction: action,
);

AuthState _signedIn({String type = 'merchant', bool setup = false}) =>
    AuthState(
      status: AuthStatus.authenticated,
      userId: 'user',
      userType: type,
      requiresBusinessSetup: setup,
      businessAccessChecked: true,
    );

Future<_Auth> _open(WidgetTester tester, AuthState state) async {
  final auth = _Auth(state);
  final navigator = GlobalKey<NavigatorState>();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [authControllerProvider.overrideWith((ref) => auth)],
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        navigatorKey: navigator,
        home: const Text('start'),
        onGenerateRoute: (settings) =>
            const {
              AppRoutes.otp,
              AppRoutes.resetPassword,
            }.contains(settings.name)
            ? AppRoutes.onGenerateRoute(settings)
            : MaterialPageRoute<void>(
                settings: settings,
                builder: (_) => Scaffold(body: Text('page ${settings.name}')),
              ),
      ),
    ),
  );
  unawaited(navigator.currentState!.pushNamed(AppRoutes.otp));
  await tester.pumpAndSettle();
  return auth;
}

Future<void> _typeCode(WidgetTester tester) async {
  await tester.enterText(find.byType(TextField), '123456');
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  setUpAll(() async {
    // The default test font is far wider than the app's.
    final font = FontLoader('Tajawal');
    for (final weight in ['Regular', 'Medium', 'Bold']) {
      final file = File('assets/fonts/Tajawal-$weight.ttf');
      font.addFont(file.readAsBytes().then(ByteData.sublistView));
    }
    await font.load();
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SupabaseConfig.cloudReady = true;
  });
  tearDown(() => SupabaseConfig.cloudReady = false);

  for (final (name, result, route) in [
    ('new merchant', _signedIn(setup: true), AppRoutes.businessSetup),
    ('new customer', _signedIn(type: 'customer'), AppRoutes.customerHome),
  ]) {
    testWidgets('$name goes on to the app after the code', (tester) async {
      final auth = await _open(tester, _sent(AuthPendingAction.signup));
      await _typeCode(tester);

      // While the server checks the code the screen must stay in place.
      expect(find.text(_blocked), findsNothing);
      expect(find.byType(OtpVerificationScreen), findsOneWidget);
      // Leaving now would strand an account that is about to exist.
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(OtpVerificationScreen), findsOneWidget);

      auth.gate.complete(result);
      await tester.pumpAndSettle();
      expect(find.text('تم التحقق وتفعيل الحساب!'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text('بدء الاستخدام والدخول للرئيسية'));
      await tester.pumpAndSettle();
      expect(find.text('page $route'), findsOneWidget);
    });
  }

  testWidgets('a wrong code keeps the screen, its timer and the message', (
    tester,
  ) async {
    final auth = await _open(tester, _sent(AuthPendingAction.signup));
    await tester.pump(const Duration(seconds: 10));
    final before = tester.state(find.byType(OtpVerificationScreen));
    await _typeCode(tester);
    auth.gate.complete(
      _sent(AuthPendingAction.signup).copyWith(errorMessage: 'رمز خاطئ'),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('رمز خاطئ'), findsOneWidget);
    expect(tester.state(find.byType(OtpVerificationScreen)), same(before));
    expect(find.textContaining('05:00'), findsNothing);
  });

  testWidgets('an account that was created but not opened offers sign-in', (
    tester,
  ) async {
    final auth = await _open(tester, _sent(AuthPendingAction.signup));
    await _typeCode(tester);
    auth.gate.complete(
      _sent(AuthPendingAction.signup).copyWith(
        status: AuthStatus.error,
        errorMessage: 'أُنشئ حسابك',
        errorCode: AuthErrorCode.signInNeeded,
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('تسجيل الدخول'));
    await tester.tap(find.text('تسجيل الدخول'));
    await tester.pumpAndSettle();
    expect(find.text('page ${AppRoutes.login}'), findsOneWidget);
  });

  testWidgets('resending the code keeps the screen and confirms it', (
    tester,
  ) async {
    final auth = await _open(tester, _sent(AuthPendingAction.signup));
    await tester.pump(const Duration(seconds: 61));
    for (var i = 0; i < 61; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.ensureVisible(find.text('إعادة إرسال الرمز عبر واتساب'));
    await tester.tap(find.text('إعادة إرسال الرمز عبر واتساب'));
    await tester.pump();
    expect(find.byType(OtpVerificationScreen), findsOneWidget);
    auth.gate.complete(_sent(AuthPendingAction.signup));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('تم إرسال رمز جديد إلى واتساب بنجاح'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
  });

  Future<_Auth> openReset(WidgetTester tester) async {
    final auth = await _open(tester, _sent(AuthPendingAction.recovery));
    await _typeCode(tester);
    auth.gate.complete(
      _sent(
        AuthPendingAction.recovery,
      ).copyWith(status: AuthStatus.initial, recoveryOtpCode: '123456'),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ResetPasswordScreen), findsOneWidget);
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'New-password-938!');
    await tester.enterText(fields.at(1), 'New-password-938!');
    await tester.ensureVisible(find.text('حفظ كلمة المرور والدخول'));
    await tester.tap(find.text('حفظ كلمة المرور والدخول'));
    await tester.pump();
    return auth;
  }

  for (final (name, result, route) in [
    ('merchant', _signedIn(), AppRoutes.merchantHome),
    ('unfinished merchant', _signedIn(setup: true), AppRoutes.businessSetup),
    ('customer', _signedIn(type: 'customer'), AppRoutes.customerHome),
  ]) {
    testWidgets('$name enters the app after a password reset', (tester) async {
      final auth = await openReset(tester);
      auth.gate.complete(result);
      await tester.pumpAndSettle();
      expect(find.text('page $route'), findsOneWidget);
    });
  }

  testWidgets('an expired code during a reset returns to the code screen', (
    tester,
  ) async {
    final auth = await openReset(tester);
    auth.gate.complete(
      _sent(
        AuthPendingAction.recovery,
      ).copyWith(recoveryOtpCode: '', errorMessage: 'رمز منته'),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ResetPasswordScreen), findsNothing);
    expect(find.byType(OtpVerificationScreen), findsOneWidget);
    expect(find.text('رمز منته'), findsOneWidget);
  });

  testWidgets('the code screen still needs a requested code', (tester) async {
    await _open(tester, const AuthState(status: AuthStatus.unauthenticated));
    expect(find.text(_blocked), findsOneWidget);
    expect(find.byType(OtpVerificationScreen), findsNothing);
  });
}
