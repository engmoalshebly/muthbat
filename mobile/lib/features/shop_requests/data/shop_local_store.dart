import 'dart:convert';

import '../../../core/database/account_local_store.dart';
import '../../../core/security/cloud_session.dart';
import '../../customer/data/customer_cache.dart';
import '../../customer/data/customer_outbox.dart';
import 'shop_request_repository.dart';

/// A customer's message to a store that has not reached the server yet.
class QueuedShopMessage {
  const QueuedShopMessage({
    required this.actionId,
    required this.requestId,
    required this.body,
    required this.createdAt,
    this.businessCustomerId,
    this.replyTo,
    this.entry,
    this.error,
    this.failed = false,
  });

  final String actionId, requestId, body;
  final DateTime createdAt;

  /// Set on the first message of a request, which creates it.
  final String? businessCustomerId;
  final String? replyTo, error;
  final ShopLinkedEntry? entry;
  final bool failed;
}

typedef ShopThread = ({
  ShopRequest request,
  List<ShopMessage> messages,
  Map<String, ShopLinkedEntry> entries,
});

/// The customer's store conversations on this device: what was last read from
/// the server, and what still waits to be sent. Both work without a connection.
class ShopLocalStore {
  static const kind = 'shop_message';
  static const _list = 'shop_requests_v1';
  static String _thread(String id) => 'shop_thread_v1:$id';

  final _cache = CustomerCache();
  final _outbox = CustomerOutbox();

  /// Null until the requests have been downloaded once.
  Future<List<ShopRequest>?> requests(
    String owner, {
    String? businessCustomerId,
  }) async {
    final saved = await _cache.read(owner, _list);
    if (saved == null) return null;
    return [
      for (final row in saved['rows'] as List)
        if (businessCustomerId == null ||
            (row as Map)['business_customer_id'] == businessCustomerId)
          ShopRequest.fromMap(Map<String, dynamic>.from(row as Map)),
    ];
  }

