import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../../core/database/saved_pages.dart';
import '../../../core/security/cloud_session.dart';
import '../../../core/services/cloud_error_text.dart';

/// حالات طلب المحل كما يعرّفها الخادم.
abstract final class ShopRequestStatus {
  static const pending = 'pending';
  static const accepted = 'accepted';
  static const declined = 'declined';
  static const completed = 'completed';
  static const cancelled = 'cancelled';

  /// Only on this device: waiting for a connection, or refused by the server.
  static const queued = 'queued';
  static const unsent = 'unsent';

  static String label(String status) => switch (status) {
    pending => 'قيد الانتظار',
    accepted => 'مقبول',
    declined => 'مرفوض',
    completed => 'مكتمل',
    cancelled => 'ملغى',
    queued => 'بانتظار الإرسال',
    unsent => 'لم يُرسل',
    _ => status,
  };

  static bool isLocal(String status) => status == queued || status == unsent;

  static bool isOpen(String status) =>
      status == pending || status == accepted || isLocal(status);
}

class ShopRequest {
  const ShopRequest({
    required this.id,
    required this.businessCustomerId,
    required this.businessId,
    required this.customerUserId,
    required this.subject,
    required this.status,
    required this.createdAt,
    required this.updatedAt,
  });

  factory ShopRequest.fromMap(Map<String, dynamic> map) => ShopRequest(
    id: map['id'] as String,
    businessCustomerId: map['business_customer_id'] as String,
    businessId: map['business_id'] as String,
    customerUserId: map['customer_user_id'] as String,
    subject: map['subject'] as String? ?? '',
    status: map['status'] as String? ?? ShopRequestStatus.pending,
    createdAt: DateTime.parse(map['created_at'] as String).toLocal(),
    updatedAt: DateTime.parse(map['updated_at'] as String).toLocal(),
  );

  final String id, businessCustomerId, businessId, customerUserId;
  final String subject, status;
  final DateTime createdAt, updatedAt;

  Map<String, dynamic> toMap() => {
    'id': id,
    'business_customer_id': businessCustomerId,
    'business_id': businessId,
    'customer_user_id': customerUserId,
    'subject': subject,
    'status': status,
    'created_at': createdAt.toUtc().toIso8601String(),
    'updated_at': updatedAt.toUtc().toIso8601String(),
  };
}

class ShopMessage {
  const ShopMessage({
    required this.id,
    required this.requestId,
    required this.senderUserId,
    required this.senderWorkspace,
    required this.body,
    required this.createdAt,
    this.statusEvent,
    this.replyToMessageId,
    this.linkedEntryId,
  });

  factory ShopMessage.fromMap(Map<String, dynamic> map) => ShopMessage(
    id: map['id'] as String,
    requestId: map['request_id'] as String,
    senderUserId: map['sender_user_id'] as String,
    senderWorkspace: map['sender_workspace'] as String,
    body: map['body'] as String? ?? '',
    statusEvent: map['status_event'] as String?,
    replyToMessageId: map['reply_to_message_id'] as String?,
    linkedEntryId: map['linked_entry_id'] as String?,
    createdAt: DateTime.parse(map['created_at'] as String).toLocal(),
  );

  final String id, requestId, senderUserId, senderWorkspace, body;
  final String? statusEvent, replyToMessageId, linkedEntryId;
  final DateTime createdAt;

  Map<String, dynamic> toMap() => {
    'id': id,
    'request_id': requestId,
    'sender_user_id': senderUserId,
    'sender_workspace': senderWorkspace,
    'body': body,
    'status_event': statusEvent,
    'reply_to_message_id': replyToMessageId,
    'linked_entry_id': linkedEntryId,
    'created_at': createdAt.toUtc().toIso8601String(),
  };
}

/// ملخص قيد يُرفق بالرسالة أو يُعرض داخلها.
class ShopLinkedEntry {
  const ShopLinkedEntry({
    required this.id,
    required this.entryType,
    required this.direction,
    required this.amount,
    required this.currencyCode,
    required this.description,
    required this.occurredAt,
  });

