part of 'store_cash_repository.dart';

/// What a correction does with the photo of the receipt.
enum ReceiptChange { keep, replace, none }

const _table = StoreCashRepository.table;

const _alreadyCancelled =
    'أُلغيت هذه العملية أو عُدّلت من جهاز آخر. حدّث الصفحة.';

/// Correcting an entry. One the server may have is never changed: a
/// replacement row points at it with `replaces_request_id`, and the original
/// is marked `amend_pending` until the server answers. Exactly one of the two
/// counts at any time, so both rows always change in one transaction.
extension StoreCashAmendments on StoreCashRepository {
  /// Returns the id of the entry in force afterwards: the same one when it
  /// was changed in place, otherwise its replacement's.
  ///
  /// Throws a [StateError]: `not_allowed` when [role] may not correct it, and
  /// `not_amendable` when it is cancelled, already being corrected, or being
  /// sent.
  Future<String> amend(
    String owner,
    String requestId, {
    required String role,
    required String category,
    required Money amount,
    required String currency,
    required String paymentMethod,
    required DateTime date,
    String note = '',
    String payee = '',
    ReceiptChange receipt = ReceiptChange.keep,
    String? receiptPath,
    String reason = '',
  }) async {
    if (amount.minorUnits <= 0) throw ArgumentError('amount');
    if (receipt == ReceiptChange.replace && receiptPath == null) {
      throw ArgumentError('receiptPath');
    }
    final fields = <String, Object?>{
      'category': category,
      'amount_minor': amount.minorUnits,
      'currency_code': currency.toUpperCase(),
      'payment_method': paymentMethod,
      'note': note.trim(),
      'payee': payee.trim(),
      'entry_date': cashDate(date),
    };
    final photo = switch (receipt) {
      ReceiptChange.keep => const <String, Object?>{},
      ReceiptChange.replace => _receipt(receiptPath),
      ReceiptChange.none => _receipt(null),
    };
    final db = await _db(owner);
    String? oldPhoto;
    final id = await db.transaction((txn) async {
      final rows = await txn.query(
        _table,
        where: 'request_id=?',
        whereArgs: [requestId],
      );
      if (rows.isEmpty) throw StateError('not_amendable');
      final row = rows.single;
      final entry = StoreCashEntry.fromRow(row);
      final original = entry.replacesRequestId;
      // A recorder may fix what never reached the server. A correction of an
      // entry that did reach it stays with those who keep the books.
      if (!StoreCashRepository.keepers.contains(role) &&
          !(entry.removable && entry.createdBy == owner && original == null)) {
        throw StateError('not_allowed');
      }
      if (entry.voided || entry.voidPending || entry.amendPending) {
        throw StateError('not_amendable');
      }

      if (entry.status != CashEntryStatus.synced) {
        // The server may have it as it was, and would not take the change.
        if (!entry.removable) throw StateError('not_amendable');
        final refused = entry.status == CashEntryStatus.refused;
        if (refused &&
            original != null &&
            !await _claimOriginal(txn, original)) {
          throw StateError('not_amendable');
        }
        // The server answers a known correction id with its first result.
        final newId = refused && original != null
            ? StoreCashRepository._uuid.v4()
            : requestId;
        oldPhoto = entry.receiptPath;
        await txn.update(
          _table,
          {
            ...fields,
            ...photo,
            'request_id': newId,
            'status': CashEntryStatus.pending.name,
            'error': null,
            'attempts': 0,
            'dispatched': 0,
            if (original != null) ...{
              'amend_reason': reason.trim(),
              if (receipt != ReceiptChange.keep) 'receipt_change': receipt.name,
            },
          },
          where: 'request_id=?',
          whereArgs: [requestId],
        );
        return newId;
      }

      if (!await _claimOriginal(txn, requestId)) {
        throw StateError('not_amendable');
      }
      final newId = StoreCashRepository._uuid.v4();
      // A photo whose removal still waits is not one to keep.
      final cleared =
          receipt == ReceiptChange.keep && row['receipt_clear_pending'] == 1;
      await txn.insert(_table, {
        for (final column in const ['business_id', 'kind', ..._receiptColumns])
          column: row[column],
        ...fields,
        ...cleared ? _receipt(null) : photo,
        'request_id': newId,
        'created_by': row['created_by'],
        'created_by_name': row['created_by_name'],
        'created_at': DateTime.now().toUtc().toIso8601String(),
        'status': CashEntryStatus.pending.name,
        'replaces_request_id': requestId,
        'amend_reason': reason.trim(),
        'receipt_change': (cleared ? ReceiptChange.none : receipt).name,
      });
      return newId;
    });
    await _deleteUnused(db, [?oldPhoto]);
    StoreCashRepository.changes.value++;
    return id;
  }

