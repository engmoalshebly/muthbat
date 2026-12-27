import '../../../ratings/ratings_repository.dart';
import '../../../../core/formatting/entry_description.dart';

// نماذج بيانات شاشة العميل من عروض Supabase العامة المحمية بالصلاحيات.

/// ملخص علاقة العميل بمحل واحد بعملة واحدة (صف من عرض customer_business_summary)
class CustomerBusinessSummary {
  Map<String, dynamic> toMap() => {
    'business_customer_id': businessCustomerId,
    'business_id': businessId,
    'business_name': businessName,
    'business_type': businessType,
    'currency_code': currencyCode,
    'current_balance': currentBalance,
    'entry_count': entryCount,
    'last_entry_at': lastEntryAt,
  };
  final String businessCustomerId;
  final String businessId;
  final String businessName;
  final String? businessType;
  final String currencyCode;
  final double
  currentBalance; // موجب = على العميل (مستحق عليه)، سالب = له مبلغ مقدم
  final int entryCount;
  final String? lastEntryAt;

  const CustomerBusinessSummary({
    required this.businessCustomerId,
    required this.businessId,
    required this.businessName,
    this.businessType,
    required this.currencyCode,
    required this.currentBalance,
    required this.entryCount,
    this.lastEntryAt,
  });

  factory CustomerBusinessSummary.fromMap(Map<String, dynamic> map) {
    return CustomerBusinessSummary(
      businessCustomerId: map['business_customer_id'] as String,
      businessId: map['business_id'] as String,
      businessName: map['business_name'] as String? ?? 'محل تجاري',
      businessType: map['business_type'] as String?,
      currencyCode: (map['currency_code'] as String?)?.toUpperCase() ?? 'YER',
      currentBalance: (map['current_balance'] as num?)?.toDouble() ?? 0.0,
      entryCount: (map['entry_count'] as num?)?.toInt() ?? 0,
      lastEntryAt: map['last_entry_at'] as String?,
    );
  }
}

/// طلب ربط حساب معلق موجه للعميل (صف من customer_link_requests)
class CustomerLinkRequestModel {
  Map<String, dynamic> toMap() => {
    'id': id,
    'status': status,
    'created_at': createdAt,
    'business_name': businessName,
    'business_city': businessCity,
    'business_type': businessType,
    'business_logo_path': businessLogoPath,
    'business_rating': businessRating?.toMap(),
  };
  final String id;
  final String status;
  final String? createdAt;
  final String businessName;
  final String? businessCity;
  final String? businessType;
  final String? businessLogoPath;

  /// Null while too few customers rated the store.
  final StoreRating? businessRating;
  final String localDisplayName;

  const CustomerLinkRequestModel({
    required this.id,
    required this.status,
    this.createdAt,
    required this.businessName,
    this.businessCity,
    this.businessType,
    this.businessLogoPath,
    this.businessRating,
    required this.localDisplayName,
  });

  factory CustomerLinkRequestModel.fromMap(Map<String, dynamic> map) {
    final bc = map['business_customers'] as Map<String, dynamic>?;
    final biz = bc?['businesses'] as Map<String, dynamic>?;
    return CustomerLinkRequestModel(
      id: map['id'] as String,
      status: map['status'] as String? ?? 'pending',
      createdAt: map['created_at'] as String?,
      businessName:
          map['business_name'] as String? ??
          biz?['name'] as String? ??
          'محل تجاري',
      businessCity: map['business_city'] as String? ?? biz?['city'] as String?,
      businessType: map['business_type'] as String?,
      businessLogoPath: map['business_logo_path'] as String?,
      businessRating: StoreRating.fromMap(map['business_rating']),
      localDisplayName: bc?['local_display_name'] as String? ?? '',
    );
  }
}

/// قيد مالي بانتظار تأكيد العميل (صف من عرض ledger_timeline)
class CustomerPendingEntry {
  Map<String, dynamic> toMap() => {
    'id': id,
    'business_customer_id': businessCustomerId,
    'entry_type': entryType,
    'direction': direction,
    'amount': amount,
    'currency_code': currencyCode,
    'description': description,
    'occurred_at': occurredAt,
  };
  final String id;
  final String businessCustomerId;
  final String entryType; // 'debt', 'payment', 'discount', ...
  final String direction; // 'debit', 'credit'
  final double amount;
  final String currencyCode;
  final String description;
  final String occurredAt;

  const CustomerPendingEntry({
    required this.id,
    required this.businessCustomerId,
    required this.entryType,
    required this.direction,
    required this.amount,
    required this.currencyCode,
    required this.description,
    required this.occurredAt,
  });

  factory CustomerPendingEntry.fromMap(Map<String, dynamic> map) {
    return CustomerPendingEntry(
      id: map['id'] as String,
      businessCustomerId: map['business_customer_id'] as String,
      entryType: map['entry_type'] as String? ?? 'debt',
      direction: map['direction'] as String? ?? 'debit',
      amount: (map['amount'] as num?)?.toDouble() ?? 0.0,
      currencyCode: (map['currency_code'] as String?)?.toUpperCase() ?? 'YER',
      description: readableEntryDescription(map['description']),
      occurredAt: map['occurred_at'] as String? ?? '',
    );
  }
}
