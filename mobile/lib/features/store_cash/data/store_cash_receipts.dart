part of 'store_cash_repository.dart';

const _receiptWaits = "receipt_state IN ('pending','refused')";

/// Entries whose photo is being uploaded now.
final _uploading = <String>{};

/// Entries whose photo ran out of time: they go last, so that one too slow for
/// this network does not keep the others from ever being tried.
final _slow = <String>{};

/// The photo of an entry's receipt. It goes after the entry, to the row that
/// is in force, and whatever becomes of it leaves the entry as it is.
extension StoreCashReceipts on StoreCashRepository {
  /// Adds a photo to an entry without one. Keeps its own copy of [path].
  ///
  /// Throws a [StateError] `not_allowed` for someone who neither recorded it
  /// nor keeps the books, and for an entry that takes no photo.
  Future<void> attachReceipt(
    String owner,
    String requestId,
    String path, {
    required String role,
  }) async {
    final db = await _db(owner);
    final store = AppDatabase.instance;
    final kept = await store.persistAttachment(path);
    var saved = false;
    try {
      await db.transaction((txn) async {
        final rows = await txn.query(
          _table,
          where:
              'request_id=? AND voided=0 AND void_pending=0 AND amended=0 '
              'AND amend_pending=0 AND receipt_file_id IS NULL '
              "AND receipt_state='none'",
          whereArgs: [requestId],
        );
        if (rows.isEmpty ||
            _uploading.contains(requestId) ||
            !(StoreCashRepository.keepers.contains(role) ||
                rows.single['created_by'] == owner)) {
          throw StateError('not_allowed');
        }
        await txn.update(
          _table,
          {
            ..._receipt(kept),
            ..._unsentChoice(rows.single, ReceiptChange.replace),
          },
          where: 'request_id=?',
          whereArgs: [requestId],
        );
      });
      saved = true;
    } finally {
      await store.finishAttachmentSave(kept, saved: saved);
    }
    StoreCashRepository.changes.value++;
  }

  /// Gives up a photo that was not uploaded. The server is told not to expect
  /// it. One being uploaded at this moment may still arrive.
  Future<void> dropReceipt(String owner, String requestId) async {
    final db = await _db(owner);
    final path = await db.transaction((txn) async {
      final rows = await txn.query(
        _table,
        where:
            'request_id=? AND voided=0 AND amended=0 AND amend_pending=0 '
            'AND $_receiptWaits',
        whereArgs: [requestId],
      );
      if (rows.isEmpty) return null;
      final row = rows.single;
      // Once a try was made the server may have the entry as it was.
      final known =
          row['status'] == 'synced' ||
          (row['status'] == 'pending' && row['dispatched'] == 1);
      await txn.update(
        _table,
        {
          ..._receipt(null),
          'receipt_clear_pending': known ? 1 : 0,
          ..._unsentChoice(row, ReceiptChange.none),
        },
        where: 'request_id=?',
        whereArgs: [requestId],
      );
      return row['receipt_path'] as String?;
    });
    await _deleteUnused(db, [?path]);
    StoreCashRepository.changes.value++;
  }

  /// Uploads a refused photo again with the next run.
  Future<void> retryReceipt(String owner, String requestId) async {
    final waiting = await (await _db(owner)).update(
      _table,
      {'receipt_state': ReceiptState.pending.name, 'receipt_error': null},
      where:
          "request_id=? AND receipt_state='refused' AND voided=0 "
          'AND amended=0 AND amend_pending=0',
      whereArgs: [requestId],
    );
    if (waiting > 0) StoreCashRepository.changes.value++;
  }
}

/// A correction still to be sent tells the server what it does with the photo.
Map<String, Object?> _unsentChoice(
  Map<String, Object?> row,
  ReceiptChange choice,
) => {
  if (row['status'] != 'synced' && row['replaces_request_id'] != null)
    'receipt_change': choice.name,
};

/// Deletes stored photos that no entry refers to. One that cannot be deleted
/// now is left to the sweep of attachments.
Future<void> _deleteUnused(DatabaseExecutor db, Iterable<String> paths) async {
  for (final path in paths.toSet()) {
    try {
      final used = await db.query(
        _table,
        columns: ['request_id'],
        where: 'receipt_path=?',
        whereArgs: [path],
        limit: 1,
      );
      if (used.isEmpty) await AppDatabase.instance.deleteStoredAttachment(path);
    } catch (e) {
      debugPrint('[StoreCash] photo kept: ${e.runtimeType}');
    }
  }
}

