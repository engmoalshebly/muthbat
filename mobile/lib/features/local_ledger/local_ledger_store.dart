import '../../core/finance/currency_info.dart';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../../core/database/db_encryption.dart';
import '../../core/database/sqlcipher_migration.dart';
import '../../core/config/env.dart';
import '../../core/config/supabase_config.dart';
import '../../core/finance/money.dart';
import '../../core/security/encrypted_backup.dart';

typedef JsonMap = Map<String, dynamic>;

/// A separate, durable notebook, never consumed by the account sync queue.
/// Monetary values are integer ten-thousandths; balances are derived from
/// immutable entries, including reversals, rather than editable totals.
class LocalLedgerStore {
  LocalLedgerStore({
    DatabaseFactory? factory,
    String? databasePath,
    DbEncryptionKeyStore? keyStore,
  }) : _factory = factory ?? debugDatabaseFactory ?? databaseFactory,
       _path = databasePath,
       // A custom factory (explicit or via the debug hook) only ever comes
       // from tests (local_ledger_store_test / local_ledger_ui_test /
       // widget_test), which use plain sqflite_common_ffi and have no use
       // for SQLCipher passwords.
       _useEncryption = factory == null && debugDatabaseFactory == null,
       _keyStore = keyStore ?? DbEncryptionKeyStore();

  static final instance = LocalLedgerStore();

  /// Test-only hook — see [AppDatabase.debugDatabaseFactory] for the same
  /// pattern and rationale. Must never be set outside tests.
  static DatabaseFactory? debugDatabaseFactory;

  final DatabaseFactory _factory;
  final String? _path;
  final bool _useEncryption;
  final DbEncryptionKeyStore _keyStore;
  Future<Database>? _opening;
  static const _uuid = Uuid();
  static const maxMinor = 999999999999999;
  static const _dbFileName = 'muthbat_local_notebooks.db';

  String get databaseFileName => _databaseFileName;

  String get _environmentNamespace {
    final uri = Uri.tryParse(SupabaseConfig.effectiveUrl);
    final project = uri == null || uri.host.isEmpty
        ? 'offline'
        : uri.hasPort
        ? '${uri.host}_${uri.port}'
        : uri.host;
    return '${EnvConfig.env.name}_$project'.replaceAll(
      RegExp(r'[^a-zA-Z0-9_-]'),
      '_',
    );
  }

  String get _databaseFileName =>
      'muthbat_${_environmentNamespace}_local_notebooks.db';

  Future<Database> get database => _opening ??= _open();

  Future<Database> _open() async {
    final directory = await _factory.getDatabasesPath();
    final location = _path ?? path.join(directory, _databaseFileName);
    await _migratePreviousEnvironmentFile(directory, location);

    Future<void> onCreate(Database db, int _) async {
      await db.execute(
        'CREATE TABLE notebooks (id TEXT PRIMARY KEY, document TEXT NOT NULL)',
      );
      await db.execute(
        'CREATE TABLE settings (id INTEGER PRIMARY KEY CHECK(id=1), active_id TEXT)',
      );
    }

    if (!_useEncryption) {
      return _factory.openDatabase(
        location,
        options: OpenDatabaseOptions(version: 1, onCreate: onCreate),
      );
    }

    final passphrase = await _keyStore.passphraseFor(_databaseFileName);
    await migratePlaintextSqliteToEncrypted(
      path: location,
      passphrase: passphrase,
      minimumSchemaVersion: 1,
      minimumSchemaTables: const ['notebooks', 'settings'],
    );
    // Older SQLCipher exports copied the tables but left user_version at 0.
    // sqflite then runs onCreate against those existing tables. Repair only
    // the complete notebook schema; never reset or overwrite its contents.
    if (await File(location).exists()) {
      final existing = await _factory.openDatabase(
        location,
        options: SqlCipherOpenDatabaseOptions(password: passphrase),
      );
      try {
        if (await existing.getVersion() == 0) {
          final tables = await existing.rawQuery(
            "SELECT name FROM sqlite_master WHERE type='table' "
            "AND name IN ('notebooks', 'settings')",
          );
          final names = tables.map((row) => row['name']).toSet();
          if (names.contains('notebooks') && names.contains('settings')) {
            await existing.setVersion(1);
          } else if (names.isNotEmpty) {
            throw StateError('Incomplete local notebook schema');
          }
        }
      } finally {
        await existing.close();
      }
    }
    return _factory.openDatabase(
      location,
      options: SqlCipherOpenDatabaseOptions(
        version: 1,
        password: passphrase,
        onCreate: onCreate,
      ),
    );
  }

