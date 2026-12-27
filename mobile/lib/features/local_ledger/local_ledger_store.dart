import '../../core/finance/currency_info.dart';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show Supabase;
import 'package:uuid/uuid.dart';

import '../../core/database/db_encryption.dart';
import '../../core/database/sqlcipher_migration.dart';
import '../../core/config/env.dart';
import '../../core/config/supabase_config.dart';
import '../../core/finance/money.dart';
import '../../core/security/encrypted_backup.dart';
import '../expenses/data/expense_book.dart';
import '../expenses/data/expense_table.dart';

typedef JsonMap = Map<String, dynamic>;

/// A separate, durable notebook, never consumed by the account sync queue.
/// Monetary values are integer ten-thousandths; balances are derived from
/// immutable entries, including reversals, rather than editable totals.
class LocalLedgerStore {
  LocalLedgerStore({
    DatabaseFactory? factory,
    String? databasePath,
    DbEncryptionKeyStore? keyStore,
    LocalNotebookViewer? viewer,
  }) : _viewer = viewer ?? _signedInViewer,
       _factory = factory ?? debugDatabaseFactory ?? databaseFactory,
       _path = databasePath,
       // A custom factory (explicit or via the debug hook) only ever comes
       // from tests (local_ledger_store_test / local_ledger_ui_test /
       // widget_test), which use plain sqflite_common_ffi and have no use
       // for SQLCipher passwords.
       _useEncryption = factory == null && debugDatabaseFactory == null,
       _keyStore = keyStore ?? DbEncryptionKeyStore();

  static final instance = LocalLedgerStore();

  /// Who is looking at the device notebooks: the signed-in account, null
  /// for nobody, or [unknownViewer] when the account service did not start.
  static String? _signedInViewer() {
    if (!SupabaseConfig.cloudReady) return unknownViewer;
    try {
      return Supabase.instance.client.auth.currentUser?.id;
    } catch (_) {
      return unknownViewer;
    }
  }

  static const unknownViewer = '*';

  /// A notebook started into or moved to an account belongs to that
  /// account: another person signing in on the same phone must not see it.
  /// A local notebook belongs to the device and is protected by the lock.
  static bool visibleTo(Map doc, String? viewer) {
    final owner = doc['owner_id'];
    return owner == null || viewer == unknownViewer || owner == viewer;
  }

  /// The signed-in account, or null for nobody and when it is not known.
  String? get signedInId {
    final viewer = _viewer();
    return viewer == unknownViewer ? null : viewer;
  }

  bool _visible(Map doc) => visibleTo(doc, _viewer());

  /// Test-only hook — see [AppDatabase.debugDatabaseFactory] for the same
  /// pattern and rationale. Must never be set outside tests.
  static DatabaseFactory? debugDatabaseFactory;

  final DatabaseFactory _factory;
  final LocalNotebookViewer _viewer;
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

  /// A failed open is not cached: a key store that was briefly unavailable
  /// (early after boot, mid-update) must not leave the notebook closed until
  /// the app restarts.
  Future<Database> get database =>
      _opening ??= _open().catchError((Object error, StackTrace stack) {
        _opening = null;
        return Future<Database>.error(error, stack);
      });

  Future<String> _databaseLocation() async =>
      _path ?? path.join(await _factory.getDatabasesPath(), _databaseFileName);

  static Future<bool> _isPlaintextSqlite(File file) async {
    final raf = await file.open();
    try {
      final header = await raf.read(16);
      return utf8.decode(header, allowMalformed: true) ==
          'SQLite format 3\u0000';
    } finally {
      await raf.close();
    }
  }

  /// Closes the notebook file (before it is erased from the device).
  Future<void> close() async {
    final opening = _opening;
    _opening = null;
    if (opening == null) return;
    try {
      await (await opening).close();
    } catch (_) {
      // It never opened.
    }
  }

