import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../../core/config/supabase_config.dart';
import '../../../core/database/account_local_store.dart';
import '../../../core/database/app_database.dart';
import '../../../core/finance/money.dart';
import '../../../core/security/cloud_session.dart';
import '../../../core/services/cloud_error_text.dart';
import '../../../core/services/network_status.dart';
import '../../../core/sync/sync_engine.dart';
import 'store_cash_entry.dart';

/// Expenses and cash income: written to the account's database first, then
/// sent. The server's copy is read into the same table.
class StoreCashRepository {
  StoreCashRepository({SupabaseClient? client}) : _injected = client;

  static final instance = StoreCashRepository();

  final SupabaseClient? _injected;
  static const _uuid = Uuid();
  static const _timeout = Duration(seconds: 15);
  static const table = 'store_cash_entries';

  /// Moves whenever an entry changes on this device.
  static final changes = ValueNotifier<int>(0);

  static Future<void> createTable(DatabaseExecutor db) => db.execute(
    'CREATE TABLE IF NOT EXISTS $table (request_id TEXT PRIMARY KEY, '
    'business_id TEXT NOT NULL, kind TEXT NOT NULL, category TEXT NOT NULL, '
    'amount_minor INTEGER NOT NULL, currency_code TEXT NOT NULL, '
    'payment_method TEXT NOT NULL, note TEXT, entry_date TEXT NOT NULL, '
    'created_by TEXT, created_at TEXT NOT NULL, status TEXT NOT NULL, '
    'error TEXT, dispatched INTEGER NOT NULL DEFAULT 0, '
    'attempts INTEGER NOT NULL DEFAULT 0, voided INTEGER NOT NULL DEFAULT 0, '
    'void_reason TEXT, void_pending INTEGER NOT NULL DEFAULT 0, '
    'void_error TEXT)',
  );

  /// A store that was made offline gets its server id later; its entries
  /// follow it.
  Future<Database> _db(String owner) async {
    final db = await accountLocalDatabase(owner);
    await createTable(db);
    await db.rawUpdate(
      'UPDATE $table SET business_id=(SELECT server_id FROM local_id_map '
      'WHERE local_id=business_id) '
      'WHERE business_id IN (SELECT local_id FROM local_id_map)',
    );
    return db;
  }

  Future<String> _serverId(String businessId) async =>
      await AppDatabase.instance.getServerId(businessId) ?? businessId;

  /// Newest first. Only keepers of the books see other people's entries.
  Future<List<StoreCashEntry>> list(
    String owner,
    String businessId,
    String? role,
  ) async {
    final db = await _db(owner);
    final rows = await db.query(
      table,
      where: keepers.contains(role)
          ? 'business_id=?'
          : 'business_id=? AND created_by=?',
      whereArgs: [
        await _serverId(businessId),
        if (!keepers.contains(role)) owner,
      ],
      orderBy: 'entry_date DESC, created_at DESC',
    );
    return rows.map(StoreCashEntry.fromRow).toList();
  }

  Future<int> unsentCount(String owner) async =>
      Sqflite.firstIntValue(
        await (await _db(owner)).rawQuery(
          "SELECT COUNT(*) FROM $table WHERE status<>'synced' "
          'OR void_pending=1',
        ),
      ) ??
      0;

  Future<String> add(
    String owner, {
    required String businessId,
    required CashEntryKind kind,
    required String category,
    required Money amount,
    required String currency,
    required String paymentMethod,
    required DateTime date,
    String note = '',
  }) async {
    if (amount.minorUnits <= 0) throw ArgumentError('amount');
    final id = _uuid.v4();
    final db = await _db(owner);
    await db.insert(table, {
      'request_id': id,
      'business_id': await _serverId(businessId),
      'kind': kind.name,
      'category': category,
      'amount_minor': amount.minorUnits,
      'currency_code': currency.toUpperCase(),
      'payment_method': paymentMethod,
      'note': note.trim(),
      'entry_date': cashDate(date),
      'created_by': owner,
      'created_at': DateTime.now().toUtc().toIso8601String(),
      'status': CashEntryStatus.pending.name,
    });
    changes.value++;
    return id;
  }