  Future<void> _migratePreviousEnvironmentFile(
    String directory,
    String location,
  ) async {
    if (_path != null || await File(location).exists()) return;
    final previous = path.join(directory, _dbFileName);
    if (!await File(previous).exists()) return;

    final prefs = await SharedPreferences.getInstance();
    const claimKey = 'muthbat_legacy_notebook_claim_v1';
    final claim = prefs.getString(claimKey);
    final claimValue = _environmentNamespace;
    if (claim != null && claim != claimValue) return;
    if (!await prefs.setString(claimKey, claimValue)) {
      throw StateError('Unable to reserve legacy notebook storage.');
    }

    if (_useEncryption) {
      final previousPassphrase = await _keyStore.passphraseFor(_dbFileName);
      await migratePlaintextSqliteToEncrypted(
        path: previous,
        passphrase: previousPassphrase,
        minimumSchemaVersion: 1,
        minimumSchemaTables: const ['notebooks', 'settings'],
      );
      if (!await _keyStore.copyPassphrase(
        sourceFileName: _dbFileName,
        targetFileName: _databaseFileName,
      )) {
        throw StateError(
          'Cannot safely isolate the local notebook: encryption key is missing.',
        );
      }
    }
    await File(previous).copy(location);
  }

  Future<JsonMap?> current() async {
    final db = await database;
    final rows = await db.rawQuery(
      'SELECT n.document FROM notebooks n JOIN settings s ON s.active_id=n.id WHERE s.id=1',
    );
    return rows.isEmpty
        ? null
        : jsonDecode(rows.first['document'] as String) as JsonMap;
  }

  Future<List<JsonMap>> notebooks() async {
    final db = await database;
    final rows = await db.query('notebooks');
    return rows
        .map((row) => jsonDecode(row['document'] as String) as JsonMap)
        .toList();
  }

