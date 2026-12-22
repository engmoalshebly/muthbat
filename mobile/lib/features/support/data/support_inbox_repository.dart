import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/services/cloud_error_text.dart';

/// One request as the support team sees it.
class SupportInboxItem {
  const SupportInboxItem({
    required this.id,
    required this.kind,
    required this.status,
    required this.message,
    required this.createdAt,
    this.personName,
    this.personPhone,
    this.response,
  });

  factory SupportInboxItem.fromMap(Map<String, dynamic> map) =>
      SupportInboxItem(
        id: map['id'] as String,
        kind: map['kind'] as String,
        status: map['status'] as String,
        message: map['message'] as String? ?? '',
        createdAt: DateTime.parse(map['created_at'] as String).toLocal(),
        personName: map['person_name'] as String?,
        personPhone: map['person_phone'] as String?,
        response: map['response'] as String?,
      );

  final String id, kind, status, message;
  final DateTime createdAt;
  final String? personName, personPhone, response;

  String get kindLabel => switch (kind) {
    'support' => 'دعم فني',
    'data_export' => 'تصدير البيانات',
    'account_deletion' => 'حذف الحساب',
    _ => kind,
  };

  String get statusLabel => switch (status) {
    'pending' => 'بانتظار الرد',
    'in_progress' => 'رُد عليه • بانتظار صاحب الطلب',
    'completed' => 'مكتمل',
    'cancelled' => 'ملغى',
    _ => status,
  };

  bool get isOpen => status == 'pending' || status == 'in_progress';
}

/// The support team's side of `account_service_requests`. The server decides
/// who is on the team; everyone else is refused.
class SupportInboxRepository {
  SupportInboxRepository({SupabaseClient? client}) : _injected = client;
  final SupabaseClient? _injected;
  SupabaseClient get _client => _injected ?? Supabase.instance.client;
  static const _timeout = Duration(seconds: 15);

  Future<bool> isAgent() async =>
      await _client.rpc('is_support_agent').timeout(_timeout) == true;

  Future<List<SupportInboxItem>> load({bool closed = false}) async {
    final rows = await _client
        .rpc('support_inbox', params: {'p_closed': closed})
        .timeout(_timeout);
    return [
      for (final row in rows as List)
        SupportInboxItem.fromMap(Map<String, dynamic>.from(row as Map)),
    ];
  }

  Future<void> answer(String id, String response, {required bool close}) =>
      _client
          .rpc(
            'support_answer',
            params: {
              'p_request_id': id,
              'p_response': response.trim(),
              'p_close': close,
            },
          )
          .timeout(_timeout);

  static String errorText(Object e) => cloudErrorText(
    e,
    known: const {
      'Not authorized': 'صندوق الدعم متاح لفريق الدعم فقط.',
      'Request is already closed': 'أُغلق هذا الطلب من قبل. حدّث القائمة.',
      'Response is too long':
          'مجموع الردود تجاوز 4000 حرف. اختصر الرد، أو اتركه فارغًا لإغلاق الطلب.',
    },
  );
}
