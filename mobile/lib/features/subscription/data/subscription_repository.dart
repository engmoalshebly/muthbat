import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/database/app_database.dart';
import '../../../core/database/saved_pages.dart';
import '../../../core/services/cloud_error_text.dart';

/// Limits of a plan. A null count means unlimited.
class PlanLimits {
  const PlanLimits({
    this.customers,
    this.statementsPerMonth,
    this.currencies,
    this.businesses,
    this.storageMb,
    this.automation = true,
    this.advancedAccounting = true,
    this.statementWatermark = false,
  });

  factory PlanLimits.fromMap(Map<String, dynamic>? map) {
    final m = map ?? const <String, dynamic>{};
    int? count(String key) => (m[key] as num?)?.toInt();
    bool flag(String key, bool fallback) =>
        m[key] is bool ? m[key] as bool : fallback;
    return PlanLimits(
      customers: count('customers'),
      statementsPerMonth: count('statements_per_month'),
      currencies: count('currencies'),
      businesses: count('businesses'),
      storageMb: count('storage_mb'),
      automation: flag('automation', true),
      advancedAccounting: flag('advanced_accounting', true),
      statementWatermark: flag('statement_watermark', false),
    );
  }

  final int? customers, statementsPerMonth, currencies, businesses, storageMb;
  final bool automation, advancedAccounting, statementWatermark;
}

class BusinessUsage {
  const BusinessUsage({
    required this.businessId,
    required this.businessName,
    required this.customers,
    required this.statementsThisMonth,
    required this.currencies,
    required this.storageMb,
  });

  factory BusinessUsage.fromMap(Map<String, dynamic> m) => BusinessUsage(
    businessId: m['business_id'] as String,
    businessName: m['business_name'] as String? ?? '',
    customers: (m['customers'] as num?)?.toInt() ?? 0,
    statementsThisMonth: (m['statements_this_month'] as num?)?.toInt() ?? 0,
    currencies: (m['currencies'] as num?)?.toInt() ?? 1,
    storageMb: (m['storage_mb'] as num?)?.toDouble() ?? 0,
  );

  final String businessId, businessName;
  final int customers, statementsThisMonth, currencies;
  final double storageMb;
}

class PlanOption {
  const PlanOption({
    required this.code,
    required this.nameAr,
    required this.limits,
    this.usdMonth,
    this.usdQuarter,
    this.usdYear,
  });

  factory PlanOption.fromMap(Map<String, dynamic> m) {
    final usd = (m['prices'] as Map?)?['USD'] as Map?;
    return PlanOption(
      code: m['code'] as String,
      nameAr: m['name_ar'] as String? ?? m['code'] as String,
      limits: PlanLimits.fromMap(
        Map<String, dynamic>.from(m['limits'] as Map? ?? const {}),
      ),
      usdMonth: (usd?['month'] as num?)?.toDouble(),
      usdQuarter: (usd?['quarter'] as num?)?.toDouble(),
      usdYear: (usd?['year'] as num?)?.toDouble(),
    );
  }

  final String code, nameAr;
  final PlanLimits limits;
  final double? usdMonth, usdQuarter, usdYear;

  double? usdFor(String period) => switch (period) {
    'month' => usdMonth,
    'quarter' => usdQuarter,
    'year' => usdYear,
    _ => null,
  };

  bool get isFree => usdMonth == null || usdMonth == 0;
}

/// What `public.my_subscription()` returns for the signed-in owner.
class SubscriptionStatus {
  const SubscriptionStatus({
    required this.planCode,
    required this.planNameAr,
    required this.limits,
    required this.enforced,
    required this.usage,
    required this.plans,
    this.source,
    this.periodEnd,
    this.inGrace = false,
    this.graceEndsAt,
    this.activeBusinesses = 0,
  });

  factory SubscriptionStatus.fromMap(Map<String, dynamic> m) {
    DateTime? date(String key) =>
        DateTime.tryParse(m[key] as String? ?? '')?.toLocal();
    List<Map<String, dynamic>> list(String key) => [
      for (final item in (m[key] as List? ?? const []))
        Map<String, dynamic>.from(item as Map),
    ];
    return SubscriptionStatus(
      planCode: m['plan_code'] as String? ?? 'free',
      planNameAr: m['plan_name_ar'] as String? ?? '',
      limits: PlanLimits.fromMap(
        Map<String, dynamic>.from(m['limits'] as Map? ?? const {}),
      ),
      enforced: m['enforced'] == true,
      source: m['source'] as String?,
      periodEnd: date('current_period_end'),
      inGrace: m['in_grace'] == true,
      graceEndsAt: date('grace_ends_at'),
      activeBusinesses: (m['active_businesses'] as num?)?.toInt() ?? 0,
      usage: list('usage').map(BusinessUsage.fromMap).toList(),
      plans: list('plans').map(PlanOption.fromMap).toList(),
    );
  }

  final String planCode, planNameAr;
  final PlanLimits limits;
  final bool enforced, inGrace;
  final String? source;
  final DateTime? periodEnd, graceEndsAt;
  final int activeBusinesses;
  final List<BusinessUsage> usage;
  final List<PlanOption> plans;

