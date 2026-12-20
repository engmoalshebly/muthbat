import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/services/cloud_error_text.dart';
import 'package:muthbat/features/subscription/data/subscription_repository.dart';
import 'package:muthbat/features/subscription/presentation/choose_plan_sheet.dart';
import 'package:muthbat/features/subscription/presentation/plan_gate.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  final freeEnforced = PlanAccess.fromMap({
    'plan_code': 'free',
    'plan_name_ar': 'مجاني',
    'enforced': true,
    'features': {
      'automation': false,
      'advanced_accounting': false,
      'statement_watermark': true,
    },
    'required_plans': {'automation': 'merchant', 'advanced_accounting': 'pro'},
  });

  group('PlanAccess', () {
    test('reads features and the plan that opens each', () {
      expect(freeEnforced.allows('automation'), isFalse);
      expect(freeEnforced.allows('advanced_accounting'), isFalse);
      expect(freeEnforced.requiredPlanFor('automation'), 'merchant');
      expect(freeEnforced.requiredPlanFor('advanced_accounting'), 'pro');
    });

    test('anything unknown counts as open, like on the server', () {
      expect(freeEnforced.allows('something_new'), isTrue);
      expect(PlanAccess.open.allows('automation'), isTrue);
      expect(
        PlanAccess.fromMap(const {}).allows('advanced_accounting'),
        isTrue,
      );
    });
  });

  test('a refused feature gets its own message', () {
    final text = cloudErrorText(
      const PostgrestException(
        message: 'plan_feature_unavailable',
        code: 'PLN01',
      ),
    );
    expect(text, contains('غير متاحة في خطة المتجر'));
  });

  Widget host(Widget child) => MaterialApp(
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );

  testWidgets('the upgrade prompt names the plan and leads the owner on', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(
        UpgradePromptSheet(
          feature: PlanFeature.advancedAccounting,
          access: freeEnforced,
          canUpgrade: true,
        ),
      ),
    );
    expect(find.text('المحاسبة المتقدمة متاحة من خطة محترف'), findsOneWidget);
    expect(find.text('الترقية إلى محترف'), findsOneWidget);
  });

  testWidgets('team members are told the owner upgrades', (tester) async {
    await tester.pumpWidget(
      host(
        UpgradePromptSheet(
          feature: PlanFeature.automation,
          access: freeEnforced,
          canUpgrade: false,
        ),
      ),
    );
    expect(find.textContaining('مالك المتجر'), findsOneWidget);
    expect(find.text('الترقية إلى تاجر'), findsNothing);
  });

  testWidgets('choosing a plan shows the yearly saving and the wallet state', (
    tester,
  ) async {
    const plan = PlanOption(
      code: 'merchant',
      nameAr: 'تاجر',
      limits: PlanLimits(),
      usdMonth: 1,
      usdQuarter: 2.7,
      usdYear: 10,
    );
    await tester.pumpWidget(
      host(
        const ChoosePlanSheet(
          plan: plan,
          renewing: false,
          walletsAvailable: false,
        ),
      ),
    );
    expect(find.text('الاشتراك في خطة تاجر'), findsOneWidget);
    expect(find.text('وفّر 17٪'), findsOneWidget);
    expect(find.text('وفّر 10٪'), findsOneWidget);
    expect(find.text('10\$ • سنة'), findsOneWidget);
    expect(find.text('يتوفر قريبًا. استخدم كود التفعيل الآن.'), findsOneWidget);
  });
}