  factory ShopLinkedEntry.fromMap(Map<String, dynamic> map) => ShopLinkedEntry(
    id: map['id'] as String,
    entryType: map['entry_type'] as String? ?? '',
    direction: map['direction'] as String? ?? 'debit',
    amount: (map['amount'] as num?)?.toDouble() ?? 0,
    currencyCode: (map['currency_code'] as String? ?? '').toUpperCase(),
    description: map['description'] as String? ?? '',
    occurredAt: DateTime.tryParse(
      map['occurred_at'] as String? ?? '',
    )?.toLocal(),
  );

  final String id, entryType, direction, currencyCode, description;
  final double amount;
  final DateTime? occurredAt;

  Map<String, dynamic> toMap() => {
    'id': id,
    'entry_type': entryType,
    'direction': direction,
    'amount': amount,
    'currency_code': currencyCode,
    'description': description,
    'occurred_at': occurredAt?.toUtc().toIso8601String(),
  };

  String get typeLabel => switch (entryType) {
    'debt' => 'دين',
    'payment' => 'سداد',
    'discount' => 'خصم',
    'reversal' => 'عكس',
    'opening_balance' => 'رصيد افتتاحي',
    _ => 'قيد',
  };
}

/// Server access to shop requests and their conversation. A customer's
/// messages are sent from the outbox instead; see `ShopLocalStore`.
///
/// Every command carries a client-generated id, so a retry after a timeout
/// is idempotent on the server instead of creating a duplicate.
class ShopRequestRepository {
  ShopRequestRepository({SupabaseClient? client})
    : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;
  static const _timeout = Duration(seconds: 15);
  static const _uuid = Uuid();

  String? get userId => _client.auth.currentUser?.id;

  static String newId() => _uuid.v4();

  Future<List<ShopRequest>> customerRequests({
    String? businessCustomerId,
  }) async {
    final user = userId;
    if (user == null) throw CloudSessionRequired();
    var query = _client
        .from('shop_requests')
        .select()
        .eq('customer_user_id', user);
    if (businessCustomerId != null) {
      query = query.eq('business_customer_id', businessCustomerId);
    }
    final rows = await query
        .order('updated_at', ascending: false)
        .limit(200)
        .timeout(_timeout);
    return rows.map(ShopRequest.fromMap).toList();
  }

  Future<List<ShopRequest>> merchantRequests(
    String businessId, {
    String? businessCustomerId,
  }) async {
    final owner = userId;
    if (owner == null) throw CloudSessionRequired();
    var query = _client
        .from('shop_requests')
        .select()
        .eq('business_id', businessId);
    if (businessCustomerId != null) {
      query = query.eq('business_customer_id', businessCustomerId);
    }
    final rows = await query
        .order('updated_at', ascending: false)
        .limit(200)
        .timeout(_timeout);
    if (businessCustomerId == null) {
      await SavedPages.write(owner, 'shop_requests:$businessId', {
        'rows': rows,
      });
    }
    return rows.map(ShopRequest.fromMap).toList();
  }

  /// A store's list as last read on this device, or null. The customer's own
  /// requests are kept by ShopLocalStore.
  static Future<List<ShopRequest>?> savedRequests(
    String businessId, {
    String? businessCustomerId,
  }) async {
    final page = await SavedPages.read('shop_requests:$businessId');
    if (page == null) return null;
    return [
      for (final row in SavedPages.rows(page['rows']))
        if (businessCustomerId == null ||
            row['business_customer_id'] == businessCustomerId)
          ShopRequest.fromMap(row),
    ];
  }

  Future<int> merchantOpenCount(String businessId) async {
    final rows = await _client
        .from('shop_requests')
        .select('id')
        .eq('business_id', businessId)
        .eq('status', ShopRequestStatus.pending)
        .limit(100)
        .timeout(_timeout);
    return rows.length;
  }

  Future<ShopRequest?> request(String id) async {
    final row = await _client
        .from('shop_requests')
        .select()
        .eq('id', id)
        .maybeSingle()
        .timeout(_timeout);
    return row == null ? null : ShopRequest.fromMap(row);
  }

  /// Most recent messages a thread loads; older ones are not shown.
  static const int messageWindow = 500;