  bool get isFounder => planCode == 'founder';
}

/// A wallet the team receives transfers on.
class PaymentMethod {
  const PaymentMethod({
    required this.code,
    required this.nameAr,
    required this.accountName,
    required this.accountNumber,
    this.instructions,
  });

  factory PaymentMethod.fromMap(Map<String, dynamic> m) => PaymentMethod(
    code: m['code'] as String,
    nameAr: m['name_ar'] as String? ?? m['code'] as String,
    accountName: m['account_name'] as String? ?? '',
    accountNumber: m['account_number'] as String? ?? '',
    instructions: m['instructions_ar'] as String?,
  );

  final String code, nameAr, accountName, accountNumber;
  final String? instructions;
}

class PaymentRequest {
  const PaymentRequest({
    required this.id,
    required this.planCode,
    required this.billingPeriod,
    required this.methodCode,
    required this.amount,
    required this.currencyCode,
    required this.transferReference,
    required this.status,
    required this.createdAt,
    this.reviewNote,
    this.grantedUntil,
  });

  factory PaymentRequest.fromMap(Map<String, dynamic> m) => PaymentRequest(
    id: m['id'] as String,
    planCode: m['plan_code'] as String,
    billingPeriod: m['billing_period'] as String,
    methodCode: m['method_code'] as String,
    amount: (m['amount'] as num).toDouble(),
    currencyCode: m['currency_code'] as String,
    transferReference: m['transfer_reference'] as String,
    status: m['status'] as String,
    createdAt: DateTime.parse(m['created_at'] as String).toLocal(),
    reviewNote: m['review_note'] as String?,
    grantedUntil: DateTime.tryParse(
      m['granted_until'] as String? ?? '',
    )?.toLocal(),
  );

  final String id, planCode, billingPeriod, methodCode, currencyCode;
  final String transferReference, status;
  final double amount;
  final DateTime createdAt;
  final String? reviewNote;
  final DateTime? grantedUntil;

  bool get isPending => status == 'pending';

  String get statusLabel => switch (status) {
    'pending' => 'بانتظار التحقق',
    'approved' => 'تم التفعيل',
    'rejected' => 'مرفوض',
    'cancelled' => 'ملغى',
    _ => status,
  };
}

/// Outcome of redeeming a code; [error] is null on success.
class RedeemResult {
  const RedeemResult({this.error, this.planCode, this.periodEnd, this.days});

  factory RedeemResult.fromMap(Map<String, dynamic> m) => m['ok'] == true
      ? RedeemResult(
          planCode: m['plan_code'] as String?,
          periodEnd: DateTime.tryParse(
            m['current_period_end'] as String? ?? '',
          )?.toLocal(),
          days: (m['days'] as num?)?.toInt(),
        )
      : RedeemResult(error: m['error'] as String? ?? 'invalid_code');

  final String? error, planCode;
  final DateTime? periodEnd;
  final int? days;

  bool get ok => error == null;

  String get errorText => switch (error) {
    'already_redeemed' => 'هذا الكود مستخدم من قبل. تواصل مع البائع.',
    'already_redeemed_by_you' =>
      'استخدمت هذا الكود من قبل، وأُضيفت مدته إلى اشتراكك.',
    'code_expired' => 'انتهت صلاحية هذا الكود. تواصل مع البائع.',
    'founder_active' =>
      'خطتك الحالية تشمل كل الميزات، فلا حاجة لاستخدام الكود الآن. احتفظ به لوقت لاحق.',
    'higher_plan_active' =>
      'لديك خطة أعلى سارية حاليًا، فلا يمكن استبدالها بخطة أقل. احتفظ بالكود لوقت لاحق.',
    _ => 'الكود غير صحيح. تأكد من كتابته كما هو على البطاقة.',
  };
}

/// Display names of the public plans, for messages that only carry a code.
String planDisplayName(String? code) => switch (code) {
  'free' => 'المجانية',
  'merchant' => 'تاجر',
  'pro' => 'محترف',
  'wholesale' => 'جملة وفروع',
  'founder' => 'المؤسسون',
  _ => code ?? '',
};

/// What a store's plan includes, as `public.business_plan()` returns it.
/// Any member of the store can read it, not only the owner.
class PlanAccess {
  const PlanAccess({
    required this.planCode,
    required this.planNameAr,
    required this.enforced,
    required this.features,
    required this.requiredPlans,
  });

  /// Everything open: used until the plan is known, and offline.
  static const open = PlanAccess(
    planCode: '',
    planNameAr: '',
    enforced: false,
    features: {},
    requiredPlans: {},
  );

  factory PlanAccess.fromMap(Map<String, dynamic> m) => PlanAccess(
    planCode: m['plan_code'] as String? ?? '',
    planNameAr: m['plan_name_ar'] as String? ?? '',
    enforced: m['enforced'] == true,
    features: {
      for (final e in (m['features'] as Map? ?? const {}).entries)
        if (e.value is bool) e.key as String: e.value as bool,
    },
    requiredPlans: {
      for (final e in (m['required_plans'] as Map? ?? const {}).entries)
        if (e.value is String) e.key as String: e.value as String,
    },
  );