  Future<StoreCashEntry?> find(String owner, String requestId) async {
    final rows = await (await _db(
      owner,
    )).query(table, where: 'request_id=?', whereArgs: [requestId]);
    return rows.isEmpty ? null : StoreCashEntry.fromRow(rows.single);
  }

  /// Drops an entry the server never got. False when it was sent meanwhile.
  Future<bool> remove(String owner, String requestId) async {
    final removed = await (await _db(owner)).delete(
      table,
      where:
          "request_id=? AND (status='refused' OR "
          "(status='pending' AND dispatched=0))",
      whereArgs: [requestId],
    );
    if (removed > 0) changes.value++;
    return removed > 0;
  }

  /// Sends a refused entry again.
  Future<void> retry(String owner, String requestId) async {
    await (await _db(owner)).update(
      table,
      {'status': 'pending', 'error': null, 'attempts': 0},
      where: "request_id=? AND status='refused'",
      whereArgs: [requestId],
    );
    changes.value++;
  }

  /// Cancels an entry the server has, now or when it can be reached.
  Future<void> cancel(String owner, String requestId, String reason) async {
    await (await _db(owner)).update(
      table,
      {
        'void_pending': 1,
        'void_reason': reason.trim(),
        'void_error': null,
        'attempts': 0,
      },
      where: "request_id=? AND voided=0 AND status<>'refused'",
      whereArgs: [requestId],
    );
    changes.value++;
  }

  static Future<void>? _running;

  /// Sends what waits. Never throws; joins a run in progress, then sends
  /// what that one missed.
  Future<void> flush(String owner) async {
    while (_running != null) {
      await _running;
    }
    final run = _flush(owner);
    _running = run;
    try {
      await run;
    } finally {
      if (identical(_running, run)) _running = null;
    }
  }

  /// Saves were made on this device; gives the server a moment to answer so
  /// a refusal can be shown at once.
  Future<StoreCashEntry?> sendNow(String owner, String requestId) async {
    await flush(owner).timeout(const Duration(seconds: 4), onTimeout: () {});
    if (AppDatabase.instance.accountId != owner) return null;
    return find(owner, requestId);
  }

  Future<void> _flush(String owner) async {
    try {
      if (_injected == null && !SupabaseConfig.cloudReady) return;
      final client = _injected ?? Supabase.instance.client;
      bool current() =>
          AppDatabase.instance.accountId == owner &&
          canUseCloudSession(client.auth.currentSession, owner);
      // Nothing is claimed offline, so a mistake can still be deleted.
      if (!current() || !await NetworkStatus.isOnline()) return;
      final db = await _db(owner);
      final rows = await db.query(
        table,
        where: "status='pending' OR (status='synced' AND void_pending=1)",
        orderBy: 'created_at',
      );
      for (final row in rows) {
        if (!current()) return;
        // The store itself is not on the server yet.
        if ((row['business_id'] as String).startsWith('biz-')) continue;
        if (!await _send(db, client, owner, row, current)) return;
      }
    } catch (e) {
      debugPrint('[StoreCash] deferred: ${e.runtimeType}');
    }
  }