  /// Moves an unreadable notebook file aside (it is kept, never deleted) so
  /// a fresh notebook can open and a backup can be restored into it. Only
  /// allowed while the file really cannot be opened.
  Future<String> setAsideUnreadableFile() async {
    var opens = false;
    try {
      await database;
      opens = true;
    } catch (_) {
      // Unreadable as it stands: set it aside below.
    }
    if (opens) {
      throw StateError('الدفتر يفتح بشكل سليم، لا حاجة إلى ذلك.');
    }
    final location = await _databaseLocation();
    final stamp = DateTime.now().toUtc().millisecondsSinceEpoch;
    final aside = '$location.unreadable-$stamp';
    for (final suffix in const ['', '-wal', '-shm', '-journal']) {
      final file = File('$location$suffix');
      if (await file.exists()) await file.rename('$aside$suffix');
    }
    if (_useEncryption) {
      // The set-aside file keeps whatever key it had, under its new name.
      await _keyStore.copyPassphrase(
        sourceFileName: _databaseFileName,
        targetFileName: path.basename(aside),
      );
      await _keyStore.removePassphrase(_databaseFileName);
    }
    _opening = null;
    return aside;
  }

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

    // An encrypted file whose key cannot be read must never get a new key:
    // that would make the file unreadable for good, while the key store may
    // recover on the next launch.
    final file = File(location);
    final String passphrase;
    if (await file.exists() &&
        await file.length() > 0 &&
        !await _isPlaintextSqlite(file)) {
      final existing = await _keyStore.existingPassphrase(_databaseFileName);
      if (existing == null) throw const LocalNotebookUnreadable();
      passphrase = existing;
    } else {
      passphrase = await _keyStore.passphraseFor(_databaseFileName);
    }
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
    if (!await File(previous).exists()) {
      await _adoptSameEnvironmentFile(directory, location);
      return;
    }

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

  /// The file name carries the server address. When that address changes
  /// for the same build (a custom domain, a new port), the notebook must not
  /// look empty: the most recent notebook file of this build is copied under
  /// the new name, with its key. The old file is left as it was.
  Future<void> _adoptSameEnvironmentFile(
    String directory,
    String location,
  ) async {
    final pattern = RegExp(
      '^muthbat_${RegExp.escape(EnvConfig.env.name)}_.+_local_notebooks\\.db\$',
    );
    File? newest;
    DateTime? newestAt;
    try {
      await for (final entity in Directory(directory).list()) {
        if (entity is! File) continue;
        final name = path.basename(entity.path);
        if (name == _databaseFileName || !pattern.hasMatch(name)) continue;
        final at = await entity.lastModified();
        if (newestAt == null || at.isAfter(newestAt)) {
          newest = entity;
          newestAt = at;
        }
      }
    } catch (_) {
      return;
    }
    if (newest == null) return;
    final source = path.basename(newest.path);
    if (_useEncryption &&
        !await _isPlaintextSqlite(newest) &&
        !await _keyStore.copyPassphrase(
          sourceFileName: source,
          targetFileName: _databaseFileName,
        )) {
      return; // Without its key the copy could not be read: start fresh.
    }
    await newest.copy(location);
    final wal = File('${newest.path}-wal');
    if (await wal.exists()) await wal.copy('$location-wal');
  }