  /// Replaces the saved requests, or only those of [businessCustomerId] when
  /// no more than that was read; the others then stay as they were.
  Future<void> saveRequests(
    String owner,
    List<ShopRequest> rows, {
    String? businessCustomerId,
  }) async {
    var all = rows;
    if (businessCustomerId != null) {
      final saved = await requests(owner);
      // A part must not pass for the whole list.
      if (saved == null) return;
      all = [
        ...rows,
        ...saved.where((r) => r.businessCustomerId != businessCustomerId),
      ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    }
    await _cache.write(owner, _list, {
      'rows': [for (final row in all) row.toMap()],
    });
  }

  Future<ShopThread?> thread(String owner, String requestId) async {
    final saved = await _cache.read(owner, _thread(requestId));
    if (saved == null) return null;
    Map<String, dynamic> map(Object? value) =>
        Map<String, dynamic>.from(value as Map);
    final entries = [
      for (final e in saved['entries'] as List) ShopLinkedEntry.fromMap(map(e)),
    ];
    return (
      request: ShopRequest.fromMap(map(saved['request'])),
      messages: [
        for (final m in saved['messages'] as List) ShopMessage.fromMap(map(m)),
      ],
      entries: {for (final e in entries) e.id: e},
    );
  }

  Future<void> saveThread(String owner, ShopThread thread) =>
      _cache.write(owner, _thread(thread.request.id), {
        'request': thread.request.toMap(),
        'messages': [for (final m in thread.messages) m.toMap()],
        'entries': [for (final e in thread.entries.values) e.toMap()],
      });

  /// The server no longer shows this request to the account.
  Future<void> removeThread(String owner, String requestId) async {
    final db = await accountLocalDatabase(owner);
    await db.delete(
      'customer_snapshots',
      where: 'cache_key=?',
      whereArgs: [_thread(requestId)],
    );
  }

  /// Messages waiting on this device, oldest first.
  Future<List<QueuedShopMessage>> queued(
    String owner, {
    String? requestId,
  }) async {
    final result = <QueuedShopMessage>[];
    for (final row in await _outbox.list(owner)) {
      final payload = Map<String, dynamic>.from(
        jsonDecode(row['payload'] as String) as Map,
      );
      if (payload['kind'] != kind) continue;
      if (requestId != null && payload['request_id'] != requestId) continue;
      final entry = payload['entry'];
      result.add(
        QueuedShopMessage(
          actionId: row['id'] as String,
          requestId: payload['request_id'] as String,
          body: payload['body'] as String,
          businessCustomerId: payload['business_customer_id'] as String?,
          replyTo: payload['reply_to'] as String?,
          entry: entry is Map
              ? ShopLinkedEntry.fromMap(Map<String, dynamic>.from(entry))
              : null,
          createdAt: DateTime.parse(row['created_at'] as String).toLocal(),
          failed: row['status'] == 'failed',
          error: row['error'] as String?,
        ),
      );
    }
    return result;
  }

  /// Keeps the message until the server has it. Its id never changes, so a
  /// repeated send cannot create it twice.
  Future<void> enqueue(
    String owner, {
    required String requestId,
    required String messageId,
    required String body,
    String? businessCustomerId,
    String? replyTo,
    ShopLinkedEntry? entry,
  }) => _outbox.enqueue(owner, {
    'kind': kind,
    'target_id': messageId,
    'request_id': requestId,
    'body': body.trim(),
    'business_customer_id': ?businessCustomerId,
    'reply_to': ?replyTo,
    'entry': ?entry?.toMap(),
  });

  /// Requests written here that the server does not know yet.
  static List<ShopRequest> newRequests(
    List<QueuedShopMessage> queue, {
    required String owner,
    String? businessCustomerId,
  }) => [
    for (final m in queue.reversed)
      if (m.businessCustomerId != null &&
          (businessCustomerId == null ||
              m.businessCustomerId == businessCustomerId))
        ShopRequest(
          id: m.requestId,
          businessCustomerId: m.businessCustomerId!,
          businessId: '',
          customerUserId: owner,
          subject: m.body,
          status: m.failed
              ? ShopRequestStatus.unsent
              : ShopRequestStatus.queued,
          createdAt: m.createdAt,
          updatedAt: m.createdAt,
        ),
  ];

  /// Downloaded entries of the relationship, to attach one to a message.
  Future<List<ShopLinkedEntry>> recentEntries(
    String owner,
    String businessCustomerId,
  ) async {
    final db = await accountLocalDatabase(owner);
    final rows = await db.query(
      'customer_local_entries',
      columns: ['document'],
      where: 'relationship=?',
      whereArgs: [businessCustomerId],
      orderBy: 'occurred_at DESC,id DESC',
      limit: 40,
    );
    return [
      for (final row in rows)
        ShopLinkedEntry.fromMap(
          Map<String, dynamic>.from(jsonDecode(row['document'] as String)),
        ),
    ];
  }

  /// Downloads the requests, and the conversations that changed since the last
  /// time, so they open without a connection.
  Future<void> sync(String owner, ShopRequestRepository repository) async {
    if (repository.userId != owner) throw CloudSessionUnavailable();
    final rows = await repository.customerRequests();
    await saveRequests(owner, rows);
    for (final request in rows.take(30)) {
      final saved = await thread(owner, request.id);
      if (saved != null &&
          !saved.request.updatedAt.isBefore(request.updatedAt)) {
        continue;
      }
      await fetchThread(owner, repository, request);
    }
  }

  Future<ShopThread> fetchThread(
    String owner,
    ShopRequestRepository repository,
    ShopRequest request, {
    Map<String, ShopLinkedEntry> known = const {},
  }) async {
    final messages = await repository.messages(request.id);
    final missing = messages
        .map((m) => m.linkedEntryId)
        .whereType<String>()
        .where((id) => !known.containsKey(id));
    final entries = missing.isEmpty
        ? const <String, ShopLinkedEntry>{}
        : await repository.entriesByIds(missing);
    final result = (
      request: request,
      messages: messages,
      entries: {...known, ...entries},
    );
    await saveThread(owner, result);
    return result;
  }
}
