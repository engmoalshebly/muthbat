part of 'store_cash_repository.dart';

const _receiptWaits = "receipt_state IN ('pending','refused')";

/// Entries whose photo is being uploaded now.
final _uploading = <String>{};

/// Entries whose photo ran out of time: they go last, so that one too slow for
/// this network does not keep the others from ever being tried.
final _slow = <String>{};

/// The run of photos in progress, and the one asked for meanwhile.
Future<void>? _photos;
Future<void> Function()? _nextPhotos;

const _otherPhoto =
    'لهذه العملية صورة مرفوعة من قبل، فلم تُرفع صورتك. '
    'لتبديلها يعدّل المسؤول العملية.';

/// The photo of an entry's receipt. It goes after the entry, to the row that
/// is in force, and whatever becomes of it leaves the entry as it is.
///
/// An entry has one receipt, the file the server holds. A photo that waits
/// here beside a receipt_file_id is not uploaded: it is compared with that
/// file, and refused when it is another one.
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
  /// it, unless it has another. One being uploaded now may still arrive.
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
      final path = row['receipt_path'] as String?;
      if (row['receipt_file_id'] != null) {
        // A correction still to be sent shares both with its original.
        await txn.update(
          _table,
          {
            'receipt_state': ReceiptState.uploaded.name,
            'receipt_error': null,
            'receipt_path': null,
          },
          where: 'receipt_file_id=? AND receipt_path IS ? AND $_receiptWaits',
          whereArgs: [row['receipt_file_id'], path],
        );
        return path;
      }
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
      return path;
    });
    await _deleteUnused(db, [?path]);
    StoreCashRepository.changes.value++;
  }

  /// Uploads a refused photo again with the next run. Does nothing when the
  /// entry has another photo.
  Future<void> retryReceipt(String owner, String requestId) async {
    final waiting = await (await _db(owner)).update(
      _table,
      {
        'receipt_state': ReceiptState.pending.name,
        'receipt_error': null,
        'receipt_attempts': 0,
      },
      where:
          "request_id=? AND receipt_state='refused' AND voided=0 "
          'AND amended=0 AND amend_pending=0 AND receipt_file_id IS NULL',
      whereArgs: [requestId],
    );
    if (waiting > 0) StoreCashRepository.changes.value++;
  }

  /// Ends when no photo is being uploaded.
  @visibleForTesting
  Future<void> photosDone() async {
    while (_photos != null) {
      await _photos;
    }
  }

  /// Starts sending the photos that wait. A run in progress is followed by
  /// another, for what it may have missed. Never throws.
  Future<void> _startPhotos(String owner) async {
    try {
      if (AppDatabase.instance.accountId != owner) return;
      final waiting = await (await _db(
        owner,
      )).query(_table, columns: ['request_id'], where: _photoReady, limit: 1);
      if (waiting.isEmpty) return;
      _nextPhotos = () => _sendPhotos(owner);
      _photos ??= _runPhotos();
    } catch (e) {
      debugPrint('[StoreCash] photos deferred: ${e.runtimeType}');
    }
  }

  Future<void> _sendPhotos(String owner) async {
    try {
      if (_injected == null && !SupabaseConfig.cloudReady) return;
      final client = _injected ?? Supabase.instance.client;
      bool current() =>
          AppDatabase.instance.accountId == owner &&
          canUseCloudSession(client.auth.currentSession, owner);
      if (!current() || !await NetworkStatus.isOnline()) return;
      await _uploadPhotos(await _db(owner), client, owner, current);
    } catch (e) {
      debugPrint('[StoreCash] photos deferred: ${e.runtimeType}');
    }
  }
}

