import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/core/config/legal_support_config.dart';
import 'package:muthbat/features/support/data/darai_chat_client.dart';
import 'package:muthbat/shared/widgets/legal_support_sheets.dart';

Widget _wrapRtl(Widget child) {
  return MaterialApp(
    theme: AppTheme.lightTheme,
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(body: child),
    ),
  );
}

void main() {
  group('LegalSupportConfig', () {
    test('provides default GitHub Pages legal URLs and support email', () {
      final values = LegalSupportConfig.resolve();
      expect(
        values.privacyPolicyUrl,
        'https://engmoalshebly.github.io/muthbat/privacy/',
      );
      expect(
        values.termsOfUseUrl,
        'https://engmoalshebly.github.io/muthbat/terms/',
      );
      expect(
        values.accountDeletionUrl,
        'https://engmoalshebly.github.io/muthbat/account-deletion/',
      );
      expect(
        values.statementVerifyUrl,
        'https://engmoalshebly.github.io/muthbat/verify/',
      );
      expect(LegalSupportConfig.legalDocumentVersion, isNotEmpty);
      expect(values.supportEmail, 'support@muthbat.app');
      expect(values.supportWhatsApp, isEmpty);
    });

    test('normalizes custom baseUrl, explicit overrides, and non-https fallbacks', () {
      final values = LegalSupportConfig.resolve(
        baseUrl: 'https://muthbat.example.com/',
        privacyPolicyUrl: 'https://legal.example.com/privacy',
        termsOfUseUrl: 'http://insecure.example.com/terms',
        supportEmail: ' care@muthbat.example.com ',
        supportWhatsApp: '+967 777-000-111',
      );
      expect(values.privacyPolicyUrl, 'https://legal.example.com/privacy');
      expect(values.termsOfUseUrl, 'https://muthbat.example.com/terms/');
      expect(
        values.accountDeletionUrl,
        'https://muthbat.example.com/account-deletion/',
      );
      expect(
        values.statementVerifyUrl,
        'https://muthbat.example.com/verify/',
      );
      expect(values.supportEmail, 'care@muthbat.example.com');
      expect(values.supportWhatsApp, '967777000111');
    });
  });

  group('TermsConsentCheckbox & legal/support sheets', () {
    testWidgets('toggles checkbox, shows errorText, and opens Terms/Privacy sheets', (
      tester,
    ) async {
      bool agreed = false;
      String? error = 'يجب الموافقة على الشروط';

      await tester.pumpWidget(
        _wrapRtl(
          StatefulBuilder(
            builder: (context, setState) => Padding(
              padding: const EdgeInsets.all(16),
              child: TermsConsentCheckbox(
                value: agreed,
                errorText: error,
                onChanged: (v) => setState(() {
                  agreed = v ?? false;
                  error = null;
                }),
              ),
            ),
          ),
        ),
      );

      expect(find.text('شروط الاستخدام'), findsOneWidget);
      expect(find.text('سياسة الخصوصية'), findsOneWidget);
      expect(find.text('يجب الموافقة على الشروط'), findsOneWidget);

      await tester.tap(find.byType(Checkbox));
      await tester.pump();
      expect(agreed, isTrue);
      expect(find.text('يجب الموافقة على الشروط'), findsNothing);

      await tester.tap(find.text('شروط الاستخدام'));
      await tester.pumpAndSettle();
      expect(find.text('1. طبيعة المنصة'), findsOneWidget);
      expect(find.text('فتح النسخة الكاملة على الويب'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();

      await tester.tap(find.text('سياسة الخصوصية'));
      await tester.pumpAndSettle();
      expect(find.text('1. البيانات التي يجمعها التطبيق'), findsOneWidget);
      expect(find.textContaining('إذا وافقت'), findsOneWidget);
      expect(find.text('فتح النسخة الكاملة على الويب'), findsOneWidget);
    });

    testWidgets('openSupportSheet works even when Darai prod channel is absent', (
      tester,
    ) async {
      expect(
        DaraiChatConfig.resolve(
          appEnv: 'prod',
          baseUrl: '',
          cId: '',
          appId: '',
        ),
        isNull,
      );

      await tester.pumpWidget(
        _wrapRtl(
          Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => openSupportSheet(context),
                child: const Text('فتح الدعم'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('فتح الدعم'));
      await tester.pumpAndSettle();

      expect(find.text('التواصل مع الدعم'), findsOneWidget);
      expect(find.text('مراسلة الدعم عبر البريد'), findsOneWidget);
      expect(find.text('نسخ بريد الدعم'), findsOneWidget);
      expect(find.text('support@muthbat.app'), findsNWidgets(2));
    });
  });
}
