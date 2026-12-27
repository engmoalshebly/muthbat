import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../core/config/supabase_config.dart';
import '../../core/services/cloud_error_text.dart';
import 'local_ledger_store.dart';

/// One copy of the notebooks kept on the server.
class CloudNotebookCopy {
  const CloudNotebookCopy({
    required this.id,
    required this.deviceId,
    required this.deviceName,
    required this.savedAt,
    required this.notebookCount,
    required this.entryCount,
  });

  factory CloudNotebookCopy.fromJson(Map<String, dynamic> row) =>
      CloudNotebookCopy(
        id: row['id'] as String,
        deviceId: row['device_id'] as String,
        deviceName: (row['device_name'] as String?)?.trim() ?? '',
        savedAt: DateTime.parse(row['saved_at'] as String).toLocal(),
        notebookCount: (row['notebook_count'] as num).toInt(),
        entryCount: (row['entry_count'] as num).toInt(),
      );

  final String id, deviceId, deviceName;
  final DateTime savedAt;
  final int notebookCount, entryCount;
}

enum CloudBackupOutcome {
  /// The server confirmed a new copy.
  saved,

  /// The last copy already holds everything.
  upToDate,

  /// No notebook with customers or entries yet.
  nothingToSave,

  /// Off, another account's, or checked a moment ago.
  skipped,
}

/// What this phone knows about its own cloud copy.
class CloudBackupState {
  const CloudBackupState({required this.enabled, this.lastSavedAt, this.error});
  final bool enabled;
  final DateTime? lastSavedAt;

  /// Why the server refused the last copy; a lost connection is not one.
  final String? error;
}

/// Optional copies of the device notebooks in one account.
///
/// Off until the person turns it on, and tied to the account that turned it
/// on: nothing is sent while another account, or nobody, is signed in.
class NotebookCloudBackup {
  NotebookCloudBackup({LocalLedgerStore? store, SupabaseClient? client})
    : _injectedStore = store,
      _injectedClient = client;

  static final instance = NotebookCloudBackup();

  final LocalLedgerStore? _injectedStore;
  final SupabaseClient? _injectedClient;

  LocalLedgerStore get store => _injectedStore ?? LocalLedgerStore.instance;
  SupabaseClient get _client => _injectedClient ?? Supabase.instance.client;

  /// Matches the server: compressed content of one copy.
  static const maxCompressedBytes = 4 * 1024 * 1024;
  static const _checkEvery = Duration(minutes: 10);
  static const _timeout = Duration(seconds: 60);

  static const _accountKey = 'notebook_cloud_backup_account';
  static const _deviceKey = 'notebook_cloud_backup_device';
  static const _fingerprintKey = 'notebook_cloud_backup_fingerprint';
  static const _savedAtKey = 'notebook_cloud_backup_saved_at';
  static const _errorKey = 'notebook_cloud_backup_error';

  DateTime? _lastCheck;
  Future<CloudBackupOutcome>? _running;

  /// The account that can use cloud copies now, or null.
  String? get account {
    if (_injectedClient == null && !SupabaseConfig.cloudReady) return null;
    try {
      return _client.auth.currentUser?.id;
    } catch (_) {
      return null;
    }
  }

  Future<CloudBackupState> state() async {
    final prefs = await SharedPreferences.getInstance();
    final owner = account;
    if (owner == null || prefs.getString(_accountKey) != owner) {
      return const CloudBackupState(enabled: false);
    }
    return CloudBackupState(
      enabled: true,
      lastSavedAt: DateTime.tryParse(
        prefs.getString(_savedAtKey) ?? '',
      )?.toLocal(),
      error: prefs.getString(_errorKey),
    );
  }

  Future<void> enable() async {
    final owner = account;
    if (owner == null) throw StateError('سجّل الدخول لتفعيل النسخ السحابي.');
    final prefs = await SharedPreferences.getInstance();
    await _forgetProgress(prefs);
    await prefs.setString(_accountKey, owner);
  }

