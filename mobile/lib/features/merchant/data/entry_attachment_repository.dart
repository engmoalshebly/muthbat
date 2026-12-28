import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/config/supabase_config.dart';
import '../../../core/database/app_database.dart';
import '../../../core/security/cloud_session.dart';
import '../../../core/sync/sync_policy.dart';
import 'models/ledger_entry_model.dart';

/// The entry had a document, but neither this device nor the server has it.
class AttachmentUnavailable implements Exception {
  const AttachmentUnavailable();
}

bool isRemoteAttachment(String path) =>
    path.startsWith('http://') || path.startsWith('https://');

/// Finds the document attached to a ledger entry: this device's copy, or the
/// one kept on the server, which is then saved on the device.
class EntryAttachmentRepository {
  EntryAttachmentRepository({SupabaseClient? client}) : _injected = client;

  final SupabaseClient? _injected;

  /// Where to read the document from, or null when the entry has none.
  ///
  /// Throws when the server could not be asked, so that a missing connection
  /// is never reported as a missing document.
  Future<String?> load(LedgerEntryModel entry) async {
    final store = AppDatabase.instance;
    final serverId = await store.getServerId(entry.id) ?? entry.id;
    // The screen's copy of the entry can be older than a finished download.
    final path =
        (await store.getEntryAttachmentPath(serverId) ??
                entry.attachmentPath ??
                '')
            .trim();
    if (isRemoteAttachment(path)) return path;
    if (path.isNotEmpty && await File(path).exists()) return path;
    if (entry.syncStatus != 'synced') {
      if (path.isEmpty) return null;
      throw const AttachmentUnavailable();
    }

    final account = store.accountId;
    final client = await _signedIn(account);
    final file = await _serverFile(client, serverId);
    if (file == null) {
      if (path.isEmpty) return null;
      throw const AttachmentUnavailable();
    }
    final objectPath = file['object_path'] as String;
    final bytes = await client.storage
        .from(file['bucket_id'] as String)
        .download(objectPath)
        .timeout(const Duration(seconds: 60));
    assertSyncAccount(expected: account!, current: store.accountId);
    return store.saveDownloadedAttachment(
      entryId: serverId,
      bytes: bytes,
      fileExtension: switch (file['mime_type']) {
        'image/jpeg' => '.jpg',
        'image/png' => '.png',
        'image/webp' => '.webp',
        'application/pdf' => '.pdf',
        _ => p.url.extension(objectPath).toLowerCase(),
      },
    );
  }

  /// A short-lived address of the document of an entry this device does not
  /// keep (a customer reading a store's entry), or null when it has none.
  /// Nothing is saved on the device.
  Future<String?> remoteUrl(String entryId) async {
    final client = await _signedIn(AppDatabase.instance.accountId);
    final file = await _serverFile(client, entryId);
    if (file == null) return null;
    return client.storage
        .from(file['bucket_id'] as String)
        .createSignedUrl(file['object_path'] as String, 3600)
        .timeout(const Duration(seconds: 15));
  }

  Future<SupabaseClient> _signedIn(String? account) async {
    final client =
        _injected ??
        (SupabaseConfig.cloudReady ? Supabase.instance.client : null);
    if (client == null) throw const AttachmentUnavailable();
    if (client.auth.currentSession?.isExpired == true) {
      await client.auth.refreshSession().timeout(const Duration(seconds: 15));
    }
    requireCloudSession(client, account);
    return client;
  }

  /// The server's record of the entry's document, or null when it has none.
  Future<Map?> _serverFile(SupabaseClient client, String entryId) async {
    final rows = await client
        .from('ledger_entry_files')
        .select('files(bucket_id,object_path,mime_type)')
        .eq('entry_id', entryId)
        .limit(1)
        .timeout(const Duration(seconds: 15));
    if (rows.isEmpty) return null;
    final file = rows.single['files'];
    if (file is! Map) throw const AttachmentUnavailable();
    return file;
  }
}