/// Puts every waiting photo where it can still be uploaded, and ends the wait
/// of those that never can. Returns the photos dropped: their files are to be
/// deleted with [_deleteUnused] once the transaction is done.
///
/// [expected] are the entries the server said, in the read being stored, to
/// have a receipt, and [cancelled] those it said are no longer in force.
Future<List<String>> _settleReceipts(
  DatabaseExecutor db, {
  Set<String> expected = const {},
  Set<String> cancelled = const {},
}) async {
  // A file on the server is the photo of the entry, however it got there.
  await db.update(
    _table,
    {
      'has_receipt': 1,
      'receipt_state': ReceiptState.uploaded.name,
      'receipt_error': null,
      'receipt_clear_pending': 0,
    },
    where:
        'receipt_file_id IS NOT NULL '
        'AND ($_receiptWaits OR receipt_clear_pending=1)',
  );
  final dropped = <String>[];
  while (true) {
    // One at a time: a replacement may itself have been corrected.
    final next = await db.query(
      _table,
      where: 'amended=1 AND ($_receiptWaits OR receipt_clear_pending=1)',
      limit: 1,
    );
    if (next.isEmpty) break;
    await _passReceiptOn(db, next.single, expected, dropped);
  }
  // Nothing can be attached to a cancelled entry. Its photo can still be seen
  // on this device. Only a read tells it from one corrected elsewhere.
  for (final id in cancelled) {
    await db.update(
      _table,
      {
        'receipt_state': ReceiptState.none.name,
        'receipt_error': null,
        'receipt_clear_pending': 0,
      },
      where:
          'request_id=? AND amended=0 '
          'AND ($_receiptWaits OR receipt_clear_pending=1)',
      whereArgs: [id],
    );
  }
  return dropped;
}

/// The photo waiting on a corrected entry goes to its replacement, unless the
/// correction chose another photo or none.
Future<void> _passReceiptOn(
  DatabaseExecutor db,
  Map<String, Object?> original,
  Set<String> expected,
  List<String> dropped,
) async {
  final id = original['request_id'] as String;
  final found = await db.query(
    _table,
    where: "replaces_request_id=? AND status='synced'",
    whereArgs: [id],
    limit: 1,
  );
  final path = original['receipt_path'] as String?;
  final waits = original['receipt_clear_pending'] != 1 && path != null;
  if (found.isNotEmpty) {
    final replacement = found.single;
    final wanted = switch (replacement['receipt_change']) {
      'keep' => true,
      // Corrected elsewhere. "None" was chosen only if there was a receipt to
      // leave out: the server may not have heard of this photo at all.
      null => replacement['has_receipt'] == 1 || !expected.contains(id),
      _ => false,
    };
    if (wanted &&
        replacement['receipt_file_id'] == null &&
        replacement['receipt_state'] == 'none' &&
        replacement['receipt_clear_pending'] != 1) {
      await db.update(
        _table,
        waits
            ? {
                'has_receipt': 1,
                'receipt_path': path,
                'receipt_state': original['receipt_state'],
                'receipt_error': original['receipt_error'],
              }
            // Given up here before the server was told.
            : {
                'receipt_clear_pending': replacement['has_receipt'],
                'has_receipt': 0,
              },
        where: 'request_id=?',
        whereArgs: [replacement['request_id']],
      );
    }
    if (path != null) dropped.add(path);
  }
  await db.update(
    _table,
    {
      'receipt_state': ReceiptState.none.name,
      'receipt_error': null,
      'receipt_clear_pending': 0,
      if (found.isNotEmpty) 'receipt_path': null,
    },
    where: 'request_id=?',
    whereArgs: [id],
  );
}

/// Uploads the photos that wait, and tells the server of those given up. Runs
/// after the entries, so a slow photo holds none of them back.
Future<void> _sendReceipts(
  Database db,
  SupabaseClient client,
  String owner,
  bool Function() current,
) async {
  const ready =
      "status='synced' AND server_id IS NOT NULL AND voided=0 "
      'AND void_pending=0 AND amended=0 AND amend_pending=0 '
      "AND (receipt_state='pending' OR receipt_clear_pending=1)";
  final waiting = await db.query(
    _table,
    columns: ['request_id'],
    where: ready,
    orderBy: 'created_at',
  );
  bool slow(Map<String, Object?> row) => _slow.contains(row['request_id']);
  for (final row in [
    ...waiting.where((row) => !slow(row)),
    ...waiting.where(slow),
  ]) {
    if (!current()) return;
    // Read again: it may have changed while the others were sent.
    final now = await db.query(
      _table,
      where: '$ready AND request_id=?',
      whereArgs: [row['request_id']],
    );
    if (now.isEmpty) continue;
    try {
      if (now.single['receipt_clear_pending'] == 1) {
        await _clearReceipt(db, client, owner, now.single);
      } else {
        await _uploadReceipt(db, client, owner, now.single);
      }
    } catch (e) {
      // It waits for the next run, without counting this one.
      debugPrint('[StoreCash] receipt: $e');
      if (e is TimeoutException) _slow.add(row['request_id'] as String);
      // An HttpException is the storage's answer about this photo alone.
      if (isWaitingForConnection(e) && e is! HttpException) return;
    }
    if (AppDatabase.instance.accountId != owner) return;
  }
}