  /// Stops new copies. The saved ones stay until [deleteAll].
  Future<void> disable() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_accountKey);
    await _forgetProgress(prefs);
  }

  Future<void> _forgetProgress(SharedPreferences prefs) async {
    _lastCheck = null;
    await prefs.remove(_fingerprintKey);
    await prefs.remove(_savedAtKey);
    await prefs.remove(_errorKey);
  }

  Future<String> deviceId() async {
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getString(_deviceKey);
    if (existing != null) return existing;
    final id = const Uuid().v4();
    await prefs.setString(_deviceKey, id);
    return id;
  }

  static String get _deviceName => Platform.isAndroid
      ? 'هاتف أندرويد'
      : Platform.isIOS
      ? 'آيفون'
      : 'جهاز آخر';

  /// Quietly while the app is open: sends a copy when something changed.
  /// Never throws.
  Future<void> runQuietly(String owner) async {
    final now = DateTime.now();
    if (_lastCheck != null && now.difference(_lastCheck!) < _checkEvery) return;
    if (account != owner) return;
    _lastCheck = now;
    try {
      await backUp();
    } catch (e) {
      debugPrint('[NotebookBackup] deferred: ${e.runtimeType}');
    }
  }

  /// Sends a copy now unless the last one already holds everything. A refusal
  /// is thrown, and kept so the page can show it later.
  Future<CloudBackupOutcome> backUp() {
    return _running ??= _backUp().whenComplete(() => _running = null);
  }

  Future<CloudBackupOutcome> _backUp() async {
    final prefs = await SharedPreferences.getInstance();
    final owner = account;
    bool allowed() =>
        owner != null &&
        account == owner &&
        prefs.getString(_accountKey) == owner;
    if (!allowed()) return CloudBackupOutcome.skipped;
    if (!(await store.backupStatus()).hasData) {
      return CloudBackupOutcome.nothingToSave;
    }
    final copy = await store.backupAll();
    if (copy.fingerprint == prefs.getString(_fingerprintKey)) {
      return CloudBackupOutcome.upToDate;
    }
    try {
      final packed = await compute(_pack, copy.text);
      if (packed.notebooks == 0) {
        // The server keeps copies of notebooks; it has no use for a file
        // with personal expenses alone.
        throw StateError(
          'النسخ السحابي يحتاج دفترًا على الجهاز. '
          'احفظ مصروفاتك بخيار «حفظ نسخة على الجهاز».',
        );
      }
      if (packed.bytes > maxCompressedBytes) {
        throw StateError(
          'حجم الدفاتر أكبر من أن يُحفظ في السحابة. استخدم «حفظ نسخة على الجهاز».',
        );
      }
      final body = {
        'action': 'save',
        'deviceId': await deviceId(),
        'deviceName': _deviceName,
        'fingerprint': copy.fingerprint,
        'notebookCount': packed.notebooks,
        'entryCount': packed.entries,
        'content': packed.content,
      };
      // Signed out, switched off or changed account while it was prepared.
      if (!allowed()) return CloudBackupOutcome.skipped;
      final response = await _client.functions
          .invoke('notebook-backup', body: body)
          .timeout(_timeout);
      final savedAt = DateTime.tryParse(
        ((response.data as Map?)?['savedAt'] ?? '').toString(),
      );
      if (savedAt == null) throw const FormatException('no confirmation');
      if (!allowed()) return CloudBackupOutcome.skipped;
      await prefs.setString(_fingerprintKey, copy.fingerprint);
      await prefs.setString(_savedAtKey, savedAt.toUtc().toIso8601String());
      await prefs.remove(_errorKey);
      await store.markBackedUp(copy.fingerprint, at: savedAt);
      return CloudBackupOutcome.saved;
    } catch (e) {
      // Signing in again or waiting a little settles these by itself.
      final passing =
          isWaitingForConnection(e) ||
          (e is FunctionException && (e.status == 401 || e.status == 429));
      if (!passing && allowed()) {
        await prefs.setString(_errorKey, errorText(e));
      }
      rethrow;
    }
  }

  /// This account's copies, newest first.
  Future<List<CloudNotebookCopy>> copies() async {
    final rows = await _client
        .rpc('my_notebook_backups')
        .timeout(const Duration(seconds: 20));
    return [
      for (final row in rows as List)
        CloudNotebookCopy.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  }

  Future<LocalRestoreResult> restore(String backupId) async {
    final owner = account;
    final response = await _client.functions
        .invoke(
          'notebook-backup',
          body: {'action': 'read', 'backupId': backupId},
        )
        .timeout(_timeout);
    final content = (response.data as Map)['content'] as String;
    final text = await compute(_unpack, content);
    if (account != owner) throw StateError('تغير الحساب. أعد فتح الصفحة.');
    return store.restoreDetailed(text);
  }

  Future<void> deleteAll() async {
    // A copy on its way would arrive after the deletion.
    try {
      await _running;
    } catch (_) {}
    await _client
        .rpc('delete_my_notebook_backups')
        .timeout(const Duration(seconds: 20));
    await _forgetProgress(await SharedPreferences.getInstance());
  }

  static String errorText(Object error) {
    if (error is StateError) return error.message;
    if (error is FunctionException) {
      final details = error.details;
      final problem = details is Map ? details['error'] : null;
      final code = problem is Map ? problem['code'] : null;
      if (code == 'backup_too_large' || error.status == 413) {
        return 'حجم الدفاتر أكبر من أن يُحفظ في السحابة. استخدم «حفظ نسخة على الجهاز».';
      }
      if (code == 'backup_not_found') {
        return 'لم تعد هذه النسخة موجودة. حدّث القائمة واختر نسخة أخرى.';
      }
      if (error.status == 429) {
        return 'محاولات كثيرة في وقت قصير. انتظر قليلًا ثم أعد المحاولة.';
      }
      if (error.status == 401 || error.status == 403) {
        return 'أعد تسجيل الدخول لإكمال النسخ السحابي.';
      }
      return 'تعذر حفظ النسخة أو قراءتها الآن. بيانات دفترك على الجهاز كما هي.';
    }
    return cloudErrorText(
      error,
      fallback:
          'تعذر إكمال النسخ السحابي الآن. بيانات دفترك على الجهاز كما هي.',
    );
  }
}

