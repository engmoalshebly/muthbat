import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/services/cloud_error_text.dart';
import 'package:muthbat/core/sync/sync_engine.dart';
import 'package:muthbat/features/subscription/data/subscription_repository.dart';
import 'package:muthbat/features/subscription/presentation/my_plan_screen.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  final serverReply = <String, dynamic>{
    'plan_code': 'free',
    'plan_name_ar': 'مجاني',
    'limits': {
      'customers': 50,
      'statements_per_month': 5,
      'currencies': 2,
      'businesses': 1,
      'storage_mb': 100,
      'automation': false,
      'advanced_accounting': false,
      'statement_watermark': true,
    },
    'enforced': true,
    'subscribed_plan_code': 'merchant',
    'source': 'manual',
    'current_period_end': '2026-11-01T00:00:00+00:00',
    'in_grace': false,
    'grace_ends_at': '2026-11-08T00:00:00+00:00',
    'active_businesses': 1,
    'usage': [
      {
        'business_id': 'b1',
        'business_name': 'بقالة',
        'customers': 42,
        'statements_this_month': 5,
        'currencies': 2,
        'storage_mb': 12.4,
      },
    ],
    'plans': [
      {'code': 'free', 'name_ar': 'مجاني', 'limits': {'customers': 50}, 'prices': {}},
      {
        'code': 'pro',
        'name_ar': 'محترف',
        'limits': {'customers': null},
        'prices': {
          'USD': {'month': 3, 'year': 30},
        },
      },
    ],
  };

  test('the server reply is read with nulls meaning unlimited', () {
    final s = SubscriptionStatus.fromMap(serverReply);
    expect(s.planCode, 'free');
    expect(s.enforced, isTrue);
    expect(s.limits.customers, 50);
    expect(s.limits.automation, isFalse);
    expect(s.limits.statementWatermark, isTrue);
    expect(s.usage.single.customers, 42);
    expect(s.usage.single.storageMb, 12.4);
    expect(s.plans.first.isFree, isTrue);
    expect(s.plans.last.limits.customers, isNull);
    expect(s.plans.last.usdMonth, 3);
    expect(s.isFounder, isFalse);
  });

  test('a founder reply with missing keys does not throw', () {
    final s = SubscriptionStatus.fromMap({'plan_code': 'founder', 'limits': {}});
    expect(s.isFounder, isTrue);
    expect(s.enforced, isFalse);
    expect(s.limits.customers, isNull);
    expect(s.usage, isEmpty);
  });

  test('a plan limit is final and has an Arabic message', () {
    const error = PostgrestException(
      message: 'plan_limit_reached',
      code: 'PLN01',
    );
    expect(classifySyncError(error).kind, SyncErrorClass.permanent);
    expect(cloudErrorText(error), contains('حد خطتك'));
  });

  test('a quarter price is read and offered per period', () {
    final plan = PlanOption.fromMap({
      'code': 'pro',
      'name_ar': 'محترف',
      'limits': {},
      'prices': {
        'USD': {'month': 3, 'quarter': 9, 'year': 30},
      },
    });
    expect(plan.usdFor('month'), 3);
    expect(plan.usdFor('quarter'), 9);
    expect(plan.usdFor('year'), 30);
    expect(plan.usdFor('week'), isNull);
  });

  test('a redeem reply is read as success or a known refusal', () {
    final ok = RedeemResult.fromMap({
      'ok': true,
      'plan_code': 'merchant',
      'current_period_end': '2027-01-20T00:00:00+00:00',
      'days': 30,
    });
    expect(ok.ok, isTrue);
    expect(ok.days, 30);
    final used = RedeemResult.fromMap({'ok': false, 'error': 'already_redeemed'});
    expect(used.ok, isFalse);
    expect(used.errorText, contains('مستخدم'));
    final unknown = RedeemResult.fromMap({'ok': false});
    expect(unknown.errorText, contains('غير صحيح'));
  });

  test('a payment request row is read with its status', () {
    final r = PaymentRequest.fromMap({
      'id': 'p1',
      'plan_code': 'pro',
      'billing_period': 'quarter',
      'method_code': 'jaib',
      'amount': 4500,
      'currency_code': 'YER',
      'transfer_reference': 'TX-1',
      'status': 'pending',
      'created_at': '2026-12-20T10:00:00+00:00',
    });
    expect(r.isPending, isTrue);
    expect(r.statusLabel, 'بانتظار التحقق');
    expect(periodLabel(r.billingPeriod), '3 أشهر');
  });

  test('a reused transfer reference has an Arabic explanation', () {
    const error = PostgrestException(
      message: 'Transfer reference already used',
      code: '23505',
    );
    expect(SubscriptionRepository.errorText(error), contains('رقم العملية'));
  });

  testWidgets('a meter shows used of limit, or unlimited', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              UsageMeter(label: 'العملاء', used: 42, limit: 50),
              UsageMeter(label: 'العملات', used: 3, limit: null),
            ],
          ),
        ),
      ),
    );
    expect(find.text('42 من 50'), findsOneWidget);
    expect(find.text('3 • بلا حد'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
  });
}