  /// The correction of this entry. One in force comes before one waiting, and
  /// a refused one is last.
  Future<StoreCashEntry?> replacementOf(String owner, String requestId) async {
    final rows = await (await _db(owner)).query(
      _table,
      where: 'replaces_request_id=?',
      whereArgs: [requestId],
      orderBy:
          "CASE status WHEN 'synced' THEN 0 WHEN 'pending' THEN 1 ELSE 2 END, "
          'created_at DESC',
      limit: 1,
    );
    return rows.isEmpty ? null : StoreCashEntry.fromRow(rows.single);
  }

  /// The entry this one corrects.
  Future<StoreCashEntry?> originalOf(String owner, String requestId) async {
    final original = await _originalId(await _db(owner), requestId);
    return original == null ? null : find(owner, original);
  }
}

const _receiptColumns = [
  'has_receipt',
  'receipt_file_id',
  'receipt_path',
  'receipt_state',
  'receipt_error',
  'receipt_clear_pending',
  'receipt_attempts',
];

/// The receipt columns of an entry with a new photo, or with none.
Map<String, Object?> _receipt(String? path) => {
  'has_receipt': path == null ? 0 : 1,
  'receipt_file_id': null,
  'receipt_path': path,
  'receipt_server_path': null,
  'receipt_state':
      (path == null ? ReceiptState.none : ReceiptState.pending).name,
  'receipt_error': null,
  'receipt_clear_pending': 0,
  'receipt_attempts': 0,
};

Future<String?> _originalId(DatabaseExecutor db, String requestId) async {
  final rows = await db.query(
    _table,
    columns: ['replaces_request_id'],
    where: 'request_id=?',
    whereArgs: [requestId],
  );
  return rows.isEmpty ? null : rows.single['replaces_request_id'] as String?;
}

/// Takes the original out of the totals. False when it is not in force, or
/// another correction of it already waits.
Future<bool> _claimOriginal(DatabaseExecutor db, String original) async =>
    await db.update(
      _table,
      {'amend_pending': 1, 'void_error': null},
      where:
          "request_id=? AND status='synced' AND voided=0 AND void_pending=0 "
          'AND amended=0 AND amend_pending=0',
      whereArgs: [original],
    ) >
    0;

/// Puts the original back in the totals, unless another correction waits.
Future<void> _releaseOriginal(DatabaseExecutor db, String original) =>
    db.update(
      _table,
      {'amend_pending': 0},
      where:
          'request_id=? AND NOT EXISTS (SELECT 1 FROM $_table AS other '
          "WHERE other.replaces_request_id=? AND other.status='pending')",
      whereArgs: [original, original],
    );

/// The server has the correction. What becomes of a photo still waiting here
/// is for [_settleReceipts], in the same transaction.
Future<void> _markAmended(DatabaseExecutor db, String original) => db.update(
  _table,
  {
    'amended': 1,
    'voided': 1,
    'amend_pending': 0,
    'void_pending': 0,
    'void_error': null,
  },
  where: 'request_id=?',
  whereArgs: [original],
);

/// Refuses the waiting corrections of entries cancelled or corrected
/// elsewhere. Only right once a read is complete: had the server taken one of
/// them, the same read would have brought it.
Future<int> _refuseOutdated(DatabaseExecutor db, String businessId) =>
    db.update(
      _table,
      {'status': 'refused', 'error': _alreadyCancelled, 'void_pending': 0},
      where:
          "business_id=? AND status='pending' AND replaces_request_id IN "
          '(SELECT request_id FROM $_table WHERE voided=1)',
      whereArgs: [businessId],
    );