({String content, int bytes, int notebooks, int entries}) _pack(String text) {
  final notebooks = (jsonDecode(text) as Map)['notebooks'] as List;
  var entries = 0;
  for (final notebook in notebooks) {
    final doc = jsonDecode((notebook as Map)['payload'] as String) as Map;
    entries += (doc['entries'] as List).length;
  }
  final packed = gzip.encode(utf8.encode(text));
  return (
    content: base64Encode(packed),
    bytes: packed.length,
    notebooks: notebooks.length,
    entries: entries,
  );
}

/// Stops while unpacking once the text passes what a restore accepts.
String _unpack(String content) {
  final out = BytesBuilder(copy: false);
  final sink = gzip.decoder.startChunkedConversion(
    _LimitedSink(out, LocalLedgerStore.maxBackupBytes),
  );
  final bytes = base64Decode(content);
  for (var i = 0; i < bytes.length; i += 65536) {
    sink.add(
      bytes.sublist(i, i + 65536 > bytes.length ? bytes.length : i + 65536),
    );
  }
  sink.close();
  return utf8.decode(out.takeBytes());
}

class _LimitedSink implements Sink<List<int>> {
  _LimitedSink(this.out, this.limit);
  final BytesBuilder out;
  final int limit;

  @override
  void add(List<int> data) {
    if (out.length + data.length > limit) {
      throw StateError('النسخة أكبر من الحجم المدعوم.');
    }
    out.add(data);
  }

  @override
  void close() {}
}
