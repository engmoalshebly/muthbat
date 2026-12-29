import 'dart:async';
import 'dart:io';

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
import '../../../core/sync/document_upload.dart';
import '../../../core/sync/sync_engine.dart';
import '../../../core/sync/sync_policy.dart';
import 'store_cash_entry.dart';

part 'store_cash_amendments.dart';
part 'store_cash_receipts.dart';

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

  /// Columns added after the first release of the table.
  static const _addedColumns = {
    'payee': 'TEXT',
    'created_by_name': 'TEXT',
    'server_id': 'TEXT',
    'replaces_request_id': 'TEXT',
    'amend_reason': 'TEXT',
    'amended': 'INTEGER NOT NULL DEFAULT 0',
    'amend_pending': 'INTEGER NOT NULL DEFAULT 0',
    'has_receipt': 'INTEGER NOT NULL DEFAULT 0',
    'receipt_file_id': 'TEXT',
    'receipt_path': 'TEXT',
    'receipt_state': "TEXT NOT NULL DEFAULT 'none'",
    'receipt_error': 'TEXT',
    'receipt_clear_pending': 'INTEGER NOT NULL DEFAULT 0',
    // On a correction made here: what it does with the photo (ReceiptChange).
    'receipt_change': 'TEXT',
    // The server's photo, while receipt_path holds a refused one.
    'receipt_server_path': 'TEXT',
    // Unclear answers to the upload of this photo so far.
    'receipt_attempts': 'INTEGER NOT NULL DEFAULT 0',
  };

  /// Safe to call again, and inside a transaction.
  static Future<void> createTable(DatabaseExecutor db) async {
    await db.execute(
      'CREATE TABLE IF NOT EXISTS $table (request_id TEXT PRIMARY KEY, '
      'business_id TEXT NOT NULL, kind TEXT NOT NULL, category TEXT NOT NULL, '
      'amount_minor INTEGER NOT NULL, currency_code TEXT NOT NULL, '
      'payment_method TEXT NOT NULL, note TEXT, entry_date TEXT NOT NULL, '
      'created_by TEXT, created_at TEXT NOT NULL, status TEXT NOT NULL, '
      'error TEXT, dispatched INTEGER NOT NULL DEFAULT 0, '
      'attempts INTEGER NOT NULL DEFAULT 0, voided INTEGER NOT NULL DEFAULT 0, '
      'void_reason TEXT, void_pending INTEGER NOT NULL DEFAULT 0, '
      'void_error TEXT, '
      '${_addedColumns.entries.map((c) => '${c.key} ${c.value}').join(', ')})',
    );
    if ((await _missingColumns(db)).isEmpty) return;
    if (db is Database) {
      await db.transaction(_upgradeTable);
    } else {
      await _upgradeTable(db);
    }
  }

  static Future<List<String>> _missingColumns(DatabaseExecutor db) async {
    final present = {
      for (final column in await db.rawQuery('PRAGMA table_info($table)'))
        column['name'],
    };
    return [
      for (final name in _addedColumns.keys)
        if (!present.contains(name)) name,
    ];
  }

  static Future<void> _upgradeTable(DatabaseExecutor db) async {
    // Looked at again: another caller may have upgraded it meanwhile.
    final missing = await _missingColumns(db);
    if (missing.isEmpty) return;
    for (final name in missing) {
      await db.execute(
        'ALTER TABLE $table ADD COLUMN $name ${_addedColumns[name]}',
      );
    }
    // Entries read before now lack what the new columns hold.
    final bookmarks = await db.query(
      'sqlite_master',
      where: "type='table' AND name='local_sync_state'",
    );
    if (bookmarks.isEmpty) return;
    await db.delete(
      'local_sync_state',
      where: "key LIKE 'store_cash_cursor:%'",
    );
  }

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
          'OR void_pending=1 OR amend_pending=1 OR $_receiptWaits '
          'OR receipt_clear_pending=1',
        ),
      ) ??
      0;

  /// [receiptPath] is a copy made with [AppDatabase.persistAttachment].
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
    String payee = '',
    String? receiptPath,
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
      'payee': payee.trim(),
      'has_receipt': receiptPath == null ? 0 : 1,
      'receipt_path': receiptPath,
      'receipt_state':
          (receiptPath == null ? ReceiptState.none : ReceiptState.pending).name,
    });
    changes.value++;
    return id;
  }

  /// Up to eight names already written for this store and kind, newest first.
  /// Someone with a [role] that does not keep the books sees only their own.
  Future<List<String>> payees(
    String owner,
    String businessId,
    CashEntryKind kind, {
    String prefix = '',
    String? role,
  }) async {
    final db = await _db(owner);
    final start = prefix.trim();
    final all = keepers.contains(role);
    // substr, not LIKE: what was typed is text, not a pattern.
    final rows = await db.rawQuery(
      'SELECT payee FROM $table WHERE business_id=? AND kind=? '
      "AND payee<>'' AND substr(payee,1,length(?))=? "
      '${all ? '' : 'AND created_by=? '}'
      'GROUP BY payee ORDER BY MAX(created_at) DESC LIMIT 8',
      [await _serverId(businessId), kind.name, start, start, if (!all) owner],
    );
    return [for (final row in rows) row['payee'] as String];
  }

  Future<StoreCashEntry?> find(String owner, String requestId) async {
    final rows = await (await _db(
      owner,
    )).query(table, where: 'request_id=?', whereArgs: [requestId]);
    return rows.isEmpty ? null : StoreCashEntry.fromRow(rows.single);
  }

  /// Drops an entry the server never got. False when it was sent meanwhile.
  /// Dropping a correction puts its original back in force.
  Future<bool> remove(String owner, String requestId) async {
    final db = await _db(owner);
    final photo = (await find(owner, requestId))?.receiptPath;
    final removed = await db.transaction((txn) async {
      final original = await _originalId(txn, requestId);
      final count = await txn.delete(
        table,
        where:
            "request_id=? AND (status='refused' OR "
            "(status='pending' AND dispatched=0))",
        whereArgs: [requestId],
      );
      if (count > 0 && original != null) await _releaseOriginal(txn, original);
      return count > 0;
    });
    if (!removed) return false;
    await _deleteUnused(db, [?photo]);
    changes.value++;
    return true;
  }

  /// Sends a refused entry again. A refused correction stays refused when its
  /// original can no longer be corrected.
  Future<void> retry(String owner, String requestId) async {
    final db = await _db(owner);
    await db.transaction((txn) async {
      final refused = await txn.query(
        table,
        columns: ['replaces_request_id'],
        where: "request_id=? AND status='refused'",
        whereArgs: [requestId],
      );
      if (refused.isEmpty) return;
      final original = refused.single['replaces_request_id'] as String?;
      if (original != null && !await _claimOriginal(txn, original)) return;
      await txn.update(
        table,
        {'status': 'pending', 'error': null, 'attempts': 0},
        where: 'request_id=?',
        whereArgs: [requestId],
      );
    });
    changes.value++;
  }

  /// Cancels an entry the server has, now or when it can be reached. One that
  /// was corrected is left alone: its replacement is what can be cancelled.
  /// False when nothing was cancelled.
  Future<bool> cancel(String owner, String requestId, String reason) async {
    final marked = await (await _db(owner)).update(
      table,
      {
        'void_pending': 1,
        'void_reason': reason.trim(),
        'void_error': null,
        'attempts': 0,
      },
      where:
          "request_id=? AND voided=0 AND status<>'refused' "
          'AND amended=0 AND amend_pending=0',
      whereArgs: [requestId],
    );
    if (marked > 0) changes.value++;
    return marked > 0;
  }

  static Future<void>? _running;

  /// Sends what waits. Never throws; joins a run in progress, then sends
  /// what that one missed. Photos follow in a run of their own, which nothing
  /// waits for: see [StoreCashReceipts.photosDone].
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
    await _startPhotos(owner);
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
      if (!current()) return;
      await _sendClears(db, client, owner, current);
    } catch (e) {
      debugPrint('[StoreCash] deferred: ${e.runtimeType}');
    }
  }

  /// False when the rest should wait for the next run.
  Future<bool> _send(
    Database db,
    SupabaseClient client,
    String owner,
    Map<String, Object?> queued,
    bool Function() current,
  ) async {
    var row = queued;
    final id = row['request_id'] as String;
    Future<void> update(Map<String, Object?> values) async {
      await db.update(table, values, where: 'request_id=?', whereArgs: [id]);
      changes.value++;
    }

    var voiding = false;
    try {
      if (row['status'] == 'pending') {
        // Claimed first: from here on it can only be cancelled, not dropped
        // or changed. Read again, as it may have changed since it was queued.
        final claimed = await db.transaction((txn) async {
          await txn.rawUpdate(
            'UPDATE $table SET dispatched=1 '
            "WHERE request_id=? AND status='pending'",
            [id],
          );
          return txn.query(
            table,
            where: "request_id=? AND status='pending'",
            whereArgs: [id],
          );
        });
        if (claimed.isEmpty) return true;
        row = claimed.single;
        final serverId = row['replaces_request_id'] == null
            ? await client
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
                      'p_payee': row['payee'],
                      'p_has_receipt': row['has_receipt'] == 1,
                    },
                  )
                  .timeout(_timeout)
            : await _sendAmendment(client, row);
        if (AppDatabase.instance.accountId != owner) return false;
        await _accept(db, row, serverId);
        changes.value++;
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
      // A photo still waiting is for the next read: this succeeds too when
      // the entry was corrected elsewhere, and then the photo moves.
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
      if (voiding) {
        await update({'void_pending': 0, 'void_error': reason});
      } else {
        await _refuse(db, row, reason);
        changes.value++;
      }
      return true;
    }
  }

  /// The app was updated before the server: keep everything here meanwhile.
  static bool _notOnServerYet(Object e) =>
      e is PostgrestException &&
      const {'PGRST202', 'PGRST205', '42P01', '42883'}.contains(e.code);

  /// What a read asks for, and what a server before the migration lacks.
  static const _columns =
      'client_request_id,kind,category,amount,currency_code,'
      'payment_method,note,entry_date,created_by_user_id,created_at,'
      'voided_at,void_reason,updated_at,id';
  static const _newColumns =
      'payee,created_by_name,replaces_entry_id,has_receipt,receipt_file_id,'
      'amend_reason';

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
    var columns = '$_columns,$_newColumns';
    // Written once all of it is here: an entry and its correction may come on
    // different pages, and both would count in between.
    final read = <Map<String, dynamic>>[];
    while (true) {
      var query = client
          .from('store_cash_entries')
          .select(columns)
          .eq('business_id', serverId);
      query = afterId == null
          ? query.gte('updated_at', since)
          : query.or(
              'updated_at.gt."$since",'
              'and(updated_at.eq."$since",id.gt.$afterId)',
            );
      final PostgrestList rows;
      try {
        rows = await query
            .order('updated_at')
            .order('id')
            .limit(size)
            .timeout(_timeout);
      } on PostgrestException catch (e) {
        if (columns == _columns ||
            !const {'42703', 'PGRST204'}.contains(e.code)) {
          rethrow;
        }
        columns = _columns;
        continue;
      }
      if (AppDatabase.instance.accountId != owner) return;
      read.addAll(rows);
      if (rows.isNotEmpty) {
        since = rows.last['updated_at'] as String;
        afterId = rows.last['id'] as String;
        newest = DateTime.parse(since).toUtc();
      }
      if (rows.length < size) break;
    }
    if (await _store(db, serverId, read)) changes.value++;
    if (newest != null) {
      // The bookmark goes to the open account, which may be another by now.
      assertSyncAccount(
        expected: owner,
        current: AppDatabase.instance.accountId,
      );
      await AppDatabase.instance.setSyncStateValue(
        cursorKey,
        newest.toUtc().toIso8601String(),
      );
    }
  }

  /// Writes a complete read in one step. False when it changed nothing.
  static Future<bool> _store(
    Database db,
    String serverId,
    List<Map<String, dynamic>> rows,
  ) async {
    final (changed, dropped) = await db.transaction(
      (txn) => _storeRows(txn, serverId, rows),
    );
    await _deleteUnused(db, dropped);
    return changed;
  }

  static Future<(bool, List<String>)> _storeRows(
    Transaction txn,
    String serverId,
    List<Map<String, dynamic>> rows,
  ) async {
    // By request id: the server's id of the entry each one corrects.
    final corrections = <String, String>{};
    // Those the server knew to have a receipt.
    final expected = <String>{};
    final cancelled = <String>{};
    final copies = <String>[];
    for (final row in rows) {
      final id = row['client_request_id'] as String;
      // The answer to a correction sent from here may have been lost.
      copies.addAll([?await _takeKeptReceipt(txn, id)]);
      final found = await txn.query(
        table,
        where: 'request_id=?',
        whereArgs: [id],
      );
      final local = found.isEmpty ? null : found.single;
      // A cancellation confirmed while this answer was on its way stays.
      final voided = row['voided_at'] != null || local?['voided'] == 1;
      final waiting = !voided && local?['void_pending'] == 1;
      // A column an older server does not send stays as it is here.
      Object? read(String column) =>
          row.containsKey(column) ? row[column] : local?[column];
      // Never taken off an entry: without it this answer is an older one.
      final fileId = row['receipt_file_id'] ?? local?['receipt_file_id'];
      // The server has not heard of this photo, or of its removal.
      final receiptWaits =
          local?['receipt_state'] == ReceiptState.pending.name ||
          local?['receipt_state'] == ReceiptState.refused.name ||
          local?['receipt_clear_pending'] == 1;
      // Whose photo it is, the next photo run finds out.
      final unknown =
          fileId != null &&
          local?['receipt_file_id'] == null &&
          local?['receipt_state'] == ReceiptState.refused.name;
      final hasReceipt = receiptWaits
          ? local!['has_receipt']
          : read('has_receipt');
      if (row['has_receipt'] == true) expected.add(id);
      if (row['voided_at'] != null) cancelled.add(id);
      if (row['replaces_entry_id'] case final String replaced) {
        corrections[id] = replaced;
      }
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
        'void_reason': waiting ? local!['void_reason'] : row['void_reason'],
        'void_error': voided ? null : local?['void_error'],
        'server_id': row['id'],
        'payee': read('payee'),
        'created_by_name': read('created_by_name'),
        'amend_reason': read('amend_reason'),
        'receipt_file_id': fileId,
        'has_receipt': fileId != null || hasReceipt == true || hasReceipt == 1
            ? 1
            : 0,
        'replaces_request_id': local?['replaces_request_id'],
        'amended': local?['amended'] ?? 0,
        'amend_pending': !voided && local?['amend_pending'] == 1 ? 1 : 0,
        'receipt_path': local?['receipt_path'],
        'receipt_server_path': local?['receipt_server_path'],
        'receipt_state': unknown
            ? ReceiptState.pending.name
            : local?['receipt_state'] ?? ReceiptState.none.name,
        'receipt_error': unknown ? null : local?['receipt_error'],
        'receipt_clear_pending': local?['receipt_clear_pending'] ?? 0,
        'receipt_change': local?['receipt_change'],
        'receipt_attempts': local?['receipt_attempts'] ?? 0,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await _linkCorrections(txn, corrections);
    final refused = await _refuseOutdated(txn, serverId);
    final dropped = await _settleReceipts(
      txn,
      expected: expected,
      cancelled: cancelled,
    );
    return (refused > 0 || rows.isNotEmpty, [...copies, ...dropped]);
  }

  /// Done once everything is read: a correction and its original share a
  /// time, so either may arrive first.
  static Future<void> _linkCorrections(
    DatabaseExecutor txn,
    Map<String, String> corrections,
  ) async {
    for (final MapEntry(key: id, value: replaced) in corrections.entries) {
      final original = await txn.query(
        table,
        columns: ['request_id'],
        where: 'server_id=?',
        whereArgs: [replaced],
      );
      if (original.isEmpty) continue;
      final originalId = original.single['request_id'];
      await txn.update(
        table,
        {'replaces_request_id': originalId},
        where: 'request_id=?',
        whereArgs: [id],
      );
      await _markAmended(txn, originalId as String);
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
    'Entry is already cancelled': _alreadyCancelled,
    'Not authorized': 'دورك في المتجر لا يسمح بهذه العملية.',
    'settings are not initialized':
        'لم تكتمل تهيئة حسابات المتجر. تواصل مع الدعم.',
  },
  fallback: 'رفض الخادم العملية. راجع بياناتها ثم أعد الإرسال أو احذفها.',
);