/// Every argument has to be one the function names: an unknown one looks like
/// a server without the function, and would wait forever.
Future<Object?> _sendAmendment(
  SupabaseClient client,
  Map<String, Object?> row,
) => client
    .rpc(
      'amend_store_cash_entry',
      params: {
        'p_business_id': row['business_id'],
        'p_client_request_id': row['replaces_request_id'],
        'p_new_client_request_id': row['request_id'],
        'p_category': row['category'],
        'p_amount': Money.fromMinorUnits(
          row['amount_minor'] as int,
        ).toDecimalString(),
        'p_currency_code': row['currency_code'],
        'p_payment_method': row['payment_method'],
        'p_note': row['note'],
        'p_payee': row['payee'],
        'p_entry_date': row['entry_date'],
        'p_receipt': row['receipt_change'] ?? ReceiptChange.keep.name,
        'p_reason': row['amend_reason'],
      },
    )
    .timeout(StoreCashRepository._timeout);

/// Gives a correction that keeps the photo, and is now known to be taken, the
/// photo as it stands on its original: it may have been uploaded, dropped or
/// replaced since the correction was written. To be called before the
/// correction is marked as synced. After that it keeps its own.
///
/// Returns the path of the copy it had, to be deleted with [_deleteUnused].
Future<String?> _takeKeptReceipt(DatabaseExecutor db, String id) async {
  final found = await db.query(
    _table,
    columns: ['replaces_request_id', 'receipt_path'],
    where:
        "request_id=? AND status<>'synced' AND receipt_change='keep' "
        'AND replaces_request_id IS NOT NULL',
    whereArgs: [id],
  );
  if (found.isEmpty) return null;
  final kept = await db.query(
    _table,
    columns: _receiptColumns,
    where: 'request_id=?',
    whereArgs: [found.single['replaces_request_id']],
  );
  if (kept.isEmpty) return null;
  await db.update(_table, kept.single, where: 'request_id=?', whereArgs: [id]);
  return found.single['receipt_path'] as String?;
}

/// The server took a waiting entry or correction.
Future<void> _accept(
  Database db,
  Map<String, Object?> row,
  Object? serverId,
) async {
  final dropped = await db.transaction((txn) async {
    final id = row['request_id'] as String;
    final original = row['replaces_request_id'] as String?;
    // Does nothing when a read overtook this answer and settled both rows.
    final own = await _takeKeptReceipt(txn, id);
    await txn.update(
      _table,
      {
        'status': 'synced',
        'error': null,
        'attempts': 0,
        if (serverId is String) 'server_id': serverId,
      },
      where: 'request_id=?',
      whereArgs: [id],
    );
    if (original != null) await _markAmended(txn, original);
    return [?own, ...await _settleReceipts(txn)];
  });
  await _deleteUnused(db, dropped);
}

/// The server refused a waiting entry or correction for good. Left alone when
/// a read has meanwhile shown that the server has it.
///
/// Whoever cancelled a waiting correction wanted the expense gone, so their
/// cancellation passes to the original, which is still in force. Unless the
/// refusal says that it no longer is.
Future<void> _refuse(Database db, Map<String, Object?> row, String reason) =>
    db.transaction((txn) async {
      final id = row['request_id'] as String;
      // Read here: it may have been cancelled after it was sent.
      final waiting = await txn.query(
        _table,
        columns: ['void_pending', 'void_reason'],
        where: "request_id=? AND status='pending'",
        whereArgs: [id],
      );
      if (waiting.isEmpty) return;
      final cancelled = waiting.single['void_pending'] == 1;
      await txn.update(
        _table,
        {
          'status': 'refused',
          'error': reason,
          'void_pending': 0,
          'void_reason': null,
        },
        where: 'request_id=?',
        whereArgs: [id],
      );
      final original = row['replaces_request_id'] as String?;
      if (original == null) return;
      await _releaseOriginal(txn, original);
      if (!cancelled || reason == _alreadyCancelled) return;
      await txn.update(
        _table,
        {
          'void_pending': 1,
          'void_reason': waiting.single['void_reason'],
          'void_error': null,
          'attempts': 0,
        },
        where: 'request_id=? AND voided=0 AND amended=0 AND amend_pending=0',
        whereArgs: [original],
      );
    });