/// Throws when the photo should be tried again later.
Future<void> _uploadReceipt(
  Database db,
  SupabaseClient client,
  String owner,
  Map<String, Object?> row,
) async {
  final id = row['request_id'] as String;
  final serverId = row['server_id'] as String;
  final path = row['receipt_path'] as String? ?? '';
  _uploading.add(id);
  try {
    String? fileId, refusal;
    try {
      fileId = await uploadDocument(
        client,
        entityType: 'store_cash_entry',
        entityId: serverId,
        path: path,
      ).timeout(const Duration(seconds: 60));
    } catch (e) {
      refusal = _receiptRefusal(e);
      if (refusal == null) rethrow;
    }
    if (AppDatabase.instance.accountId != owner) return;
    if (fileId == null) {
      // An earlier try may have delivered it although its answer was lost.
      final there = await _onServer(client, serverId);
      if (AppDatabase.instance.accountId != owner) return;
      fileId = there?['receipt_file_id'] as String?;
      if (fileId == null) {
        // Cancelled or corrected elsewhere: the next read says which, and
        // takes the photo to the replacement.
        if (refusal == null || there?['voided_at'] != null) return;
        await db.update(
          _table,
          {
            'receipt_state': ReceiptState.refused.name,
            'receipt_error': refusal,
          },
          // Unless it was dropped or moved meanwhile.
          where:
              "request_id=? AND receipt_state='pending' AND receipt_path IS ?",
          whereArgs: [id, row['receipt_path']],
        );
        StoreCashRepository.changes.value++;
        return;
      }
    }
    await _receiptArrived(db, id, fileId);
  } finally {
    _uploading.remove(id);
  }
}

/// Throws when the server should be told again later.
Future<void> _clearReceipt(
  Database db,
  SupabaseClient client,
  String owner,
  Map<String, Object?> row,
) async {
  final id = row['request_id'] as String;
  Map<String, dynamic>? there;
  try {
    await client
        .rpc(
          'clear_store_cash_receipt',
          params: {
            'p_business_id': row['business_id'],
            'p_client_request_id': id,
          },
        )
        .timeout(StoreCashRepository._timeout);
    // It leaves a cancelled entry, and a photo that did arrive, as they are.
    there = await _onServer(client, row['server_id'] as String);
  } on PostgrestException catch (e) {
    // Without the right to change it, asking again leads nowhere.
    if (!const {'42501', 'P0002'}.contains(e.code)) rethrow;
  }
  if (AppDatabase.instance.accountId != owner) return;
  if (there?['receipt_file_id'] case final String fileId) {
    return _receiptArrived(db, id, fileId);
  }
  // Perhaps corrected elsewhere: the next read passes this on.
  if (there?['voided_at'] != null) return;
  await db.update(
    _table,
    {'receipt_clear_pending': 0, 'has_receipt': 0},
    // Unless another photo was added meanwhile.
    where: 'request_id=? AND receipt_clear_pending=1',
    whereArgs: [id],
  );
  StoreCashRepository.changes.value++;
}

Future<void> _receiptArrived(Database db, String id, String fileId) async {
  await db.update(
    _table,
    {
      'has_receipt': 1,
      'receipt_file_id': fileId,
      'receipt_state': ReceiptState.uploaded.name,
      'receipt_error': null,
      'receipt_clear_pending': 0,
    },
    where: 'request_id=?',
    whereArgs: [id],
  );
  StoreCashRepository.changes.value++;
}

/// The entry's row as the server has it now. Throws on a server without
/// receipts, where everything keeps waiting.
Future<Map<String, dynamic>?> _onServer(
  SupabaseClient client,
  String serverId,
) => client
    .from('store_cash_entries')
    .select('receipt_file_id,voided_at')
    .eq('id', serverId)
    .maybeSingle()
    .timeout(StoreCashRepository._timeout);

/// Why the photo cannot be stored, or null when trying again may help.
String? _receiptRefusal(Object error) {
  const unsuitable = 'الصورة أكبر من 10 ميغابايت أو نوعها غير مدعوم.';
  if (error is FileSystemException ||
      (error is StateError && error.message == 'attachment_file_missing')) {
    return 'لم تعد الصورة موجودة على هذا الجهاز. اختر صورة أخرى.';
  }
  final status = switch (error) {
    FunctionException() => error.status,
    // The storage itself refused the file.
    HttpException() => int.tryParse(
      error.message.replaceFirst('attachment_upload_', ''),
    ),
    _ => null,
  };
  return switch (status) {
    402 => 'امتلأت مساحة التخزين في خطة المتجر.',
    403 when error is FunctionException => 'لا يُسمح بإرفاق صورة لهذه العملية.',
    413 || 415 || 422 => unsuitable,
    400 ||
    403 ||
    404 => 'لم يقبل الخادم الصورة. أعد المحاولة أو اختر صورة أخرى.',
    _ => null,
  };
}