  final String planCode, planNameAr;
  final bool enforced;
  final Map<String, bool> features;
  final Map<String, String> requiredPlans;

  /// A missing feature counts as allowed, like on the server.
  bool allows(String feature) => features[feature] ?? true;

  String? requiredPlanFor(String feature) => requiredPlans[feature];
}

String periodLabel(String period) => switch (period) {
  'month' => 'شهر',
  'quarter' => '3 أشهر',
  'year' => 'سنة',
  _ => period,
};

class SubscriptionRepository {
  SubscriptionRepository({SupabaseClient? client})
    : _client = client ?? Supabase.instance.client;
  final SupabaseClient _client;

  Future<SubscriptionStatus> load() async {
    final owner = AppDatabase.instance.accountId;
    final data = await _client
        .rpc('my_subscription')
        .timeout(const Duration(seconds: 15));
    final map = Map<String, dynamic>.from(data as Map);
    await SavedPages.write(owner, 'my_plan', map);
    return SubscriptionStatus.fromMap(map);
  }

  /// The plan as last read on this device. Wallet numbers are never kept:
  /// an old one could receive someone's money.
  static Future<SubscriptionStatus?> saved() async {
    final map = await SavedPages.read('my_plan');
    return map == null ? null : SubscriptionStatus.fromMap(map);
  }

  static Future<PlanAccess?> savedBusinessPlan(String serverBusinessId) async {
    final map = await SavedPages.read('business_plan:$serverBusinessId');
    return map == null ? null : PlanAccess.fromMap(map);
  }

  /// [serverBusinessId] is the store's id on the server.
  Future<PlanAccess> businessPlan(String serverBusinessId) async {
    final owner = AppDatabase.instance.accountId;
    final data = await _client
        .rpc('business_plan', params: {'p_business_id': serverBusinessId})
        .timeout(const Duration(seconds: 15));
    final map = Map<String, dynamic>.from(data as Map);
    await SavedPages.write(owner, 'business_plan:$serverBusinessId', map);
    return PlanAccess.fromMap(map);
  }

  Future<RedeemResult> redeemCode(String code) async {
    final data = await _client
        .rpc('redeem_activation_code', params: {'p_code': code.trim()})
        .timeout(const Duration(seconds: 15));
    return RedeemResult.fromMap(Map<String, dynamic>.from(data as Map));
  }

  Future<List<PaymentMethod>> paymentMethods() async {
    final rows = await _client
        .from('subscription_payment_methods')
        .select()
        .order('sort_order')
        .timeout(const Duration(seconds: 15));
    return rows.map(PaymentMethod.fromMap).toList();
  }

  Future<List<PaymentRequest>> payments() async {
    final rows = await _client
        .from('subscription_payment_requests')
        .select()
        .order('created_at', ascending: false)
        .limit(20)
        .timeout(const Duration(seconds: 15));
    return rows.map(PaymentRequest.fromMap).toList();
  }

  /// [clientRequestId] stays the same across retries of one submission.
  Future<String> submitPayment({
    required String planCode,
    required String billingPeriod,
    required String methodCode,
    required double amount,
    required String currencyCode,
    required String transferReference,
    required String clientRequestId,
    String? note,
  }) async {
    final id = await _client
        .rpc(
          'submit_subscription_payment',
          params: {
            'p_plan_code': planCode,
            'p_billing_period': billingPeriod,
            'p_method_code': methodCode,
            'p_amount': amount,
            'p_currency_code': currencyCode,
            'p_transfer_reference': transferReference.trim(),
            'p_client_request_id': clientRequestId,
            if (note != null && note.trim().isNotEmpty)
              'p_payer_note': note.trim(),
          },
        )
        .timeout(const Duration(seconds: 15));
    return id as String;
  }

  Future<bool> cancelPayment(String id) async {
    final done = await _client
        .rpc('cancel_subscription_payment', params: {'p_request_id': id})
        .timeout(const Duration(seconds: 15));
    return done == true;
  }

  static String errorText(Object e) => cloudErrorText(
    e,
    known: const {
      'Transfer reference already used':
          'رقم العملية هذا مسجل من قبل. تأكد منه أو تواصل مع الدعم.',
      'Too many pending payments':
          'لديك طلبات دفع تنتظر التحقق. انتظر مراجعتها قبل إرسال طلب جديد.',
      'Daily request limit reached': 'بلغت حد الطلبات اليوم. حاول غدًا.',
      'Payment method unavailable': 'هذه المحفظة غير متاحة الآن. اختر غيرها.',
      'Rate limit exceeded': 'محاولات كثيرة. انتظر ساعة ثم أعد المحاولة.',
      'founder_active': 'خطتك الحالية تشمل كل الميزات، فلا حاجة للدفع الآن.',
      'higher_plan_active':
          'لديك خطة أعلى سارية حاليًا، فلا يمكن التبديل إلى خطة أقل قبل انتهائها.',
    },
  );
}