  /// False when the rest should wait for the next run.
  Future<bool> _send(
    Database db,
    SupabaseClient client,
    String owner,
    Map<String, Object?> row,
    bool Function() current,
  ) async {
    final id = row['request_id'] as String;
    Future<void> update(Map<String, Object?> values) async {
      await db.update(table, values, where: 'request_id=?', whereArgs: [id]);
      changes.value++;
    }

    var voiding = false;
    try {
      if (row['status'] == 'pending') {
        // Claimed first: from here on it can only be cancelled, not dropped.
        final claimed = await db.rawUpdate(
          'UPDATE $table SET dispatched=1 '
          "WHERE request_id=? AND status='pending'",
          [id],
        );
        if (claimed == 0) return true;
        await client
            .rpc(
              'record_store_cash_entry',
              params: {
                'p_business_id': row['business_id'],
                'p_kind': row['kind'],
                'p_category': row['category'],
                'p_amount': Money.fromMinorUnits(
                  row['amount_minor'] as int,
                ).toDecimalString(),
                'p_currency_code': row['currency_code'],
                'p_payment_method': row['payment_method'],
                'p_note': row['note'],
                'p_entry_date': row['entry_date'],
                'p_client_request_id': id,
              },
            )
            .timeout(_timeout);
        if (AppDatabase.instance.accountId != owner) return false;
        await update({'status': 'synced', 'error': null, 'attempts': 0});
      }
      final now = await db.query(
        table,
        columns: ['void_pending', 'void_reason'],
        where: 'request_id=?',
        whereArgs: [id],
      );
      if (now.isEmpty || now.single['void_pending'] != 1) return true;
      if (!current()) return false;
      voiding = true;
      await client
          .rpc(
            'void_store_cash_entry',
            params: {
              'p_business_id': row['business_id'],
              'p_client_request_id': id,
              'p_reason': now.single['void_reason'],
            },
          )
          .timeout(_timeout);
      if (AppDatabase.instance.accountId != owner) return false;
      await update({'voided': 1, 'void_pending': 0, 'void_error': null});
      return true;
    } catch (e) {
      debugPrint('[StoreCash] ${voiding ? 'void' : 'send'}: $e');
      if (AppDatabase.instance.accountId != owner) return false;
      if (isWaitingForConnection(e) || _notOnServerYet(e)) return false;
      if (await _waitsForCurrency(e)) return true;
      final kind = classifySyncError(e).kind;
      if (kind == SyncErrorClass.transient) return false;
      if (kind != SyncErrorClass.permanent) {
        final attempts = (row['attempts'] as int? ?? 0) + 1;
        await update({'attempts': attempts});
        if (attempts < kMaxUnknownErrorAttempts) return true;
      }
      final reason = cashErrorText(e);
      await update(
        voiding
            ? {'void_pending': 0, 'void_error': reason}
            : {'status': 'refused', 'error': reason, 'void_pending': 0},
      );
      return true;
    }
  }

  /// The app was updated before the server: keep everything here meanwhile.
  static bool _notOnServerYet(Object e) =>
      e is PostgrestException &&
      const {'PGRST202', 'PGRST205', '42P01', '42883'}.contains(e.code);

  /// A currency turned on offline reaches the server through another queue.
  Future<bool> _waitsForCurrency(Object e) async =>
      e is PostgrestException &&
      e.message.contains('Currency not allowed') &&
      await AppDatabase.instance.hasEarlierUnsentCurrencyChange(0x7fffffff);

  static String _cursorKey(String businessId, String role) =>
      'store_cash_cursor:$role:$businessId';

  /// Someone who no longer keeps the books keeps only their own entries on
  /// the device. The keeper's bookmarks go too, so a later promotion reads
  /// everything again.
  static Future<void> _dropOthers(Database db, String owner, String serverId) =>
      db.transaction((txn) async {
        await txn.delete(
          table,
          where: 'business_id=? AND (created_by IS NULL OR created_by<>?)',
          whereArgs: [serverId, owner],
        );
        for (final role in keepers) {
          await txn.delete(
            'local_sync_state',
            where: 'key=?',
            whereArgs: [_cursorKey(serverId, role)],
          );
        }
      });

