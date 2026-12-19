import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/formatting/arabic_elapsed.dart';
import 'package:muthbat/features/auth/presentation/controllers/auth_controller.dart';
import 'package:muthbat/features/auth/presentation/widgets/auth_message_banner.dart';
import 'package:muthbat/features/auth/presentation/widgets/country_code_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide AuthState;

void main() {
  group('AuthController.classifyAuthError', () {
    test('classifies 409 account_exists with actionable Arabic guidance', () {
      final result = AuthController.classifyAuthError(
        const FunctionException(
          status: 409,
          details: {
            'error': {'code': 'account_exists'},
          },
          reasonPhrase: 'Conflict',
        ),
        fallback: 'fallback',
      );
      expect(result.code, AuthErrorCode.accountExists);
      expect(result.message, contains('حساباً مسبقاً'));
    });

    test('a rate limit names the wait the server gives', () {
      String message(Object? seconds) => AuthController.classifyAuthError(
        FunctionException(
          status: 429,
          details: {
            'error': {'code': 'rate_limited', 'retryAfterSeconds': seconds},
          },
        ),
        fallback: 'fallback',
      ).message;
      expect(message(40), contains('بعد دقيقة.'));
      expect(message(1500), contains('بعد 25 دقيقة.'));
      expect(message(3600), contains('بعد ساعة.'));
      expect(message(5 * 3600 + 10), contains('بعد 6 ساعات.'));
      expect(message(null), contains('انتظر قليلاً'));
    });

    test('waits agree with the number in Arabic', () {
      expect(arabicWait(const Duration(seconds: 5)), 'دقيقة');
      expect(arabicWait(const Duration(seconds: 61)), 'دقيقتين');
      expect(arabicWait(const Duration(minutes: 7)), '7 دقائق');
      expect(arabicWait(const Duration(hours: 1)), 'ساعة');
      expect(arabicWait(const Duration(minutes: 61)), 'ساعتين');
    });

    test('classifies invalid login credentials cleanly', () {
      final result = AuthController.classifyAuthError(
        const AuthException('Invalid login credentials', statusCode: '400'),
        fallback: 'fallback',
      );
      expect(result.code, AuthErrorCode.invalidCredentials);
      expect(result.message, contains('كلمة المرور'));
    });

    test('classifies invalid OTP, rate limits, delivery errors, and recovery', () {
      expect(
        AuthController.classifyAuthError(
          const FunctionException(
            status: 400,
            details: {'error': {'code': 'invalid_otp'}},
          ),
          fallback: 'fallback',
        ).code,
        AuthErrorCode.invalidOtp,
      );
      expect(
        AuthController.classifyAuthError(
          const FunctionException(
            status: 429,
            details: {'error': {'code': 'rate_limited'}},
          ),
          fallback: 'fallback',
        ).code,
        AuthErrorCode.rateLimited,
      );
      expect(
        AuthController.classifyAuthError(
          const FunctionException(
            status: 502,
            details: {'error': {'code': 'otp_delivery_failed'}},
          ),
          fallback: 'fallback',
        ).code,
        AuthErrorCode.otpDeliveryFailed,
      );
      expect(
        AuthController.classifyAuthError(
          const FunctionException(
            status: 503,
            details: {'error': {'code': 'otp_delivery_unavailable'}},
          ),
          fallback: 'fallback',
        ).code,
        AuthErrorCode.otpDeliveryUnavailable,
      );
      expect(
        AuthController.classifyAuthError(
          const FunctionException(
            status: 400,
            details: {'error': {'code': 'recovery_unavailable'}},
          ),
          fallback: 'fallback',
        ).code,
        AuthErrorCode.recoveryUnavailable,
      );
    });

    test('classifies network and timeout failures as networkError', () {
      expect(
        AuthController.classifyAuthError(
          const SocketException('offline'),
          fallback: 'fallback',
        ).code,
        AuthErrorCode.networkError,
      );
      expect(
        AuthController.classifyAuthError(
          TimeoutException('slow'),
          fallback: 'fallback',
        ).code,
        AuthErrorCode.networkError,
      );
    });
  });

  group('splitPhoneBySupportedCountry', () {
    test('extracts matching country dial code and local digits', () {
      final ye = splitPhoneBySupportedCountry('+967775451608');
      expect(ye.country.dialCode, '+967');
      expect(ye.localNumber, '775451608');

      final sa = splitPhoneBySupportedCountry('+966501234567');
      expect(sa.country.dialCode, '+966');
      expect(sa.localNumber, '501234567');
    });
  });

  group('AuthMessageBanner widget', () {
    testWidgets('renders title, guidance, and invokes quick action', (
      tester,
    ) async {
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(splashFactory: NoSplash.splashFactory),
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: AuthMessageBanner(
                errorCode: AuthErrorCode.accountExists,
                message: 'سجّل دخولك بكلمة مرورك السابقة أو استعد كلمة المرور.',
                actions: [
                  AuthBannerAction(
                    label: 'تسجيل الدخول',
                    icon: Icons.login_rounded,
                    onPressed: () => tapped = true,
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      expect(find.text('هذا الرقم مسجّل مسبقاً'), findsOneWidget);
      expect(
        find.text('سجّل دخولك بكلمة مرورك السابقة أو استعد كلمة المرور.'),
        findsOneWidget,
      );
      await tester.tap(find.text('تسجيل الدخول'));
      expect(tapped, isTrue);
    });
  });
}
