import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/config/supabase_config.dart';
import '../../../core/database/app_database.dart';
import '../../../core/security/cloud_session.dart';
import '../../../core/sync/sync_policy.dart';
import 'store_cash_entry.dart';
import 'store_cash_repository.dart';

/// Finds the photo of an entry's receipt: this device's copy, or the server's,
/// which is then kept on the device. A photo refused because the entry has
/// another is not its receipt.
class CashReceiptRepository {
  CashReceiptRepository({SupabaseClient? client}) : _injected = client;

  final SupabaseClient? _injected;
  static const _timeout = Duration(seconds: 15);
  static const _table = StoreCashRepository.table;

  /// Null when there is no photo to show: the entry has none, or its photo has
  /// not reached the server and is not on this device.
  ///
  /// Throws when the server could not be asked, so that a missing connection
  /// is never reported as a missing photo.
  Future<File?> load(StoreCashEntry entry) async {
    final store = AppDatabase.instance;
    final account = store.accountId;
    final db = await store.database;
    // The screen's copy of the entry can be older than a finished upload.
    final rows = await db.query(
      _table,
      columns: ['receipt_path', 'receipt_file_id', 'receipt_state'],
      where: 'request_id=?',
      whereArgs: [entry.requestId],
    );
    final row = rows.isEmpty ? const <String, Object?>{} : rows.single;
    final fileId = row['receipt_file_id'] as String? ?? entry.receiptFileId;
    final paths = [
      if (fileId == null || row['receipt_state'] != ReceiptState.refused.name)
        row['receipt_path'] as String?,
      // A correction that kept the photo shares it with its original.
      if (fileId != null)
        for (final other in await db.query(
          _table,
          columns: ['receipt_path', 'receipt_server_path', 'receipt_state'],
          where: 'receipt_file_id=?',
          whereArgs: [fileId],
        )) ...[
          if (!_waits(other)) other['receipt_path'] as String?,
          other['receipt_server_path'] as String?,
        ],
    ];
    for (final path in paths.nonNulls) {
      final file = File(path);
      if (await file.exists()) return file;
    }
    if (fileId == null) return null;

    final client =
        _injected ??
        (SupabaseConfig.cloudReady ? Supabase.instance.client : null);
    if (client == null) throw CloudSessionRequired();
    if (_injected == null) await openCloudSession();
    requireCloudSession(client, account);
    final stored = await client
        .from('files')
        .select('bucket_id,object_path')
        .eq('id', fileId)
        .single()
        .timeout(_timeout);
    final objectPath = stored['object_path'] as String;
    final url = await client.storage
        .from(stored['bucket_id'] as String)
        .createSignedUrl(objectPath, 900)
        .timeout(_timeout);
    final answer = await http
        .get(Uri.parse(url))
        .timeout(const Duration(seconds: 60));
    if (answer.statusCode != 200) {
      throw HttpException('receipt_download_${answer.statusCode}');
    }
    assertSyncAccount(expected: account!, current: store.accountId);
    return File(
      await store.saveDownloadedFile(
        bytes: answer.bodyBytes,
        fileExtension: p.url.extension(objectPath).toLowerCase(),
        // Beside a photo of this device that waits or was refused, not over it.
        link: (db, path) => db.rawUpdate(
          'UPDATE $_table SET receipt_server_path=?1, receipt_path=CASE '
          "WHEN receipt_state IN ('pending','refused') THEN receipt_path "
          'ELSE ?1 END WHERE receipt_file_id=?2',
          [path, fileId],
        ),
      ),
    );
  }

  static bool _waits(Map<String, Object?> row) =>
      row['receipt_state'] == ReceiptState.pending.name ||
      row['receipt_state'] == ReceiptState.refused.name;
}
