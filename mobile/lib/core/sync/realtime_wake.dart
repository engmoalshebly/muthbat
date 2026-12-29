import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// What woke the app: the account's inbox, a change in a ledger it can read
/// (an entry's state, a dispute, a link request), or a new notification.
///
/// [notice] comes with [inbox] when a notification is new, and not when one
/// only changed (marked read). Some of what the other party does reaches the
/// merchant as a notification alone, such as a payment notice.
/// [merchantNotice] takes its place when the notification is for the merchant
/// workspace, and so says nothing about what the account owes others.
enum WakeSource { inbox, ledger, notice, merchantNotice }

/// What a change to the account's own notifications means.
///
/// Delivering a push updates its notification more than once while it is
/// still unread. The phone shows none of that, so it is no reason to ask.
Set<WakeSource> notificationWake({
  required bool isNew,
  required Map<String, dynamic> record,
}) {
  if (!isNew) {
    final onlyDelivery =
        record.containsKey('read_at') && record['read_at'] == null;
    return onlyDelivery ? const {} : const {WakeSource.inbox};
  }
  final data = record['data'];
  final forMerchant = data is Map && data['workspace'] == 'merchant';
  return {
    WakeSource.inbox,
    forMerchant ? WakeSource.merchantNotice : WakeSource.notice,
  };
}

/// Whether the merchant's ledger is downloaded for this burst of changes.
bool wakeDownloadsLedger(Set<WakeSource> sources) =>
    sources.contains(WakeSource.ledger) ||
    sources.contains(WakeSource.notice) ||
    sources.contains(WakeSource.merchantNotice);

/// Whether what the account owes other stores is downloaded for it. Ledger
/// changes seen while a store is open are taken for that store's own;
/// [AccountSyncHost] keeps the usual interval for an account with both.
bool wakeDownloadsCustomerSide(
  Set<WakeSource> sources, {
  required bool storeOpen,
}) =>
    sources.contains(WakeSource.notice) ||
    (!storeOpen && sources.contains(WakeSource.ledger));

/// Closes what [RealtimeWake.open] opened.
typedef WakeClose = Future<void> Function();

/// Opens the live connection for [owner]. [onEvent] is called for every
/// change, [onStatus] with whether the connection is up, and [onReady] once
/// the server confirms that it is announcing changes on it. The connection is
/// up a little before that, and a change in between is not announced.
typedef WakeOpen =
    WakeClose Function(
      String owner,
      void Function(WakeSource source) onEvent,
      void Function(bool up) onStatus,
      void Function() onReady,
    );

/// Keeps one live connection for the signed-in account and asks for a sync
/// shortly after the server reports a change, so what another device, a staff
/// member or the other party did shows within about a second instead of at
/// the next periodic download.
///
/// It carries no data: every event only asks for the usual download, so a
/// missed or repeated event can never leave the device with wrong figures.
/// The periodic download stays as the fallback when the connection is down.
class RealtimeWake {
  RealtimeWake({
    required this.onWake,
    this.delay = const Duration(milliseconds: 900),
    WakeOpen? open,
    DateTime Function()? now,
  }) : _open = open ?? _openChannel,
       _now = now ?? DateTime.now;

  /// Called once per burst with everything that changed in it.
  final void Function(Set<WakeSource> sources) onWake;

  /// A burst of events (one entry touches several tables) is one request.
  final Duration delay;
  final WakeOpen _open;
  final DateTime Function() _now;

  String? _owner;
  WakeClose? _close;
  Timer? _timer;
  final _pending = <WakeSource>{};
  bool _wasDown = false;
  DateTime? _liveSince;

  /// Since when [owner]'s changes are announced without a gap; null while
  /// they are not.
  DateTime? liveSince(String owner) => owner == _owner ? _liveSince : null;

  /// Follows [owner]'s changes; null (signed out) closes the connection.
  void follow(String? owner) {
    if (owner == _owner) return;
    _stop();
    _owner = owner;
    if (owner == null) return;
    _close = _open(
      owner,
      (source) {
        if (_owner == owner) _event(source);
      },
      (up) {
        if (_owner != owner) return;
        if (!up) {
          _wasDown = true;
          _liveSince = null;
        } else if (_wasDown) {
          // Whatever changed while the connection was down sent no event.
          _wasDown = false;
          WakeSource.values.forEach(_event);
        }
      },
      () {
        if (_owner == owner) _liveSince ??= _now();
      },
    );
  }

  void _event(WakeSource source) {
    _pending.add(source);
    _timer ??= Timer(delay, () {
      _timer = null;
      final sources = {..._pending};
      _pending.clear();
      onWake(sources);
    });
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    _pending.clear();
    _wasDown = false;
    _liveSince = null;
    final close = _close;
    _close = null;
    if (close != null) unawaited(close().catchError((Object _) {}));
  }

  void dispose() {
    _stop();
    _owner = null;
  }

  /// Tables the server publishes for this purpose. None is filtered here:
  /// row-level security already limits events to rows the account can read.
  static const _ledgerTables = [
    'ledger_entry_state',
    'dispute_state',
    'dispute_messages',
    'customer_link_requests',
  ];

  static WakeClose _openChannel(
    String owner,
    void Function(WakeSource source) onEvent,
    void Function(bool up) onStatus,
    void Function() onReady,
  ) {
    final client = Supabase.instance.client;
    var channel = client
        .channel('account-wake-$owner')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'notifications',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'user_id',
            value: owner,
          ),
          callback: (change) => notificationWake(
            isNew: change.eventType == PostgresChangeEvent.insert,
            record: change.newRecord,
          ).forEach(onEvent),
        );
    for (final table in _ledgerTables) {
      channel = channel.onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: table,
        callback: (_) => onEvent(WakeSource.ledger),
      );
    }
    channel = channel.onSystemEvents((payload) {
      if (payload is Map &&
          payload['extension'] == 'postgres_changes' &&
          payload['status'] == 'ok') {
        onReady();
      }
    });
    channel.subscribe((status, error) {
      if (error != null) debugPrint('[RealtimeWake] ${status.name}');
      onStatus(status == RealtimeSubscribeStatus.subscribed);
    });
    return () => client.removeChannel(channel);
  }
}