  Future<JsonMap?> current() async {
    final db = await database;
    final rows = await db.rawQuery(
      'SELECT n.document FROM notebooks n JOIN settings s ON s.active_id=n.id WHERE s.id=1',
    );
    if (rows.isEmpty) return null;
    final doc = jsonDecode(rows.first['document'] as String) as JsonMap;
    if (_visible(doc)) return doc;
    // The open notebook belongs to another account: open one this person
    // may see instead, never the other one.
    final visible = await notebooks();
    if (visible.isEmpty) return null;
    visible.sort((a, b) {
      final local =
          (a['transfer_state'] == 'local' ? 0 : 1) -
          (b['transfer_state'] == 'local' ? 0 : 1);
      return local != 0 ? local : _lastActivity(b).compareTo(_lastActivity(a));
    });
    await db.insert('settings', {
      'id': 1,
      'active_id': visible.first['id'],
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    return visible.first;
  }

  Future<List<JsonMap>> notebooks() async => _allDocuments(await database);

  Future<void> selectNotebook(String id) async {
    final db = await database;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'notebooks',
        where: 'id = ?',
        whereArgs: [id],
      );
      if (rows.isEmpty ||
          !_visible(jsonDecode(rows.first['document'] as String) as Map)) {
        throw StateError('الدفتر غير موجود');
      }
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
      final active = await txn.rawQuery(
        'SELECT n.document FROM notebooks n JOIN settings s ON s.active_id=n.id WHERE s.id=1',
      );
      if (active.isNotEmpty &&
          _visible(jsonDecode(active.first['document'] as String) as Map)) {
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

  Future<T> _edit<T>(
    T Function(JsonMap) action, {
    String? notebookId,
    Future<void> Function(Transaction txn, JsonMap doc)? after,
  }) async {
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
      await after?.call(txn, doc);
      return result;
    });
  }

  /// The open notebook if this person may see it, inside [db].
  Future<JsonMap?> openNotebook(DatabaseExecutor db) async {
    final rows = await db.rawQuery(
      'SELECT n.document FROM notebooks n JOIN settings s ON s.active_id=n.id WHERE s.id=1',
    );
    if (rows.isEmpty) return null;
    final doc = jsonDecode(rows.first['document'] as String) as JsonMap;
    return _visible(doc) ? doc : null;
  }

  /// The personal expense books this person may see: their account's own
  /// first, then the latest changed. The same rule as the notebooks.
  Future<({List<BookMap> books, bool damaged})> readableExpenseBooks(
    DatabaseExecutor db,
  ) async {
    final all = await readExpenseBooks(db);
    final books = all.books.where(_visible).toList()
      ..sort((a, b) {
        final own =
            (a['owner_id'] == null ? 1 : 0) - (b['owner_id'] == null ? 1 : 0);
        return own != 0
            ? own
            : (b['updated_at'] as String).compareTo(a['updated_at'] as String);
      });
    return (books: books, damaged: all.damaged);
  }

  /// Moving the open notebook to [userId] makes the device's expense book
  /// theirs too, so nobody else signing in on this phone sees it. An
  /// account that already has a book keeps it as it is.
  Future<void> _giveExpensesTo(
    Transaction txn,
    String userId,
    JsonMap moved,
  ) async {
    final settings = await txn.query('settings', limit: 1);
    if (settings.isEmpty || settings.single['active_id'] != moved['id']) {
      return;
    }
    final books = (await readExpenseBooks(txn)).books;
    if (books.any((book) => book['owner_id'] == userId)) return;
    for (final book in books.where((book) => book['owner_id'] == null)) {
      await writeExpenseBook(txn, book..['owner_id'] = userId);
    }
  }

  /// Renames a notebook this person may see. A notebook being moved to an
  /// account keeps its name: the server already has it.
  Future<void> rename(String notebookId, String name) async {
    final value = name.trim();
    if (value.length < 2 || value.length > 120) {
      throw const FormatException('اسم الدفتر من حرفين إلى 120 حرفًا');
    }
    await _edit((doc) {
      if (!_visible(doc)) throw StateError('الدفتر غير موجود');
      if (doc['transfer_state'] != 'local') {
        throw StateError('لا يمكن تعديل دفتر نُقل أو بدأ نقله.');
      }
      doc['name'] = value;
    }, notebookId: notebookId);
  }

  /// Changes the notebook's currency. Only before the first entry: older
  /// entries carry no currency of their own and would silently change meaning.
  Future<void> changeCurrency(String notebookId, String currency) => _edit((
    doc,
  ) {
    if (!_visible(doc)) throw StateError('الدفتر غير موجود');
    if (doc['transfer_state'] != 'local') {
      throw StateError('لا يمكن تعديل دفتر نُقل أو بدأ نقله.');
    }
    if (!supportedCurrencies.contains(currency)) {
      throw const FormatException('العملة غير مدعومة');
    }
    if ((doc['entries'] as List).isNotEmpty) {
      throw StateError(
        'لا تتغير عملة الدفتر بعد تسجيل أول حركة. القيود الجديدة تختار عملتها عند التسجيل.',
      );
    }
    doc['currency'] = currency;
  }, notebookId: notebookId);

  /// Deletes a notebook from this device for good. A notebook in the middle
  /// of a transfer is refused: cancel or finish the transfer first. When the
  /// open notebook is deleted another one this person may see is opened.
  Future<void> deleteNotebook(String notebookId) async {
    final db = await database;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'notebooks',
        columns: ['document'],
        where: 'id=?',
        whereArgs: [notebookId],
      );
      if (rows.isEmpty) throw StateError('الدفتر غير موجود');
      final doc = jsonDecode(rows.single['document'] as String) as JsonMap;
      if (!_visible(doc)) throw StateError('الدفتر غير موجود');
      if (doc['transfer_state'] == 'transferring') {
        throw StateError(
          'نقل هذا الدفتر لم يكتمل. استكمل النقل أو ألغِه قبل حذفه.',
        );
      }
      await txn.delete('notebooks', where: 'id=?', whereArgs: [notebookId]);
      await _openAnotherIfActive(txn, notebookId);
    });
  }

  /// After the account [userId] was deleted on the server: its moved
  /// notebooks went with it, so their read-only copies leave the device; a
  /// notebook whose transfer had not finished returns to the device, since
  /// the account it was going to no longer exists.
  Future<void> releaseDeletedAccount(String userId) async {
    final db = await database;
    await db.transaction((txn) async {
      final rows = await txn.query('notebooks');
      for (final row in rows) {
        final doc = jsonDecode(row['document'] as String) as JsonMap;
        if (doc['owner_id'] != userId) continue;
        if (doc['transfer_state'] == 'complete') {
          await txn.delete('notebooks', where: 'id=?', whereArgs: [doc['id']]);
          await _openAnotherIfActive(txn, doc['id'] as String);
          continue;
        }
        doc
          ..['transfer_state'] = 'local'
          ..['transfer_checkpoint'] = 'not_started'
          ..['owner_id'] = null
          ..['server_business_id'] = null;
        validate(doc);
        await txn.update(
          'notebooks',
          {'document': jsonEncode(doc)},
          where: 'id=?',
          whereArgs: [doc['id']],
        );
      }
      // Personal expenses were never on the server, so they stay.
      for (final book in (await readExpenseBooks(txn)).books) {
        if (book['owner_id'] == userId) {
          await writeExpenseBook(txn, book..['owner_id'] = null);
        }
      }
    });
    expenseBooksChanged.value++;
  }

  Future<void> _openAnotherIfActive(Transaction txn, String removedId) async {
    final settings = await txn.query('settings', limit: 1);
    if (settings.isEmpty || settings.single['active_id'] != removedId) return;
    final rest = (await txn.query('notebooks'))
        .map((row) => jsonDecode(row['document'] as String) as JsonMap)
        .where(_visible)
        .toList();
    rest.sort((a, b) {
      final local =
          (a['transfer_state'] == 'local' ? 0 : 1) -
          (b['transfer_state'] == 'local' ? 0 : 1);
      return local != 0 ? local : _lastActivity(b).compareTo(_lastActivity(a));
    });
    await txn.insert('settings', {
      'id': 1,
      'active_id': rest.isEmpty ? null : rest.first['id'],
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// Entries that still count: neither reversed nor a reversal.
  static int activeEntryCount(JsonMap doc) {
    final entries = doc['entries'] as List;
    final reversed = {
      for (final e in entries)
        if (e['reverses'] != null) e['reverses'],
    };
    return entries
        .where((e) => e['reverses'] == null && !reversed.contains(e['id']))
        .length;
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
  }) async {
    var finishedNow = false;
    await _edit(
      (doc) {
        if (doc['owner_id'] != userId) {
          throw StateError('تغيّر الحساب أثناء النقل');
        }
        if (doc['transfer_checkpoint'] != 'verified' &&
            doc['transfer_checkpoint'] != 'complete') {
          throw StateError('يجب التحقق من بيانات الخادم قبل إكمال النقل.');
        }
        if (doc['server_business_id'] != null &&
            doc['server_business_id'] != businessId) {
          throw StateError('هذا الدفتر مرتبط بنشاط آخر.');
        }
        finishedNow = doc['transfer_state'] != 'complete';
        doc['transfer_state'] = 'complete';
        doc['transfer_checkpoint'] = 'complete';
        doc['server_business_id'] = businessId;
      },
      notebookId: notebookId,
      after: (txn, doc) async {
        if (finishedNow) await _giveExpensesTo(txn, userId, doc);
      },
    );
    expenseBooksChanged.value++;
  }

  /// Returns a reserved notebook to local use, keeping its identity. Only
  /// for an import the server confirmed it never received (the caller checks
  /// that first); otherwise a later transfer could duplicate its history.
  Future<void> cancelTransfer(String userId, {required String notebookId}) =>
      _edit((doc) {
        if (doc['transfer_state'] != 'transferring') {
          throw StateError('لا يوجد نقل قيد التنفيذ لهذا الدفتر.');
        }
        if (doc['owner_id'] != userId) {
          throw StateError(
            'سجّل الدخول بالحساب المرتبط بهذا الدفتر لإلغاء النقل.',
          );
        }
        doc['transfer_state'] = 'local';
        doc['transfer_checkpoint'] = 'not_started';
        doc['owner_id'] = null;
        doc['server_business_id'] = null;
      }, notebookId: notebookId);

  /// Copies a notebook whose transfer cannot be finished or cancelled (for
  /// example its account was deleted) into a new local notebook and opens
  /// it. Every id is new, so moving the copy later never collides with what
  /// the original may have sent. Repeating it returns the same copy.
  Future<String> continueInCopy(String notebookId) async {
    final db = await database;
    return db.transaction((txn) async {
      final rows = await txn.query(
        'notebooks',
        columns: ['document'],
        where: 'id=?',
        whereArgs: [notebookId],
        limit: 1,
      );
      if (rows.isEmpty) throw StateError('لا يوجد دفتر محلي');
      final source = jsonDecode(rows.single['document'] as String) as JsonMap;
      if (source['transfer_state'] != 'transferring') {
        throw StateError('هذا الدفتر ليس قيد النقل.');
      }
      String fresh(String old) => _uuid.v5(notebookId, 'local-copy:$old');
      final copyId = fresh(notebookId);
      final existing = await txn.query(
        'notebooks',
        columns: ['id'],
        where: 'id=?',
        whereArgs: [copyId],
        limit: 1,
      );
      if (existing.isEmpty) {
        final name = source['name'].toString();
        final copy = <String, dynamic>{
          ...source,
          'id': copyId,
          'name': '${name.length > 104 ? name.substring(0, 104) : name} • نسخة',
          'owner_id': null,
          'transfer_state': 'local',
          'transfer_checkpoint': 'not_started',
          'transfer_backup_path': null,
          'server_business_id': null,
          'customers': [
            for (final c in source['customers'] as List)
              {...(c as Map), 'id': fresh(c['id'] as String)},
          ],
          'entries': [
            for (final e in source['entries'] as List)
              {
                ...(e as Map),
                'id': fresh(e['id'] as String),
                'customer_id': fresh(e['customer_id'] as String),
                if (e['reverses'] != null)
                  'reverses': fresh(e['reverses'] as String),
              },
          ],
        };
        validate(copy);
        await txn.insert('notebooks', {
          'id': copyId,
          'document': jsonEncode(copy),
        });
      }
      await txn.insert('settings', {
        'id': 1,
        'active_id': copyId,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      return copyId;
    });
  }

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
    bool includeExpenses = true,
  }) async {
    final db = await database;
    final docs = await _allDocuments(db);
    final books = includeExpenses
        ? (await readableExpenseBooks(db)).books
        : <BookMap>[];
    if (docs.isEmpty && books.isEmpty) throw StateError('لا يوجد دفتر');
    docs.forEach(validate);
    JsonMap sealed(JsonMap content) {
      final payload = jsonEncode(content);
      return {
        'payload': payload,
        'sha256': sha256.convert(utf8.encode(payload)).toString(),
      };
    }

    final envelope = jsonEncode({
      'format': bundleFormat,
      'version': 1,
      'created_at': DateTime.now().toUtc().toIso8601String(),
      'notebooks': [for (final doc in docs) sealed(doc)],
      // Older versions of the app restore the notebooks and pass this by.
      if (books.isNotEmpty)
        'expenses': [for (final book in books) sealed(book)],
    });
    final text = password == null || password.isEmpty
        ? envelope
        : await EncryptedBackupCodec.encrypt(
            envelope,
            passwordDigits(password),
          );
    // A backup the app could not read back is worse than none: refuse to
    // hand it out, so it is never recorded as protecting the data.
    try {
      decodeBackupBundle(envelope);
      decodeBackupExpenses(envelope);
      if (utf8.encode(text).length > maxBackupBytes) {
        throw const FormatException('too large');
      }
    } on FormatException {
      throw StateError(
        'حجم الدفاتر أكبر من أن يُحفظ في نسخة واحدة. انسخ كل دفتر على حدة.',
      );
    }
    return (text: text, fingerprint: _contentFingerprint(docs, books));
  }

  static const bundleFormat = 'muthbat-notebooks';
  static const maxBackupBytes = 20 * 1024 * 1024;

  /// Unbacked local work exists once a notebook still kept on this device
  /// differs from what the last confirmed backup contained.
  Future<LocalBackupStatus> backupStatus() async {
    final db = await database;
    await _ensureBackupState(db);
    final docs = await _allDocuments(db);
    final books = (await readableExpenseBooks(db)).books;
    final rows = await db.query('backup_state', where: 'id = 1');
    final row = rows.isEmpty ? null : rows.single;
    final last = row == null
        ? null
        : DateTime.tryParse(row['last_backup_at'] as String? ?? '');
    final hasData =
        books.isNotEmpty ||
        docs.any(
          (doc) =>
              doc['transfer_state'] != 'complete' &&
              ((doc['entries'] as List).isNotEmpty ||
                  (doc['customers'] as List).isNotEmpty),
        );
    return LocalBackupStatus(
      lastBackupAt: last,
      hasData: hasData,
      hasUnbackedChanges:
          hasData && row?['fingerprint'] != _contentFingerprint(docs, books),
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

  /// The notebooks the current viewer may see, in a stable order. Backups
  /// and the backup reminder cover only these, so another account's
  /// notebook never leaves the device in this person's backup file.
  Future<List<JsonMap>> _allDocuments(DatabaseExecutor db) async {
    final rows = await db.query('notebooks', orderBy: 'id');
    return rows
        .map((row) => jsonDecode(row['document'] as String) as JsonMap)
        .where(_visible)
        .toList();
  }

  /// Financial content of the notebooks still kept only on this device.
  /// Transferred notebooks live on the server and do not need a backup.
  /// Expense books are only ever here. Without one the value stays what it
  /// always was, so an update alone never asks anybody for a new backup.
  static String _contentFingerprint(List<JsonMap> docs, List<BookMap> books) {
    String hash(String text) => sha256.convert(utf8.encode(text)).toString();
    final notebooks = hash(
      docs
          .where((doc) => doc['transfer_state'] != 'complete')
          .map(transferFingerprint)
          .join(','),
    );
    if (books.isEmpty) return notebooks;
    final expenses = books.map(ExpenseBook.fingerprint).toList()..sort();
    return hash('$notebooks|${expenses.join(',')}');
  }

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
    return EncryptedBackupCodec.encrypt(envelope, passwordDigits(password));
  }

  /// A backup password is kept with Western digits, so the same password
  /// typed on an Arabic keyboard (١٢٣) or a Latin one (123) opens the file.
  static String passwordDigits(String password) {
    var text = password;
    for (var i = 0; i < 10; i++) {
      text = text
          .replaceAll('٠١٢٣٤٥٦٧٨٩'[i], '$i')
          .replaceAll('۰۱۲۳۴۵۶۷۸۹'[i], '$i');
    }
    return text;
  }

  /// The password as typed first (files made before digits were unified),
  /// then with Western digits, then with Arabic ones.
  static List<String> _passwordCandidates(String password) {
    final western = passwordDigits(password);
    var arabic = western;
    for (var i = 0; i < 10; i++) {
      arabic = arabic.replaceAll('$i', '٠١٢٣٤٥٦٧٨٩'[i]);
    }
    return {password, western, arabic}.toList();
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
  Future<int> restore(String text, {String? password}) async =>
      (await restoreDetailed(text, password: password)).restored;

  /// Restores every notebook in [text] that can be restored. One that
  /// conflicts with this device (a changed copy, a different transfer) is
  /// skipped and reported instead of cancelling the others.
  Future<LocalRestoreResult> restoreDetailed(
    String text, {
    String? password,
  }) async {
    if (utf8.encode(text).length > maxBackupBytes) {
      throw const FormatException('النسخة أكبر من الحجم المدعوم');
    }
    final decoded = jsonDecode(text);
    if (EncryptedBackupCodec.isEncryptedEnvelope(decoded)) {
      if (password == null || password.isEmpty) {
        throw StateError('هذه نسخة محمية بكلمة مرور — أدخلها للاستعادة.');
      }
      final candidates = _passwordCandidates(password);
      for (var i = 0; ; i++) {
        try {
          text = await EncryptedBackupCodec.decrypt(
            decoded as Map<String, dynamic>,
            candidates[i],
          );
          break;
        } on StateError {
          if (i == candidates.length - 1) rethrow;
        }
      }
    }
    final docs = decodeBackupBundle(text);
    var expenses = <BookMap>[];
    var expensesDamaged = false;
    try {
      expenses = decodeBackupExpenses(text);
    } on FormatException {
      // The debts come back even when the expenses beside them cannot.
      if (docs.isEmpty) rethrow;
      expensesDamaged = true;
    }
    final db = await database;
    final result = await db.transaction((txn) async {
      final kept = <JsonMap>[];
      var added = 0;
      final skipped = <String>[];
      for (final doc in docs) {
        try {
          final before = {
            for (final row in await txn.query('notebooks', columns: ['id']))
              row['id'],
          };
          final id = await _restoreOne(txn, doc);
          final row = await txn.query(
            'notebooks',
            columns: ['document'],
            where: 'id=?',
            whereArgs: [id],
            limit: 1,
          );
          kept.add(jsonDecode(row.single['document'] as String) as JsonMap);
          if (!before.contains(id)) added++;
        } on StateError catch (e) {
          skipped.add(e.message.toString());
        }
      }
      final notebooksLeftOut = skipped.length;
      final books = await _restoreExpenses(txn, expenses);
      skipped.addAll(books.skipped);
      if (expensesDamaged) skipped.add('تعذرت قراءة المصروفات فيها.');
      LocalRestoreResult outcome() => LocalRestoreResult(
        restored: kept.length,
        added: added,
        skippedReasons: skipped,
        expensesAdded: books.added,
        expenseConflicts: books.conflicts,
      );
      if (kept.isEmpty) {
        if (books.added == 0 &&
            books.conflicts.isEmpty &&
            notebooksLeftOut > 0) {
          throw StateError(skipped.first);
        }
        return outcome();
      }
      final settings = await txn.query('settings', limit: 1);
      final current = settings.isEmpty
          ? null
          : settings.single['active_id'] as String?;
      final currentExists =
          current != null &&
          (await txn.query(
            'notebooks',
            columns: ['id'],
            where: 'id=?',
            whereArgs: [current],
          )).isNotEmpty;
      // One notebook: open what was restored. A whole-device file: keep the
      // notebook the person is working in, or open the most recently used
      // restored one, a writable notebook before a read-only copy.
      String active;
      if (docs.length == 1 || !currentExists) {
        kept.sort((a, b) {
          final local =
              (a['transfer_state'] == 'local' ? 0 : 1) -
              (b['transfer_state'] == 'local' ? 0 : 1);
          if (local != 0) return local;
          return _lastActivity(b).compareTo(_lastActivity(a));
        });
        active = kept.first['id'] as String;
      } else {
        active = current;
      }
      await txn.insert('settings', {
        'id': 1,
        'active_id': active,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      return outcome();
    });
    if (result.expensesAdded > 0) expenseBooksChanged.value++;
    return result;
  }

  /// Adds the books this device does not have. A different book of the same
  /// person is left for them to choose, and one that belongs to another
  /// account is not touched or shown.
  Future<({int added, List<ExpenseConflict> conflicts, List<String> skipped})>
  _restoreExpenses(Transaction txn, List<BookMap> restored) async {
    var added = 0;
    final conflicts = <ExpenseConflict>[];
    final skipped = <String>[];
    if (restored.isEmpty) {
      return (added: added, conflicts: conflicts, skipped: skipped);
    }
    final here = (await readExpenseBooks(txn)).books;
    final fileIds = {for (final book in restored) book['id']};
    for (final book in restored) {
      final same = here.where((b) => b['id'] == book['id']).firstOrNull;
      final kept =
          same ??
          here
              .where(
                (b) =>
                    b['owner_id'] == book['owner_id'] &&
                    !fileIds.contains(b['id']),
              )
              .firstOrNull;
      if (kept != null && !(_visible(kept) && _visible(book))) {
        skipped.add(
          'في النسخة مصروفات شخصية تخص حسابًا آخر على هذا الهاتف، ولم تتغير.',
        );
      } else if (kept == null) {
        await writeExpenseBook(txn, book);
        if (_visible(book)) {
          added++;
        } else {
          skipped.add(
            'في النسخة مصروفات شخصية تخص حسابًا آخر. تظهر عند الدخول به.',
          );
        }
      } else if (ExpenseBook.fingerprint(kept) !=
          ExpenseBook.fingerprint(book)) {
        conflicts.add((kept: kept, backup: book));
      }
    }
    return (added: added, conflicts: conflicts, skipped: skipped);
  }

  /// After the person chose the backup's book over the one on the device.
  /// It keeps belonging to whoever the replaced one belonged to.
  Future<void> replaceExpenseBook(ExpenseConflict conflict) async {
    final db = await database;
    await db.transaction((txn) async {
      final kept = (await readableExpenseBooks(
        txn,
      )).books.where((book) => book['id'] == conflict.kept['id']).firstOrNull;
      if (kept == null) {
        throw StateError('تغيرت مصروفاتك على الجهاز. أعد استعادة النسخة.');
      }
      await removeExpenseBook(txn, kept['id'] as String);
      await writeExpenseBook(txn, {
        ...conflict.backup,
        'owner_id': kept['owner_id'],
      });
    });
    expenseBooksChanged.value++;
  }

  static String _lastActivity(JsonMap doc) {
    var latest = doc['created_at']?.toString() ?? '';
    for (final e in doc['entries'] as List) {
      final at = (e as Map)['occurred_at']?.toString() ?? '';
      if (at.compareTo(latest) > 0) latest = at;
    }
    return latest;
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
      if (envelope['version'] != 1 ||
          notebooks is! List ||
          // A person may keep expenses without any notebook.
          (notebooks.isEmpty && envelope['expenses'] == null)) {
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
        _requireUniqueCustomerNames(doc);
        if (!ids.add(doc['id'])) {
          throw const FormatException('النسخة تحتوي دفترًا مكررًا');
        }
        docs.add(doc);
      }
      return docs;
    }
    return [decodeBackup(text)];
  }

  /// The personal expense books in a backup file; none in an older one.
  static List<BookMap> decodeBackupExpenses(String text) {
    final envelope = jsonDecode(text);
    if (envelope is! Map ||
        envelope['format'] != bundleFormat ||
        envelope['expenses'] == null) {
      return const [];
    }
    final items = envelope['expenses'];
    if (items is! List || items.isEmpty) {
      throw const FormatException('النسخة غير صالحة');
    }
    final books = <BookMap>[];
    final ids = <Object?>{};
    for (final item in items) {
      if (item is! Map || item['payload'] is! String) {
        throw const FormatException('النسخة غير صالحة');
      }
      final payload = item['payload'] as String;
      if (sha256.convert(utf8.encode(payload)).toString() != item['sha256']) {
        throw const FormatException('النسخة تالفة أو تغير محتواها');
      }
      final book = jsonDecode(payload);
      if (book is! BookMap) throw const FormatException('النسخة غير صالحة');
      ExpenseBook.validate(book);
      if (!ids.add(book['id'])) {
        throw const FormatException('النسخة تحتوي سجلًا مكررًا');
      }
      books.add(book);
    }
    return books;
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
    _requireUniqueCustomerNames(doc);
    return doc;
  }

  /// The app never lets two customers share a name (entries are matched to
  /// customers by it), so a file that has them was not made by the app.
  static void _requireUniqueCustomerNames(JsonMap doc) {
    final names = <String>{};
    for (final customer in doc['customers'] as List) {
      if (!names.add(normalizeName(customer['name'] as String))) {
        throw FormatException(
          'النسخة فيها عميلان بالاسم نفسه «${customer['name']}» في دفتر '
          '«${doc['name']}». لم يُستعد هذا الملف.',
        );
      }
    }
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

/// The notebook file exists but its encryption key cannot be read right now.
class LocalNotebookUnreadable implements Exception {
  const LocalNotebookUnreadable();

  @override
  String toString() => 'LocalNotebookUnreadable';
}

/// What a restore did: notebooks now on the device from the file, how many
/// of them are new here, and why any were left out.
class LocalRestoreResult {
  const LocalRestoreResult({
    required this.restored,
    required this.added,
    this.skippedReasons = const [],
    this.expensesAdded = 0,
    this.expenseConflicts = const [],
  });

  final int restored;
  final int added;
  final List<String> skippedReasons;

  /// Personal expense books that came back.
  final int expensesAdded;

  /// Books that differ from the device's; nothing was replaced yet.
  final List<ExpenseConflict> expenseConflicts;
}

/// The device's own expense book and the different one in a backup.
typedef ExpenseConflict = ({BookMap kept, BookMap backup});

typedef LocalNotebookViewer = String? Function();