Future<void> _runPhotos() async {
  try {
    while (_nextPhotos != null) {
      final next = _nextPhotos!;
      _nextPhotos = null;
      await next();
    }
  } finally {
    _photos = null;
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
        where: 'receipt_path=? OR receipt_server_path=?',
        whereArgs: [path, path],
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
  // A photo given up here had arrived after all, or another one has.
  await db.update(_table, {
    'has_receipt': 1,
    'receipt_state': ReceiptState.uploaded.name,
    'receipt_error': null,
    'receipt_clear_pending': 0,
  }, where: 'receipt_file_id IS NOT NULL AND receipt_clear_pending=1');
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
    final other = await db.query(
      _table,
      columns: ['receipt_path'],
      where:
          'request_id=? AND amended=0 AND receipt_file_id IS NOT NULL '
          'AND $_receiptWaits',
      whereArgs: [id],
    );
    if (other.isNotEmpty) {
      // What it shows is the server's photo.
      dropped.addAll([?other.single['receipt_path'] as String?]);
      await db.update(
        _table,
        {
          'receipt_state': ReceiptState.uploaded.name,
          'receipt_error': null,
          'receipt_path': null,
        },
        where: 'request_id=?',
        whereArgs: [id],
      );
    }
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
  final fileId = original['receipt_file_id'];
  final waits = original['receipt_clear_pending'] != 1 && path != null;
  if (found.isNotEmpty) {
    final replacement = found.single;
    // What was found out about the photo holds for the same file only.
    final sameFile = replacement['receipt_file_id'] == fileId;
    final wanted = switch (replacement['receipt_change']) {
      'keep' => true,
      // Corrected elsewhere. A photo the server had was kept with its file, or
      // else replaced or left out, and then nothing here takes its place.
      null when fileId != null => sameFile,
      // "None" was chosen only if there was a receipt to leave out: the server
      // may not have heard of this photo at all.
      null => replacement['has_receipt'] == 1 || !expected.contains(id),
      _ => false,
    };
    if (wanted &&
        (waits || replacement['receipt_file_id'] == null) &&
        replacement['receipt_state'] == 'none' &&
        replacement['receipt_clear_pending'] != 1) {
      await db.update(
        _table,
        waits
            ? {
                'has_receipt': 1,
                'receipt_path': path,
                'receipt_state': sameFile
                    ? original['receipt_state']
                    : ReceiptState.pending.name,
                'receipt_error': sameFile ? original['receipt_error'] : null,
                'receipt_attempts': sameFile ? original['receipt_attempts'] : 0,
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
  }
  // Its own photo, if it has one, is the server's.
  final leaves = found.isNotEmpty || fileId != null;
  if (leaves && path != null) dropped.add(path);
  await db.update(
    _table,
    {
      'receipt_state':
          (fileId == null ? ReceiptState.none : ReceiptState.uploaded).name,
      'receipt_error': null,
      'receipt_clear_pending': 0,
      'receipt_attempts': 0,
      if (leaves) 'receipt_path': null,
    },
    where: 'request_id=?',
    whereArgs: [id],
  );
}

const _receiptReady =
    "status='synced' AND server_id IS NOT NULL AND voided=0 "
    'AND void_pending=0 AND amended=0 AND amend_pending=0';
const _photoReady = "$_receiptReady AND receipt_state='pending'";

/// Uploads the photos that wait.
Future<void> _uploadPhotos(
  Database db,
  SupabaseClient client,
  String owner,
  bool Function() current,
) async {
  final waiting = await db.query(
    _table,
    columns: ['request_id'],
    where: _photoReady,
    orderBy: 'created_at',
  );
  bool slow(Map<String, Object?> row) => _slow.contains(row['request_id']);
  for (final row in [
    ...waiting.where((row) => !slow(row)),
    ...waiting.where(slow),
  ]) {
    if (!current()) return;
    final id = row['request_id'] as String;
    // Read again: it may have changed while the others were sent.
    final now = await db.query(
      _table,
      where: '$_photoReady AND request_id=?',
      whereArgs: [id],
    );
    if (now.isEmpty) continue;
    try {
      if (now.single['receipt_file_id'] case final String fileId) {
        await _compareReceipt(db, client, owner, now.single, fileId);
      } else {
        await _uploadReceipt(db, client, owner, now.single);
      }
      _slow.remove(id);
    } catch (e) {
      // It waits for the next run, without counting this one.
      debugPrint('[StoreCash] receipt: $e');
      if (e is TimeoutException) _slow.add(id);
      // An HttpException is the storage's answer about this photo alone.
      if (isWaitingForConnection(e) && e is! HttpException) return;
    }
    if (AppDatabase.instance.accountId != owner) return;
  }
}

/// Tells the server of the photos given up here.
Future<void> _sendClears(
  Database db,
  SupabaseClient client,
  String owner,
  bool Function() current,
) async {
  final given = await db.query(
    _table,
    where: '$_receiptReady AND receipt_clear_pending=1',
    orderBy: 'created_at',
  );
  for (final row in given) {
    if (!current()) return;
    try {
      await _clearReceipt(db, client, owner, row);
    } catch (e) {
      debugPrint('[StoreCash] receipt: $e');
      if (isWaitingForConnection(e)) return;
    }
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
    String? fileId;
    (String, bool)? refusal;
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
      if (fileId != null) {
        await _receiptFound(db, id, fileId);
        return _compareReceipt(db, client, owner, row, fileId);
      }
      // Cancelled or corrected elsewhere: the next read says which, and
      // takes the photo to the replacement.
      if (refusal == null || there?['voided_at'] != null) return;
      final (reason, lasting) = refusal;
      final attempts = (row['receipt_attempts'] as int? ?? 0) + 1;
      final refused = lasting || attempts >= kMaxUnknownErrorAttempts;
      await db.update(
        _table,
        refused
            ? {
                'receipt_state': ReceiptState.refused.name,
                'receipt_error': reason,
              }
            : {'receipt_attempts': attempts},
        // Unless it was dropped or moved meanwhile.
        // A file a read has brought is compared with it first.
        where:
            "request_id=? AND receipt_state='pending' AND receipt_path IS ? "
            'AND receipt_file_id IS NULL',
        whereArgs: [id, row['receipt_path']],
      );
      if (refused) StoreCashRepository.changes.value++;
      return;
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
    return _receiptFound(db, id, fileId);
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

/// The server has a file for the entry, and this device cannot tell whose. A
/// photo that waits here goes on waiting, to be compared with it.
Future<void> _receiptFound(Database db, String id, String fileId) async {
  await db.rawUpdate(
    'UPDATE $_table SET has_receipt=1, receipt_file_id=?, '
    'receipt_clear_pending=0, receipt_error=NULL, receipt_attempts=0, '
    'receipt_state=CASE '
    "WHEN $_receiptWaits THEN 'pending' ELSE 'uploaded' END "
    'WHERE request_id=?',
    [fileId, id],
  );
  StoreCashRepository.changes.value++;
}

/// Whether the photo waiting on [row] is the file the server holds. Throws
/// when the server cannot be asked now.
Future<void> _compareReceipt(
  Database db,
  SupabaseClient client,
  String owner,
  Map<String, Object?> row,
  String fileId,
) async {
  final path = row['receipt_path'] as String?;
  var same = false;
  try {
    final file = await client
        .from('files')
        .select('sha256_hex')
        .eq('id', fileId)
        .maybeSingle()
        .timeout(StoreCashRepository._timeout);
    same =
        path != null &&
        file?['sha256_hex'] == documentSha256(await File(path).readAsBytes());
  } catch (e) {
    if (isWaitingForConnection(e) ||
        classifySyncError(e).kind == SyncErrorClass.transient) {
      rethrow;
    }
    debugPrint('[StoreCash] receipt not compared: ${e.runtimeType}');
  }
  if (AppDatabase.instance.accountId != owner) return;
  await db.update(
    _table,
    {
      'receipt_state':
          (same ? ReceiptState.uploaded : ReceiptState.refused).name,
      'receipt_error': same ? null : _otherPhoto,
      'receipt_attempts': 0,
    },
    // Unless it was dropped or moved meanwhile.
    where:
        "request_id=? AND receipt_state='pending' AND receipt_path IS ? "
        'AND receipt_file_id=?',
    whereArgs: [row['request_id'], path, fileId],
  );
  StoreCashRepository.changes.value++;
}

/// The photo of this device was uploaded.
Future<void> _receiptArrived(Database db, String id, String fileId) async {
  await db.update(
    _table,
    {
      'has_receipt': 1,
      'receipt_file_id': fileId,
      'receipt_state': ReceiptState.uploaded.name,
      'receipt_error': null,
      'receipt_clear_pending': 0,
      'receipt_attempts': 0,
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

/// Why the photo cannot be stored, and whether that is certain to last. Null
/// when the answer says nothing about the photo, however often it comes.
///
/// The upload functions answer 400 to any failure of their own, and 404 to an
/// upload session that ran out: those are refusals only once they repeat.
(String, bool)? _receiptRefusal(Object error) {
  const notTaken = 'لم يقبل الخادم الصورة. أعد المحاولة أو اختر صورة أخرى.';
  const unsuitable = 'الصورة أكبر من 10 ميغابايت أو نوعها غير مدعوم.';
  if (error is FileSystemException ||
      (error is StateError && error.message == 'attachment_file_missing')) {
    return ('لم تعد الصورة موجودة على هذا الجهاز. اختر صورة أخرى.', true);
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
    402 => ('امتلأت مساحة التخزين في خطة المتجر.', true),
    403 when error is FunctionException => (
      'لا يُسمح بإرفاق صورة لهذه العملية.',
      true,
    ),
    403 => (notTaken, true),
    413 || 415 || 422 => (unsuitable, true),
    400 || 404 => (notTaken, false),
    _ => null,
  };
}