  Future<void> selectNotebook(String id) async {
    final db = await database;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'notebooks',
        where: 'id = ?',
        whereArgs: [id],
      );
      if (rows.isEmpty) throw StateError('الدفتر غير موجود');
      await txn.insert('settings', {
        'id': 1,
        'active_id': id,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  Future<void> create(String name, String currency) async {
    final doc = <String, dynamic>{
      'version': 1,
      'id': _uuid.v4(),
      'name': name.trim().isEmpty ? 'حساباتي' : name.trim(),
      'currency': currency,
      'created_at': DateTime.now().toUtc().toIso8601String(),
      'customers': <JsonMap>[],
      'entries': <JsonMap>[],
      'owner_id': null,
      'transfer_state': 'local',
      'transfer_checkpoint': 'not_started',
      'transfer_backup_path': null,
      'server_business_id': null,
    };
    validate(doc);
    final db = await database;
    await db.transaction((txn) async {
      final active = await txn.query('settings');
      if (active.isNotEmpty && active.first['active_id'] != null) {
        throw StateError('يوجد دفتر بالفعل. افتحه أو صدّر نسخة منه أولاً.');
      }
      await txn.insert('notebooks', {
        'id': doc['id'],
        'document': jsonEncode(doc),
      });
      await txn.insert('settings', {
        'id': 1,
        'active_id': doc['id'],
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  Future<T> _edit<T>(T Function(JsonMap) action, {String? notebookId}) async {
    final db = await database;
    return db.transaction((txn) async {
      final rows = notebookId == null
          ? await txn.rawQuery(
              'SELECT n.document FROM notebooks n JOIN settings s ON s.active_id=n.id WHERE s.id=1',
            )
          : await txn.query(
              'notebooks',
              columns: ['document'],
              where: 'id=?',
              whereArgs: [notebookId],
            );
      if (rows.isEmpty) throw StateError('لا يوجد دفتر محلي');
      final doc = jsonDecode(rows.first['document'] as String) as JsonMap;
      final result = action(doc);
      validate(doc);
      await txn.update(
        'notebooks',
        {'document': jsonEncode(doc)},
        where: 'id=?',
        whereArgs: [doc['id']],
      );
      return result;
    });
  }

  /// Create a customer without adding a financial entry.
  Future<String> addCustomer(
    String name, {
    required String phone,
    String description = '',
  }) => _edit((doc) {
    if (doc['transfer_state'] != 'local') {
      throw StateError('لا يمكن إضافة عميل إلى دفتر قيد النقل أو منقول');
    }
    final value = name.trim();
    if (value.length < 2 || value.length > 120) {
      throw const FormatException('اسم العميل من حرفين إلى 120 حرفًا');
    }
    final customers = doc['customers'] as List;
    if (customers.any(
      (c) => normalizeName(c['name']) == normalizeName(value),
    )) {
      throw const FormatException('هذا العميل موجود بالفعل في الدفتر');
    }
    if (phone.trim().isEmpty) {
      throw const FormatException('رقم هاتف العميل مطلوب');
    }
    final phoneInput = normalizeDigits(phone.trim());
    final normalizedPhone = phoneInput.replaceAll(RegExp(r'[^0-9]'), '');
    if (!RegExp(r'^\+?[0-9\s()-]+$').hasMatch(phoneInput) ||
        normalizedPhone.length < 7 ||
        normalizedPhone.length > 15) {
      throw const FormatException('أدخل رقم هاتف صحيحًا من 7 إلى 15 رقمًا');
    }
    if (description.trim().length > 500) {
      throw const FormatException('وصف العميل لا يتجاوز 500 حرف');
    }
    final id = _uuid.v4();
    customers.add({
      'id': id,
      'name': value,
      'phone': normalizedPhone,
      if (description.trim().isNotEmpty) 'description': description.trim(),
    });
    return id;
  });

  static bool matchesCustomer(Map customer, String query) {
    final text = query.trim();
    if (text.isEmpty) return true;
    if (normalizeName(
      customer['name'].toString(),
    ).contains(normalizeName(text))) {
      return true;
    }
    final digits = normalizeDigits(text).replaceAll(RegExp(r'[^0-9]'), '');
    final phone = normalizeDigits(
      customer['phone']?.toString() ?? '',
    ).replaceAll(RegExp(r'[^0-9]'), '');
    return digits.isNotEmpty && phone.contains(digits);
  }

  Future<String> record({
    String? customerId,
    String? customerName,
    required String type,
    required String amount,
    String description = '',
    DateTime? occurredAt,
    String? category,
    String? requestId,
    String? currency,
  }) {
    return _edit((doc) {
      final descriptionIssue = descriptionError(description);
      if (descriptionIssue != null) throw FormatException(descriptionIssue);
      if (requestId != null) {
        final existing = (doc['entries'] as List)
            .where((e) => e['request_id'] == requestId)
            .firstOrNull;
        if (existing != null) {
          final fingerprint = jsonEncode([
            customerId,
            customerName?.trim(),
            type,
            normalizeDigits(amount),
            description.trim(),
            occurredAt?.toUtc().toIso8601String(),
            category?.trim(),
            // Added with multi-currency notebooks; absent before, so older
            // saved requests keep matching.
            ?currency,
          ]);
          if (existing['request_payload'] != fingerprint) {
            throw StateError('تغيّرت بيانات طلب محفوظ؛ افتح عملية جديدة');
          }
          return existing['customer_id'] as String;
        }
      }
      if (doc['transfer_state'] != 'local') {
        throw StateError(
          'الدفتر قيد النقل أو نُقل للحساب. أكمل النقل قبل التعديل.',
        );
      }
      if (!{'debt', 'payment', 'discount'}.contains(type)) {
        throw const FormatException('نوع العملية غير صالح');
      }
      final code = currency ?? doc['currency'] as String;
      if (!supportedCurrencies.contains(code)) {
        throw const FormatException('العملة غير مدعومة');
      }
      final currencyInfo = CurrencyCatalog.forCode(code);
      final money = Money.tryParse(normalizeDigits(amount));
      if (money == null ||
          money.minorUnits <= 0 ||
          money.minorUnits > maxMinor) {
        throw const FormatException(
          'أدخل مبلغًا موجبًا صالحًا ضمن الحد المسموح',
        );
      }
      if (!money.fitsScale(currencyInfo.decimalScale)) {
        throw FormatException(
          currencyInfo.decimalScale == 0
              ? 'أدخل مبلغًا بدون كسور لعملة ${currencyInfo.name}'
              : 'أدخل مبلغًا بحد أقصى ${currencyInfo.decimalScale} منازل عشرية لعملة ${currencyInfo.name}',
        );
      }
      final customers = doc['customers'] as List;
      final id = customerId ?? _uuid.v4();
      if (customerId == null) {
        final name = (customerName ?? '').trim();
        if (name.length < 2 || name.length > 120) {
          throw const FormatException('اسم العميل من حرفين إلى 120 حرفًا');
        }
        if (customers.any(
          (c) => normalizeName(c['name']) == normalizeName(name),
        )) {
          throw const FormatException('الاسم موجود؛ اختر العميل من القائمة');
        }
        customers.add({'id': id, 'name': name});
      } else if (!customers.any((c) => c['id'] == id)) {
        throw const FormatException('العميل غير موجود');
      }
      if (type == 'discount' &&
          money.minorUnits > balance(doc, id, currency: code)) {
        throw FormatException(
          'الخصم لا يتجاوز الدين المستحق بعملة ${currencyInfo.name}',
        );
      }
      final isDefault = code == doc['currency'];
      // A second currency makes older app versions refuse the notebook
      // instead of reading its amounts in the wrong currency.
      if (!isDefault) doc['version'] = 2;
      (doc['entries'] as List).add({
        'id': _uuid.v4(),
        'request_id': ?requestId,
        if (requestId != null)
          'request_payload': jsonEncode([
            customerId,
            customerName?.trim(),
            type,
            normalizeDigits(amount),
            description.trim(),
            occurredAt?.toUtc().toIso8601String(),
            category?.trim(),
            ?currency,
          ]),
        'created_at': DateTime.now().toUtc().toIso8601String(),
        'customer_id': id,
        'type': type,
        'minor': money.minorUnits,
        if (!isDefault) 'currency': code,
        'direction': type == 'debt' ? 'debit' : 'credit',
        'description': description.trim().isEmpty
            ? labels[type]!
            : description.trim(),
        'occurred_at': (occurredAt ?? DateTime.now()).toUtc().toIso8601String(),
        if (category != null) 'category': category.trim(),
        'reverses': null,
      });
      return id;
    });
  }

  Future<void> reverse(String entryId, String reason) => _edit((doc) {
    if (doc['transfer_state'] != 'local') {
      throw StateError('لا يمكن تعديل دفتر قيد النقل');
    }
    final entries = doc['entries'] as List;
    final matches = entries.where((e) => e['id'] == entryId).toList();
    if (matches.length != 1 ||
        matches.first['type'] == 'reversal' ||
        entries.any((e) => e['reverses'] == entryId)) {
      throw const FormatException(
        'هذه العملية غير قابلة للعكس أو عُكست سابقًا',
      );
    }
    if (reason.trim().length < 2) throw const FormatException('اكتب سبب العكس');
    final original = matches.first;
    entries.add({
      'id': _uuid.v4(),
      'customer_id': original['customer_id'],
      'type': 'reversal',
      'minor': original['minor'],
      if (original['currency'] != null) 'currency': original['currency'],
      'direction': original['direction'] == 'debit' ? 'credit' : 'debit',
      'description': reason.trim(),
      'occurred_at': DateTime.now().toUtc().toIso8601String(),
      'reverses': entryId,
    });
  });

  /// Persist the recipient and freeze the snapshot BEFORE making a network call.
  /// A timeout is ambiguous, so only a retry for the same account is allowed.
  Future<JsonMap> reserveTransfer(
    String userId, {
    JsonMap? expectedSnapshot,
  }) => _edit((doc) {
    if (expectedSnapshot != null &&
        transferFingerprint(doc) != transferFingerprint(expectedSnapshot)) {
      throw StateError('تغيّر الدفتر أثناء المراجعة. راجع بياناته قبل النقل.');
    }
    if ((doc['entries'] as List).length > 20000 ||
        (doc['customers'] as List).length > 5000) {
      throw StateError(
        'هذا الدفتر يتجاوز حجم النقل الحالي. يبقى متاحًا محليًا وللنسخ الاحتياطي.',
      );
    }
    if (doc['owner_id'] != null && doc['owner_id'] != userId) {
      throw StateError('هذا الدفتر مرتبط بحساب آخر');
    }
    doc['owner_id'] = userId;
    if (doc['transfer_state'] != 'complete') {
      doc['transfer_state'] = 'transferring';
      if (doc['transfer_checkpoint'] == null ||
          doc['transfer_checkpoint'] == 'not_started') {
        doc['transfer_checkpoint'] = 'reserved';
      }
    }
    return jsonDecode(jsonEncode(doc)) as JsonMap;
  }, notebookId: expectedSnapshot?['id'] as String?);

  Future<void> markTransferCheckpoint(
    String userId,
    String checkpoint, {
    String? backupPath,
    String? notebookId,
  }) => _edit((doc) {
    if (doc['owner_id'] != userId) {
      throw StateError('تغيّر الحساب أثناء النقل');
    }
    if (!{
      'reserved',
      'backup_created',
      'uploaded',
      'verified',
    }.contains(checkpoint)) {
      throw ArgumentError.value(checkpoint, 'checkpoint');
    }
    const order = [
      'not_started',
      'reserved',
      'backup_created',
      'uploaded',
      'verified',
      'complete',
    ];
    if (order.indexOf(checkpoint) >
        order.indexOf(doc['transfer_checkpoint'] ?? 'reserved')) {
      doc['transfer_checkpoint'] = checkpoint;
    }
    if (backupPath != null) doc['transfer_backup_path'] = backupPath;
  }, notebookId: notebookId);

  Future<void> completeTransfer(
    String userId,
    String businessId, {
    String? notebookId,
  }) => _edit((doc) {
    if (doc['owner_id'] != userId) throw StateError('تغيّر الحساب أثناء النقل');
    if (doc['transfer_checkpoint'] != 'verified' &&
        doc['transfer_checkpoint'] != 'complete') {
      throw StateError('يجب التحقق من بيانات الخادم قبل إكمال النقل.');
    }
    if (doc['server_business_id'] != null &&
        doc['server_business_id'] != businessId) {
      throw StateError('هذا الدفتر مرتبط بنشاط آخر.');
    }
    doc['transfer_state'] = 'complete';
    doc['transfer_checkpoint'] = 'complete';
    doc['server_business_id'] = businessId;
  }, notebookId: notebookId);

  /// [password]: when given, the returned file is wrapped in an
  /// [EncryptedBackupCodec] envelope. Omitted for backward compatibility with
  /// existing plain-JSON backups and the current restore/decodeBackup tests.
  Future<String> backup({String? password}) async {
    final doc = await current();
    if (doc == null) throw StateError('لا يوجد دفتر');
    return encodeBackup(doc, password: password);
  }

  /// Every notebook on this device in one file, so a restore after losing the
  /// phone brings back all of them, not only the one that happened to be
  /// open. Returns the text and the content fingerprint to pass to
  /// [markBackedUp] once the file is confirmed saved.
  Future<({String text, String fingerprint})> backupAll({
    String? password,
  }) async {
    final db = await database;
    final docs = await _allDocuments(db);
    if (docs.isEmpty) throw StateError('لا يوجد دفتر');
    final notebooks = <JsonMap>[];
    for (final doc in docs) {
      validate(doc);
      final payload = jsonEncode(doc);
      notebooks.add({
        'payload': payload,
        'sha256': sha256.convert(utf8.encode(payload)).toString(),
      });
    }
    final envelope = jsonEncode({
      'format': bundleFormat,
      'version': 1,
      'created_at': DateTime.now().toUtc().toIso8601String(),
      'notebooks': notebooks,
    });
    final text = password == null || password.isEmpty
        ? envelope
        : await EncryptedBackupCodec.encrypt(envelope, password);
    // A backup the app could not read back is worse than none: refuse to
    // hand it out, so it is never recorded as protecting the data.
    try {
      decodeBackupBundle(envelope);
      if (utf8.encode(text).length > maxBackupBytes) {
        throw const FormatException('too large');
      }
    } on FormatException {
      throw StateError(
        'حجم الدفاتر أكبر من أن يُحفظ في نسخة واحدة. انسخ كل دفتر على حدة.',
      );
    }
    return (text: text, fingerprint: _contentFingerprint(docs));
  }

  static const bundleFormat = 'muthbat-notebooks';
  static const maxBackupBytes = 20 * 1024 * 1024;

  /// Unbacked local work exists once a notebook still kept on this device
  /// differs from what the last confirmed backup contained.
  Future<LocalBackupStatus> backupStatus() async {
    final db = await database;
    await _ensureBackupState(db);
    final docs = await _allDocuments(db);
    final rows = await db.query('backup_state', where: 'id = 1');
    final row = rows.isEmpty ? null : rows.single;
    final last = row == null
        ? null
        : DateTime.tryParse(row['last_backup_at'] as String? ?? '');
    final hasData = docs.any(
      (doc) =>
          doc['transfer_state'] != 'complete' &&
          ((doc['entries'] as List).isNotEmpty ||
              (doc['customers'] as List).isNotEmpty),
    );
    return LocalBackupStatus(
      lastBackupAt: last,
      hasData: hasData,
      hasUnbackedChanges:
          hasData && row?['fingerprint'] != _contentFingerprint(docs),
    );
  }

  /// Records a backup only after the file was saved or handed to another app.
  Future<void> markBackedUp(String fingerprint, {DateTime? at}) async {
    final db = await database;
    await _ensureBackupState(db);
    await db.insert('backup_state', {
      'id': 1,
      'last_backup_at': (at ?? DateTime.now()).toUtc().toIso8601String(),
      'fingerprint': fingerprint,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  // Added after schema version 1 shipped; created on first use so existing
  // notebook files never need a migration that could touch their contents.
  static Future<void> _ensureBackupState(DatabaseExecutor db) => db.execute(
    'CREATE TABLE IF NOT EXISTS backup_state ('
    'id INTEGER PRIMARY KEY CHECK(id=1), last_backup_at TEXT, fingerprint TEXT)',
  );

  static Future<List<JsonMap>> _allDocuments(DatabaseExecutor db) async {
    final rows = await db.query('notebooks', orderBy: 'id');
    return rows
        .map((row) => jsonDecode(row['document'] as String) as JsonMap)
        .toList();
  }

  /// Financial content of the notebooks still kept only on this device.
  /// Transferred notebooks live on the server and do not need a backup.
  static String _contentFingerprint(List<JsonMap> docs) => sha256
      .convert(
        utf8.encode(
          docs
              .where((doc) => doc['transfer_state'] != 'complete')
              .map(transferFingerprint)
              .join(','),
        ),
      )
      .toString();

  /// Excludes transfer progress so a retry can validate the same financial snapshot.
  static String transferFingerprint(JsonMap doc) => sha256
      .convert(
        utf8.encode(
          jsonEncode({
            'id': doc['id'],
            'name': doc['name'],
            'currency': doc['currency'],
            'customers': doc['customers'],
            'entries': doc['entries'],
          }),
        ),
      )
      .toString();

  static Future<String> encodeBackup(JsonMap doc, {String? password}) async {
    validate(doc);
    final payload = jsonEncode(doc);
    final envelope = jsonEncode({
      'format': 'muthbat-notebook',
      'version': 1,
      'payload': payload,
      'sha256': sha256.convert(utf8.encode(payload)).toString(),
    });
    if (password == null || password.isEmpty) return envelope;
    return EncryptedBackupCodec.encrypt(envelope, password);
  }

  /// Validate everything before touching storage; never replace another
  /// notebook. [password] is required only when [text] is an encrypted
  /// envelope (see [EncryptedBackupCodec]) — plain-JSON backups need none.
  /// Peeks at a backup file's envelope, without validating or decrypting it,
  /// just enough for the UI to decide whether to prompt for a password.
  static bool looksLikeEncryptedBackup(String text) {
    try {
      return EncryptedBackupCodec.isEncryptedEnvelope(jsonDecode(text));
    } on FormatException {
      return false;
    }
  }

  /// Returns how many notebooks the file contained.
  Future<int> restore(String text, {String? password}) async {
    if (utf8.encode(text).length > maxBackupBytes) {
      throw const FormatException('النسخة أكبر من الحجم المدعوم');
    }
    final decoded = jsonDecode(text);
    if (EncryptedBackupCodec.isEncryptedEnvelope(decoded)) {
      if (password == null || password.isEmpty) {
        throw StateError('هذه نسخة محمية بكلمة مرور — أدخلها للاستعادة.');
      }
      text = await EncryptedBackupCodec.decrypt(
        decoded as Map<String, dynamic>,
        password,
      );
    }
    final docs = decodeBackupBundle(text);
    final db = await database;
    return db.transaction((txn) async {
      String? firstId;
      for (final doc in docs) {
        final id = await _restoreOne(txn, doc);
        firstId ??= id;
      }
      await txn.insert('settings', {
        'id': 1,
        'active_id': firstId,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      return docs.length;
    });
  }

  /// Restores one notebook inside [txn] and returns the id it is kept under.
  Future<String> _restoreOne(Transaction txn, JsonMap doc) async {
    final existing = await txn.query(
      'notebooks',
      where: 'id = ?',
      whereArgs: [doc['id']],
    );
    if (existing.isNotEmpty) {
      final stored =
          jsonDecode(existing.first['document'] as String) as JsonMap;
      if (stored['transfer_state'] != 'local' ||
          doc['transfer_state'] != 'local') {
        if (transferFingerprint(stored) != transferFingerprint(doc)) {
          throw StateError(
            'توجد نسخة مرتبطة بالحساب لهذا الدفتر ببيانات مختلفة. لم تُستبدل أي بيانات.',
          );
        }
        // Keep the original notebook identity and the furthest durable
        // transfer progress. Cloning a reserved notebook creates a new
        // import key and could duplicate its financial history.
        return stored['id'] as String;
      }
      if (transferFingerprint(stored) == transferFingerprint(doc)) {
        // Already on this device with the same content: restoring the same
        // backup twice must not create copies.
        return stored['id'] as String;
      }
      // A repeat import must find the same historical snapshot even after
      // the original notebook has changed. Never overwrite a revised copy.
      final sourceId = doc['id'] as String;
      final snapshotId = _uuid.v5(sourceId, transferFingerprint(doc));
      doc['id'] = snapshotId;
      final name = doc['name'].toString();
      doc['name'] =
          '${name.length > 108 ? name.substring(0, 108) : name} • مستعاد';
      final previous = await txn.query(
        'notebooks',
        columns: ['document'],
        where: 'id = ?',
        whereArgs: [snapshotId],
        limit: 1,
      );
      if (previous.isNotEmpty) {
        final copy =
            jsonDecode(previous.single['document'] as String) as JsonMap;
        if (transferFingerprint(copy) != transferFingerprint(doc)) {
          throw StateError(
            'سبق استعادة هذه النسخة وتعديلها. احتُفظ بتعديلاتك ولم يُستبدل أي دفتر.',
          );
        }
        return snapshotId;
      }
    }
    await txn.insert('notebooks', {
      'id': doc['id'],
      'document': jsonEncode(doc),
    });
    return doc['id'] as String;
  }

  /// Every notebook in a backup file: a full-device bundle, or a single
  /// notebook from an older backup. Each one is verified before any is used.
  static List<JsonMap> decodeBackupBundle(String text) {
    if (utf8.encode(text).length > maxBackupBytes) {
      throw const FormatException('النسخة أكبر من الحجم المدعوم');
    }
    final envelope = jsonDecode(text);
    if (envelope is Map && envelope['format'] == bundleFormat) {
      final notebooks = envelope['notebooks'];
      if (envelope['version'] != 1 || notebooks is! List || notebooks.isEmpty) {
        throw const FormatException('صيغة النسخة غير مدعومة');
      }
      final docs = <JsonMap>[];
      final ids = <Object?>{};
      for (final item in notebooks) {
        if (item is! Map || item['payload'] is! String) {
          throw const FormatException('النسخة غير صالحة');
        }
        final payload = item['payload'] as String;
        if (sha256.convert(utf8.encode(payload)).toString() != item['sha256']) {
          throw const FormatException('النسخة تالفة أو تغير محتواها');
        }
        final doc = jsonDecode(payload);
        if (doc is! JsonMap) throw const FormatException('النسخة غير صالحة');
        validate(doc);
        if (!ids.add(doc['id'])) {
          throw const FormatException('النسخة تحتوي دفترًا مكررًا');
        }
        docs.add(doc);
      }
      return docs;
    }
    return [decodeBackup(text)];
  }

  static JsonMap decodeBackup(String text) {
    if (utf8.encode(text).length > maxBackupBytes) {
      throw const FormatException('النسخة أكبر من الحجم المدعوم');
    }
    final envelope = jsonDecode(text);
    if (envelope is! Map ||
        envelope['format'] != 'muthbat-notebook' ||
        envelope['version'] != 1 ||
        envelope['payload'] is! String) {
      throw const FormatException('صيغة النسخة غير مدعومة');
    }
    final payload = envelope['payload'] as String;
    if (sha256.convert(utf8.encode(payload)).toString() != envelope['sha256']) {
      throw const FormatException('النسخة تالفة أو تغير محتواها');
    }
    final doc = jsonDecode(payload);
    if (doc is! JsonMap) throw const FormatException('النسخة غير صالحة');
    validate(doc);
    return doc;
  }

  static const labels = {
    'debt': 'دين',
    'payment': 'دفعة',
    'discount': 'خصم',
    'reversal': 'عكس',
  };
  static String? descriptionError(String value) {
    if (value.trim().isEmpty) return 'أدخل وصف العملية قبل الحفظ';
    if (value.trim().length < 2 || value.trim().length > 500) {
      return 'وصف العملية من حرفين إلى 500 حرف';
    }
    return null;
  }

  /// The currencies a notebook may record, in display order.
  static const supportedCurrencies = ['YER', 'SAR', 'USD'];

  /// The currency of [entry]; entries without one use the notebook's.
  static String entryCurrency(JsonMap doc, Map entry) =>
      entry['currency'] as String? ?? doc['currency'] as String;

  /// The currencies used by [doc], the notebook's own first.
  static List<String> currenciesIn(JsonMap doc) {
    final used = {
      doc['currency'] as String,
      for (final e in doc['entries'] as List) entryCurrency(doc, e),
    };
    return [
      doc['currency'] as String,
      ...supportedCurrencies.where(
        (c) => c != doc['currency'] && used.contains(c),
      ),
    ];
  }

  /// Whether any entry is in a currency other than the notebook's.
  static bool isMultiCurrency(JsonMap doc) => (doc['entries'] as List).any(
    (e) => entryCurrency(doc, e) != doc['currency'],
  );

  /// Totals per category and type for one currency (the notebook's by
  /// default); amounts in different currencies are never added together.
  static Map<String, Map<String, int>> categoryTotals(
    JsonMap doc, {
    String? currency,
  }) {
    final code = currency ?? doc['currency'] as String;
    final entries = (doc['entries'] as List)
        .where((e) => entryCurrency(doc, e) == code)
        .toList();
    final reversed = entries
        .where((e) => e['reverses'] != null)
        .map((e) => e['reverses'])
        .toSet();
    final totals = <String, Map<String, int>>{};
    for (final e in entries) {
      if (e['type'] == 'reversal' || reversed.contains(e['id'])) continue;
      final bucket = totals.putIfAbsent(
        e['category'] ?? 'غير مصنف',
        () => {'debt': 0, 'payment': 0, 'discount': 0},
      );
      bucket[e['type']] = bucket[e['type']]! + (e['minor'] as int);
    }
    return totals;
  }

  static String normalizeName(String value) =>
      value.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
  static String localDate(String value) =>
      DateTime.parse(value).toLocal().toIso8601String().substring(0, 10);
  static List<dynamic> chronological(List entries) {
    final indexed = entries.asMap().entries.toList();
    indexed.sort((a, b) {
      final order = DateTime.parse(
        a.value['occurred_at'],
      ).compareTo(DateTime.parse(b.value['occurred_at']));
      return order == 0 ? a.key.compareTo(b.key) : order;
    });
    return indexed.map((e) => e.value).toList();
  }

  static String normalizeDigits(String text) {
    for (var i = 0; i < 10; i++) {
      text = text
          .replaceAll('٠١٢٣٤٥٦٧٨٩'[i], '$i')
          .replaceAll('۰۱۲۳۴۵۶۷۸۹'[i], '$i');
    }
    return text.replaceAll('٫', '.').replaceAll('٬', '');
  }

  /// A customer's balance in one currency (the notebook's by default).
  static int balance(JsonMap doc, String customerId, {String? currency}) {
    final code = currency ?? doc['currency'] as String;
    return (doc['entries'] as List)
        .where(
          (e) =>
              e['customer_id'] == customerId && entryCurrency(doc, e) == code,
        )
        .fold<int>(
          0,
          (sum, e) =>
              sum +
              (e['direction'] == 'debit'
                  ? e['minor'] as int
                  : -(e['minor'] as int)),
        );
  }

  /// A customer's non-zero balances, one per currency, in display order.
  static Map<String, int> balances(JsonMap doc, String customerId) => {
    for (final code in currenciesIn(doc))
      if (balance(doc, customerId, currency: code) != 0)
        code: balance(doc, customerId, currency: code),
  };

  static JsonMap transferSummary(JsonMap doc) {
    final customers = doc['customers'] as List;
    final entries = doc['entries'] as List;
    final balances = <String, int>{};
    for (final customer in customers) {
      balances[customer['id'] as String] = balance(doc, customer['id']);
    }
    return {
      'customer_count': customers.length,
      'entry_count': entries.length,
      'category_count': entries.where((e) => e['category'] != null).length,
      'currency': doc['currency'],
      'balance_minor': balances.values.fold<int>(0, (a, b) => a + b),
      'positive_balance_count': balances.values.where((v) => v > 0).length,
      'advance_balance_count': balances.values.where((v) => v < 0).length,
    };
  }

  static String money(int minor) =>
      Money.fromMinorUnits(minor).toCompactString();

  /// An amount for display, with the currency's symbol: "1,500 ر.ي".
  static String display(int minor, String currency) =>
      formatMoneyAmount(Money.fromMinorUnits(minor).toDouble(), currency);

  // Historical entries retain their original ten-thousandths in backups and imports.
  static int legacyPrecisionCount(JsonMap doc) => (doc['entries'] as List)
      .where(
        (e) => !Money.fromMinorUnits(e['minor'] as int).fitsScale(
          CurrencyCatalog.forCode(entryCurrency(doc, e)).decimalScale,
        ),
      )
      .length;

  static void validate(JsonMap doc) {
    final uuid = RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
    );
    bool id(dynamic value) => value is String && uuid.hasMatch(value);
    bool name(dynamic value, int max) =>
        value is String && value.trim().length >= 2 && value.length <= max;
    bool date(dynamic value) =>
        value is String && DateTime.tryParse(value) != null;
    if (!{1, 2}.contains(doc['version']) ||
        !id(doc['id']) ||
        !name(doc['name'], 120) ||
        !{'YER', 'SAR', 'USD'}.contains(doc['currency']) ||
        !date(doc['created_at']) ||
        doc['customers'] is! List ||
        doc['entries'] is! List ||
        !{
          'local',
          'transferring',
          'complete',
        }.contains(doc['transfer_state'])) {
      throw const FormatException('بيانات الدفتر غير صالحة');
    }
    final checkpoint = doc['transfer_checkpoint'];
    if (checkpoint != null &&
        !{
          'not_started',
          'reserved',
          'backup_created',
          'uploaded',
          'verified',
          'complete',
        }.contains(checkpoint)) {
      throw const FormatException('نقطة استئناف النقل غير صالحة');
    }
    if ((doc['owner_id'] != null && !id(doc['owner_id'])) ||
        (doc['transfer_state'] != 'local' && !id(doc['owner_id'])) ||
        (doc['transfer_state'] == 'complete' &&
            !id(doc['server_business_id']))) {
      throw const FormatException('بيانات ربط الدفتر غير صالحة');
    }
    final customers = <String>{};
    for (final c in doc['customers']) {
      if (c is! Map ||
          !id(c['id']) ||
          !name(c['name'], 120) ||
          !customers.add(c['id'])) {
        throw const FormatException('بيانات العملاء غير صالحة');
      }
    }
    final entries = <String, Map>{};
    final reversed = <String>{};
    final balances = <String, int>{};
    for (final e in doc['entries']) {
      if (e is! Map ||
          !id(e['id']) ||
          entries.containsKey(e['id']) ||
          !customers.contains(e['customer_id']) ||
          !labels.containsKey(e['type']) ||
          e['minor'] is! int ||
          e['minor'] <= 0 ||
          e['minor'] > maxMinor ||
          !name(e['description'], 500) ||
          !date(e['occurred_at']) ||
          (e['currency'] != null &&
              !supportedCurrencies.contains(e['currency'])) ||
          (e['category'] != null && !name(e['category'], 80))) {
        throw const FormatException('بيانات القيود غير صالحة');
      }
      if (e['currency'] != null && doc['version'] != 2) {
        throw const FormatException('بيانات القيود غير صالحة');
      }
      final code = e['currency'] ?? doc['currency'];
      final key = '${e['customer_id']}|$code';
      final type = e['type'];
      if (type == 'reversal') {
        final original = entries[e['reverses']];
        if (original == null ||
            original['type'] == 'reversal' ||
            !reversed.add(e['reverses']) ||
            original['customer_id'] != e['customer_id'] ||
            original['minor'] != e['minor'] ||
            original['currency'] != e['currency'] ||
            e['direction'] !=
                (original['direction'] == 'debit' ? 'credit' : 'debit')) {
          throw const FormatException('مرجع العكس غير صالح');
        }
      } else if (e['reverses'] != null ||
          e['direction'] != (type == 'debt' ? 'debit' : 'credit')) {
        throw const FormatException('اتجاه القيد غير صالح');
      }
      final balance = balances[key] ?? 0;
      if (type == 'discount' && e['minor'] > balance) {
        throw const FormatException('الخصم يتجاوز الرصيد');
      }
      final next =
          balance +
          (e['direction'] == 'debit'
              ? e['minor'] as int
              : -(e['minor'] as int));
      if (next.abs() > maxMinor) {
        throw const FormatException('الرصيد يتجاوز الحد المدعوم');
      }
      balances[key] = next;
      entries[e['id']] = e;
    }
  }
}

/// Whether the notebooks kept only on this device are protected by a backup.
class LocalBackupStatus {
  final DateTime? lastBackupAt;
  final bool hasData;
  final bool hasUnbackedChanges;

  const LocalBackupStatus({
    required this.lastBackupAt,
    required this.hasData,
    required this.hasUnbackedChanges,
  });

  /// Unbacked work older than this deserves a prominent reminder.
  static const reminderAfter = Duration(days: 7);

  bool needsReminder(DateTime now) =>
      hasUnbackedChanges &&
      (lastBackupAt == null || now.difference(lastBackupAt!) >= reminderAfter);
}