  /// Reads the server's entries changed since the last read. [role] is part
  /// of the bookmark: someone promoted from cashier reads everything again.
  Future<void> pull(String owner, String businessId, String role) async {
    await openCloudSession(injected: _injected != null);
    final client = _injected ?? Supabase.instance.client;
    requireCloudSession(client, owner);
    final serverId = await _serverId(businessId);
    if (serverId.startsWith('biz-')) return;
    final db = await _db(owner);
    if (!keepers.contains(role)) await _dropOthers(db, owner, serverId);
    final cursorKey = _cursorKey(serverId, role);
    final saved = DateTime.tryParse(
      await AppDatabase.instance.getSyncStateValue(cursorKey) ?? '',
    );
    // Overlap, so an entry written while the last read ran is not missed.
    var since = (saved ?? DateTime.utc(2000))
        .subtract(const Duration(minutes: 10))
        .toIso8601String();
    String? afterId;
    DateTime? newest = saved;
    const size = 500;
    while (true) {
      var query = client
          .from('store_cash_entries')
          .select(
            'client_request_id,kind,category,amount,currency_code,'
            'payment_method,note,entry_date,created_by_user_id,created_at,'
            'voided_at,void_reason,updated_at,id',
          )
          .eq('business_id', serverId);
      query = afterId == null
          ? query.gte('updated_at', since)
          : query.or(
              'updated_at.gt."$since",'
              'and(updated_at.eq."$since",id.gt.$afterId)',
            );
      final rows = await query
          .order('updated_at')
          .order('id')
          .limit(size)
          .timeout(_timeout);
      if (AppDatabase.instance.accountId != owner) return;
      await db.transaction((txn) async {
        for (final row in rows) {
          final id = row['client_request_id'] as String;
          final local = await txn.query(
            table,
            columns: ['voided', 'void_pending', 'void_reason', 'void_error'],
            where: 'request_id=?',
            whereArgs: [id],
          );
          // A cancellation confirmed while this answer was on its way stays.
          final voided =
              row['voided_at'] != null ||
              (local.isNotEmpty && local.single['voided'] == 1);
          final waiting =
              !voided && local.isNotEmpty && local.single['void_pending'] == 1;
          await txn.insert(table, {
            'request_id': id,
            'business_id': serverId,
            'kind': row['kind'],
            'category': row['category'],
            'amount_minor': Money.fromText(row['amount'].toString()).minorUnits,
            'currency_code': row['currency_code'],
            'payment_method': row['payment_method'],
            'note': row['note'],
            'entry_date': row['entry_date'],
            'created_by': row['created_by_user_id'],
            'created_at': row['created_at'],
            'status': 'synced',
            'dispatched': 1,
            'voided': voided ? 1 : 0,
            'void_pending': waiting ? 1 : 0,
            'void_reason': waiting
                ? local.single['void_reason']
                : row['void_reason'],
            'void_error': voided || local.isEmpty
                ? null
                : local.single['void_error'],
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      });
      if (rows.isNotEmpty) {
        since = rows.last['updated_at'] as String;
        afterId = rows.last['id'] as String;
        newest = DateTime.parse(since).toUtc();
        changes.value++;
      }
      if (rows.length < size) break;
    }
    if (newest != null) {
      await AppDatabase.instance.setSyncStateValue(
        cursorKey,
        newest.toUtc().toIso8601String(),
      );
    }
  }

  /// Sends, then reads. Never throws: a server without this feature, or a
  /// lost connection, leaves the entries as they are.
  Future<void> syncQuietly(
    String owner,
    String? businessId,
    String? role,
  ) async {
    await flush(owner);
    if (businessId == null || !roles.contains(role)) return;
    try {
      await pull(owner, businessId, role!);
    } catch (e) {
      debugPrint('[StoreCash] read deferred: ${e.runtimeType}');
    }
  }

  /// Who records entries, and who also sees everyone's and can cancel.
  static const roles = {'owner', 'admin', 'accountant', 'cashier'};
  static const keepers = {'owner', 'admin', 'accountant'};
}

String cashErrorText(Object error) => cloudErrorText(
  error,
  known: const {
    'period is closed':
        'أُقفلت الفترة المحاسبية لهذا التاريخ. اختر تاريخًا في فترة مفتوحة.',
    'Entry date is out of range': 'تاريخ العملية خارج المدى المسموح.',
    'Currency not allowed':
        'هذه العملة غير مفعّلة في المتجر. فعّلها من «العملات» ثم أعد الإرسال.',
    'Not authorized': 'دورك في المتجر لا يسمح بهذه العملية.',
    'settings are not initialized':
        'لم تكتمل تهيئة حسابات المتجر. تواصل مع الدعم.',
  },
  fallback: 'رفض الخادم العملية. راجع بياناتها ثم أعد الإرسال أو احذفها.',
);
