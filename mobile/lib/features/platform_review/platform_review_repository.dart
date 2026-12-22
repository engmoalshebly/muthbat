import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/database/app_database.dart';
import '../../core/services/cloud_error_text.dart';

DateTime? _time(Object? value) =>
    DateTime.tryParse(value?.toString() ?? '')?.toLocal();

/// Whether a dispute was raised to the platform, and what came of it.
class DisputeEscalation {
  const DisputeEscalation({
    required this.status,
    this.openedBy,
    this.openedAt,
    this.outcome,
    this.availableFrom,
  });

  factory DisputeEscalation.fromMap(Map<String, dynamic> map) =>
      DisputeEscalation(
        status: map['status'] as String? ?? 'none',
        openedBy: map['opened_by'] as String?,
        openedAt: _time(map['opened_at']),
        outcome: map['outcome'] as String?,
        availableFrom: _time(map['available_from']),
      );

  /// none, open or closed.
  final String status;

  /// The side that raised it: customer or merchant.
  final String? openedBy;
  final String? outcome;
  final DateTime? openedAt;

  /// When it may be raised; null when it can't be.
  final DateTime? availableFrom;
}

/// A report the signed-in person sent to the platform.
class AbuseReport {
  const AbuseReport({
    required this.id,
    required this.reason,
    required this.message,
    required this.about,
    required this.createdAt,
    this.outcome,
    this.handledAt,
  });

  factory AbuseReport.fromMap(Map<String, dynamic> map) => AbuseReport(
    id: map['id'] as String,
    reason: map['reason'] as String? ?? 'other',
    message: map['message'] as String? ?? '',
    about: map['about'] as String? ?? '',
    createdAt: _time(map['created_at']) ?? DateTime.now(),
    outcome: map['outcome'] as String?,
    handledAt: _time(map['handled_at']),
  );

  final String id, reason, message, about;
  final DateTime createdAt;
  final String? outcome;
  final DateTime? handledAt;
}

/// What a person asks of the platform itself: reviewing a dispute, reporting
/// abuse, and reading why their store is suspended. Online only.
class PlatformReviewRepository {
  PlatformReviewRepository({SupabaseClient? client}) : _injected = client;
  final SupabaseClient? _injected;
  SupabaseClient get _client => _injected ?? Supabase.instance.client;
  static const _timeout = Duration(seconds: 15);

  static Future<String> _serverId(String id) async =>
      AppDatabase.instance.accountId == null
      ? id
      : await AppDatabase.instance.getServerId(id) ?? id;

  /// The message to the store's members while it is suspended, or null.
  Future<String?> suspensionMessage(String businessId) async {
    final data = await _client
        .rpc(
          'store_suspension',
          params: {'p_business_id': await _serverId(businessId)},
        )
        .timeout(_timeout);
    return data is Map ? data['message'] as String? : null;
  }

  Future<DisputeEscalation> escalation(String disputeId) async {
    final data = await _client
        .rpc(
          'dispute_escalation',
          params: {'p_dispute_id': await _serverId(disputeId)},
        )
        .timeout(_timeout);
    return DisputeEscalation.fromMap(Map<String, dynamic>.from(data as Map));
  }

  Future<void> escalate(String disputeId, String message) async {
    await _client
        .rpc(
          'escalate_dispute',
          params: {
            'p_dispute_id': await _serverId(disputeId),
            'p_message': message.trim(),
          },
        )
        .timeout(_timeout);
  }

  /// [workspace] is the side the person reports from: customer or merchant.
  Future<void> report({
    required String businessCustomerId,
    required String workspace,
    required String reason,
    required String message,
  }) async {
    await _client
        .rpc(
          'report_abuse',
          params: {
            'p_business_customer_id': await _serverId(businessCustomerId),
            'p_workspace': workspace,
            'p_reason': reason,
            'p_message': message.trim(),
          },
        )
        .timeout(_timeout);
  }

  Future<List<AbuseReport>> myReports() async {
    final data = await _client.rpc('my_reports').timeout(_timeout);
    return [
      for (final row in data as List)
        AbuseReport.fromMap(Map<String, dynamic>.from(row as Map)),
    ];
  }

  static String errorText(Object e) => cloudErrorText(
    e,
    known: const {
      'already_escalated': 'رُفع هذا الاعتراض إلى إدارة المنصة من قبل.',
      'too_early': 'لم يحن وقت رفع هذا الاعتراض بعد.',
      'already_reported': 'لديك بلاغ مفتوح عن هذا الطرف. انتظر الرد عليه.',
      'daily_limit': 'بلغت حد البلاغات اليومي (5 بلاغات). حاول غدًا.',
      'not_registered':
          'هذا العميل ليس لديه حساب في التطبيق، فلا يمكن الإبلاغ عنه.',
      'message_required': 'اكتب من 5 إلى 2000 حرف.',
    },
  );
}