  /// Returns the newest [messageWindow] messages, oldest first for display.
  /// Fetching newest-first keeps long threads current instead of freezing on
  /// their first [messageWindow] messages.
  Future<List<ShopMessage>> messages(String requestId) async {
    final rows = await _client
        .from('shop_request_messages')
        .select()
        .eq('request_id', requestId)
        .order('created_at', ascending: false)
        .order('id', ascending: false)
        .limit(messageWindow)
        .timeout(_timeout);
    return rows.reversed.map(ShopMessage.fromMap).toList();
  }

  /// The store's side of a conversation as last read on this device, oldest
  /// first, or null.
  static Future<List<ShopMessage>?> savedMessages(String requestId) async {
    final page = await SavedPages.read('shop_thread:$requestId');
    return page == null
        ? null
        : [
            for (final row in SavedPages.rows(page['rows']))
              ShopMessage.fromMap(row),
          ];
  }

  static Future<void> saveMessages(
    String? owner,
    String requestId,
    List<ShopMessage> messages,
  ) => SavedPages.write(owner, 'shop_thread:$requestId', {
    'rows': [for (final m in messages) m.toMap()],
  });

  Future<Map<String, ShopLinkedEntry>> entriesByIds(
    Iterable<String> ids,
  ) async {
    final unique = ids.toSet().toList();
    if (unique.isEmpty) return const {};
    final rows = await _client
        .from('ledger_entries')
        .select(
          'id, entry_type, direction, amount, currency_code, description, occurred_at',
        )
        .inFilter('id', unique)
        .timeout(_timeout);
    return {
      for (final row in rows) row['id'] as String: ShopLinkedEntry.fromMap(row),
    };
  }

  /// Recent server entries of the relationship, used to attach an entry.
  Future<List<ShopLinkedEntry>> recentEntries(String businessCustomerId) async {
    final rows = await _client
        .from('ledger_entries')
        .select(
          'id, entry_type, direction, amount, currency_code, description, occurred_at',
        )
        .eq('business_customer_id', businessCustomerId)
        .order('occurred_at', ascending: false)
        .limit(40)
        .timeout(_timeout);
    return rows.map(ShopLinkedEntry.fromMap).toList();
  }

  Future<void> sendMessage({
    required String requestId,
    required String messageId,
    required String workspace,
    required String body,
    String? replyTo,
    String? entryId,
  }) async {
    await _client
        .rpc(
          'send_shop_chat_message',
          params: {
            'p_request_id': requestId,
            'p_message_id': messageId,
            'p_workspace': workspace,
            'p_body': body.trim(),
            'p_reply_to': replyTo,
            'p_entry_id': entryId,
          },
        )
        .timeout(_timeout);
  }

  Future<void> changeStatus({
    required String requestId,
    required String messageId,
    required String workspace,
    required String status,
    required String body,
  }) async {
    await _client
        .rpc(
          'send_shop_message',
          params: {
            'p_request_id': requestId,
            'p_message_id': messageId,
            'p_workspace': workspace,
            'p_body': body.trim(),
            'p_status': status,
          },
        )
        .timeout(_timeout);
  }

  /// Why the server refused a queued message.
  static String sendErrorText(Object error) =>
      error is PostgrestException && error.code == '42501'
      ? 'لم يعد حسابك مرتبطًا بهذا المحل، فلا يمكن مراسلته.'
      : errorText(error);

  static String errorText(Object error) => cloudErrorText(
    error,
    known: const {
      'Too many messages':
          'أرسلت رسائل كثيرة خلال دقيقة. انتظر قليلًا ثم أعد المحاولة.',
      'Invalid request transition':
          'تغيّرت حالة الطلب ولم يعد هذا الإجراء متاحًا. حدّث الصفحة.',
      'Invalid message': 'الرسالة فارغة أو أطول من 2000 حرف.',
      'Reply outside conversation':
          'الرسالة التي ترد عليها ليست في هذه المحادثة.',
      'Entry outside conversation': 'القيد المرفق لا يخص حساب هذا العميل.',
      'Message identifier conflict': 'تعارض في إرسال الرسالة. أعد المحاولة.',
      'Message reference conflict': 'تعارض في إرسال الرسالة. أعد المحاولة.',
      'Request scope mismatch': 'هذا الطلب لا يخص الحساب المحدد.',
    },
  );
}
