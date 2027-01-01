import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:path/path.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';
import 'package:uuid/uuid.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../formatting/entry_description.dart';
import '../config/env.dart';
import '../config/supabase_config.dart';
import '../finance/currency_info.dart';
import '../finance/money.dart';
import '../sync/sync_policy.dart';
import '../../features/store_cash/data/store_cash_repository.dart';
import 'db_encryption.dart';
import 'sqlcipher_migration.dart';

dynamic replaceReconciledIdDeep(
  dynamic value,
  String localId,
  String serverId,
) {
  if (value is String) return value == localId ? serverId : value;
  if (value is Map) {
    return value.map(
      (key, child) =>
          MapEntry(key, replaceReconciledIdDeep(child, localId, serverId)),
    );
  }
  if (value is List) {
    return value
        .map((child) => replaceReconciledIdDeep(child, localId, serverId))
        .toList();
  }
  return value;
}

/// The server id a store made on this phone was given, and whose store it is.
typedef BusinessPromotion = ({String account, String localId, String serverId});

/// قاعدة البيانات المحلية السريعة (SQLite Offline Cache Engine)
///
/// الإصدار 3: دورة حياة طابور المزامنة (pending/syncing/failed/dead_letter)،
/// جدول تسوية المعرّفات local_id_map، نقاط تحقق السحب التزايدي،
/// وحارس ضد الحذف الصامت للطابور عند تسجيل الخروج.
class AppDatabase {
  Future<T> _writeTransaction<T>(
    DatabaseExecutor db,
    Future<T> Function(DatabaseExecutor) action,
  ) {
    return db is Database ? db.transaction((txn) => action(txn)) : action(db);
  }

  /// A customer added on this device gets the server's id at the first sync.
  /// A screen opened before that still holds the `cust-*` id: without this,
  /// its next entry finds no customer, so no credit limit either, and is
  /// saved under an id no customer has.
  Future<String> _currentCustomerId(DatabaseExecutor db, String id) async {
    final rows = await db.query(
      'local_id_map',
      columns: ['server_id'],
      where: "local_id = ? AND entity_type = 'business_customer'",
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? id : rows.single['server_id'] as String;
  }

  Future<void> queueCustomerProfileChange(
    String customerId,
    Map<String, dynamic> changes,
    Map<String, dynamic> payload,
  ) async {
    final db = await database;
    await db.transaction((txn) async {
      final currentId = await _currentCustomerId(txn, customerId);
      if (currentId != customerId) {
        payload = Map<String, dynamic>.from(
          replaceReconciledIdDeep(payload, customerId, currentId) as Map,
        );
        customerId = currentId;
      }
      final rows = await txn.query(
        'local_business_customers',
        where: 'id=?',
        whereArgs: [customerId],
      );
      if (rows.isEmpty) throw StateError('العميل غير موجود');
      final parents = await txn.query(
        'offline_mutations_queue',
        columns: ['client_request_id'],
        where: 'local_ref_id=?',
        whereArgs: [customerId],
        orderBy: 'id DESC',
        limit: 1,
      );
      await txn.update(
        'local_business_customers',
        {
          ...changes,
          'sync_status': 'pending_update',
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        },
        where: 'id=?',
        whereArgs: [customerId],
      );
      await txn.insert('offline_mutations_queue', {
        'client_request_id': _uuid.v4(),
        'command_type': 'mutate_customer_profile',
        'payload_json': jsonEncode(payload),
        'local_ref_id': customerId,
        'status': 'pending',
        'attempt_count': 0,
        'depends_on_client_request_id': parents.isEmpty
            ? null
            : parents.first['client_request_id'],
        'created_at': DateTime.now().toUtc().toIso8601String(),
      });
    });
  }

  Future<void> completeCustomerProfileMutation(
    String requestId,
    String customerId,
  ) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete(
        'offline_mutations_queue',
        where: 'client_request_id=?',
        whereArgs: [requestId],
      );
      final remaining = await txn.query(
        'offline_mutations_queue',
        columns: ['id'],
        where: 'local_ref_id=?',
        whereArgs: [customerId],
        limit: 1,
      );
      if (remaining.isEmpty) {
        await txn.update(
          'local_business_customers',
          {'sync_status': 'synced'},
          where: 'id=?',
          whereArgs: [customerId],
        );
      }
    });
  }

  /// Whether the newest queued command that archives or restores this customer
  /// is an 'archive' or a 'restore'; null when neither is queued.
  Future<String?> _queuedArchiveAction(
    DatabaseExecutor db,
    String customerId,
  ) async {
    final rows = await db.query(
      'offline_mutations_queue',
      columns: ['payload_json'],
      where: 'local_ref_id=? AND command_type=?',
      whereArgs: [customerId, customerProfileCommand],
      orderBy: 'id DESC',
    );
    for (final row in rows) {
      final action =
          (jsonDecode(row['payload_json'] as String) as Map)['p_action'];
      if (action == 'archive' || action == 'restore') return action as String;
    }
    return null;
  }

  /// The customer a queued command concerns, for the queue row named [queue].
  /// An amendment names the entry it replaces and a decision its dispute; both
  /// belong to that entry's customer.
  static String _commandCustomerSql(String queue) =>
      '''COALESCE(
        (SELECT business_customer_id FROM local_ledger_entries
          WHERE client_request_id=$queue.client_request_id),
        (SELECT business_customer_id FROM local_ledger_entries
          WHERE id=$queue.local_ref_id),
        (SELECT e.business_customer_id FROM local_disputes d
          JOIN local_ledger_entries e ON e.id=d.entry_id
          WHERE d.id=$queue.local_ref_id))''';

  Future<bool> hasEarlierCustomerWork(String customerId, int queueId) async {
    final db = await database;
    final rows = await db.rawQuery(
      '''SELECT q.id FROM offline_mutations_queue q
      WHERE q.id<? AND (q.local_ref_id=? OR ${_commandCustomerSql('q')}=?)
      LIMIT 1''',
      [queueId, customerId, customerId],
    );
    return rows.isNotEmpty;
  }

  /// True while an older financial command for the same customer has not
  /// reached the server yet (waiting, retrying after a failure, or in
  /// flight). One customer's entries must reach the server in the order they
  /// were recorded: otherwise a debt can be checked against the credit limit
  /// before the earlier payment that made room for it, and be rejected for
  /// good. A rejected (dead_letter) command does not hold later ones back.
  Future<bool> hasEarlierUnsentEntryForCustomer(
    String clientRequestId,
    int queueId,
  ) async {
    final db = await database;
    final commands = [...financialSyncCommands, disputeDecisionCommand];
    final placeholders = List.filled(commands.length, '?').join(',');
    final rows = await db.rawQuery(
      '''SELECT q.id FROM offline_mutations_queue q
      WHERE q.id<? AND q.status IN ('pending','failed','syncing')
        AND q.command_type IN ($placeholders)
        AND ${_commandCustomerSql('q')}=(SELECT ${_commandCustomerSql('c')}
          FROM offline_mutations_queue c WHERE c.client_request_id=?)
      LIMIT 1''',
      [queueId, ...commands, clientRequestId],
    );
    return rows.isNotEmpty;
  }

  /// Removes this device's copy of a store the account no longer belongs to
  /// (a member removed by the owner, or a closed store): its customers with
  /// their phones, entries, balances and disputes. Never a store the account
  /// owns. Queued operations stay, so the reason they fail stays visible.
  Future<void> purgeRevokedBusiness(String businessId) async {
    final db = await database;
    await db.transaction((txn) async {
      final store = await txn.query(
        'local_businesses',
        columns: ['owner_user_id'],
        where: 'id=?',
        whereArgs: [businessId],
        limit: 1,
      );
      if (store.isNotEmpty && store.first['owner_user_id'] == _accountId) {
        return;
      }
      await StoreCashRepository.createTable(txn);
      await _dropQueuedWorkOfBusiness(txn, businessId);
      await txn.rawDelete(
        'DELETE FROM local_dispute_messages WHERE dispute_id IN '
        '(SELECT id FROM local_disputes WHERE business_id=?)',
        [businessId],
      );
      await txn.rawDelete(
        'DELETE FROM local_ledger_entry_items WHERE entry_id IN '
        '(SELECT id FROM local_ledger_entries WHERE business_id=?)',
        [businessId],
      );
      for (final table in const [
        'local_disputes',
        'local_ledger_entry_amendments',
        'local_ledger_entries',
        'local_customer_currency_balances',
        'local_business_customers',
        'local_sync_checkpoints',
        StoreCashRepository.table,
      ]) {
        await txn.delete(
          table,
          where: 'business_id=?',
          whereArgs: [businessId],
        );
      }
      await txn.delete(
        'local_businesses',
        where: 'id=?',
        whereArgs: [businessId],
      );
      // Back in the store later, its entries are read from the start.
      await txn.delete(
        'local_sync_state',
        where: "key LIKE 'store_cash_cursor:%' AND key LIKE ?",
        whereArgs: ['%:$businessId'],
      );
    });
  }

  /// Removes what is still queued for a store the account no longer belongs
  /// to. The server refuses every one of these commands, and with the store's
  /// data gone from the device they could be neither corrected nor explained:
  /// they would stay in the rejected list of whatever store is opened next.
  Future<void> _dropQueuedWorkOfBusiness(
    Transaction txn,
    String businessId,
  ) async {
    final ids = <String>{businessId};
    for (final table in const [
      'local_business_customers',
      'local_ledger_entries',
      'local_disputes',
    ]) {
      final rows = await txn.query(
        table,
        columns: ['id'],
        where: 'business_id=?',
        whereArgs: [businessId],
      );
      ids.addAll(rows.map((row) => row['id'] as String));
    }
    final queue = await txn.query(
      'offline_mutations_queue',
      columns: ['client_request_id', 'local_ref_id', 'payload_json'],
    );
    final requests = <String>{};
    for (final row in queue) {
      var named = ids.contains(row['local_ref_id']);
      if (!named) {
        try {
          final payload = jsonDecode(row['payload_json'] as String);
          named =
              payload is Map &&
              payload.values.any(
                (value) => value is String && ids.contains(value),
              );
        } on FormatException {
          named = false;
        }
      }
      if (!named) continue;
      final request = row['client_request_id'] as String;
      requests
        ..add(request)
        ..addAll(await _mutationDescendants(txn, request));
    }
    for (final request in requests) {
      await txn.delete(
        'offline_mutations_queue',
        where: 'client_request_id=?',
        whereArgs: [request],
      );
    }
  }

  /// Whether a currency change recorded before queue row [queueId] has not
  /// reached the server yet. An entry in a newly enabled currency must not
  /// overtake it, or the server refuses the entry for good.
  Future<bool> hasEarlierUnsentCurrencyChange(int queueId) async {
    final db = await database;
    final rows = await db.rawQuery(
      '''SELECT id FROM offline_mutations_queue
      WHERE id<? AND command_type='update_business_currencies_idempotent'
        AND status IN ('pending','failed','syncing')
      LIMIT 1''',
      [queueId],
    );
    return rows.isNotEmpty;
  }

  AppDatabase._();
  static final AppDatabase instance = AppDatabase._();

  static const String _dbName = 'muthbat_offline_ledger.db';
  static const int _dbVersion = 16;

  static const _uuid = Uuid();
  final DbEncryptionKeyStore _keyStore = DbEncryptionKeyStore();

  /// Test-only hook to substitute the real SQLCipher factory with e.g.
  /// sqflite_common_ffi's `databaseFactoryFfi`. Production code must never
  /// set this — see account_storage_isolation_test.dart / customer_outbox_test.dart
  /// / widget_test.dart. When set, the database opens unencrypted: the tests
  /// exercise app logic, not SQLCipher itself.
  static DatabaseFactory? debugDatabaseFactory;
  DatabaseFactory get _factory => debugDatabaseFactory ?? databaseFactory;

  Database? _database;
  Future<Database>? _openingDatabase;
  String? _accountId;
  String? get accountId => _accountId;
  Future<void> _accountTransition = Future<void>.value();
  static const _rememberedOwnerKey = 'remembered_local_owner_v1';
  static const _rememberedCustomerKey = 'remembered_local_customer_v1';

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

  String _accountFileName(String userId) =>
      'muthbat_${_environmentNamespace}_account_$userId.db';

  /// Local device access only. A cached profile is never a server credential.
  Future<void> rememberCustomer() async {
    final id = _accountId;
    if (id == null || await getProfile(id) == null) return;
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString(_rememberedCustomerKey, id)) {
      throw StateError('Unable to persist local customer preference');
    }
  }

  Future<Map<String, dynamic>?> restoreRememberedCustomer() async {
    return _serializeAccountTransition(() async {
      final prefs = await SharedPreferences.getInstance();
      final id = prefs.getString(_rememberedCustomerKey);
      if (id == null) return null;
      await _bindAccount(id);
      final profile = await getProfile(id);
      if (profile == null) {
        await _lockAccount();
        return null;
      }
      return profile;
    });
  }

  /// Local access preference only: never used as a JWT or server credential.
  Future<void> rememberOwner() async {
    final id = _accountId;
    if (id == null || await getBusinessByOwnerId(id) == null) return;
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString(_rememberedOwnerKey, id)) {
      throw StateError('Unable to persist local owner preference');
    }
  }

  Future<Map<String, dynamic>?> restoreRememberedOwner() async {
    return _serializeAccountTransition(() async {
      final prefs = await SharedPreferences.getInstance();
      final id = prefs.getString(_rememberedOwnerKey);
      if (id == null) return null;
      await _bindAccount(id);
      final business = await getBusinessByOwnerId(id);
      if (business == null) {
        await _lockAccount();
        return null;
      }
      return business;
    });
  }

  Future<void> forgetRememberedOwner() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_rememberedOwnerKey);
    await prefs.remove(_rememberedCustomerKey);
  }

  /// Call only after draining SyncEngine. Legacy storage is copied (not moved)
  /// only when its single cached profile establishes the account owner.
  Future<void> bindAccount(String userId) =>
      _serializeAccountTransition(() => _bindAccount(userId));

  Future<void> _bindAccount(String userId) async {
    if (!RegExp(r'^[a-fA-F0-9-]{36}$').hasMatch(userId)) {
      throw ArgumentError('Invalid account id');
    }
    await _waitForDatabaseOpen();
    if (_accountId == userId) {
      final current = _database;
      if (current != null && current.isOpen) return;
      _database = null;
      await database;
      return;
    }
    final previousDatabase = _database;
    _accountId = null;
    _database = null;
    await previousDatabase?.close();
    final directory = await _factory.getDatabasesPath();
    final targetName = _accountFileName(userId);
    final target = join(directory, targetName);
    final previousAccountName = 'muthbat_account_$userId.db';
    final previousAccount = join(directory, previousAccountName);
    final legacy = join(directory, _dbName);
    if (!await File(target).exists()) {
      final prefs = await SharedPreferences.getInstance();
      final accountClaimKey = 'muthbat_legacy_account_claim_v1_$userId';
      final accountClaim = prefs.getString(accountClaimKey);
      if (await File(previousAccount).exists() &&
          (accountClaim == null || accountClaim == _environmentNamespace)) {
        if (!await prefs.setString(accountClaimKey, _environmentNamespace)) {
          throw StateError('Unable to reserve legacy account storage.');
        }
        if (debugDatabaseFactory == null &&
            !await _keyStore.copyPassphrase(
              sourceFileName: previousAccountName,
              targetFileName: targetName,
            )) {
          throw StateError(
            'Cannot safely isolate the saved account database: encryption key is missing.',
          );
        }
        await File(previousAccount).copy(target);
      } else if (!await File(previousAccount).exists() &&
          await File(legacy).exists()) {
        const legacyClaimKey = 'muthbat_legacy_database_claim_v1';
        final legacyClaim = prefs.getString(legacyClaimKey);
        final claimValue = '$_environmentNamespace:$userId';
        if (legacyClaim == null || legacyClaim == claimValue) {
          final old = await _factory.openDatabase(
            legacy,
            options: OpenDatabaseOptions(readOnly: true, singleInstance: false),
          );
          bool belongsToUser = false;
          try {
            final profiles = await old.query('local_profiles', columns: ['id']);
            belongsToUser =
                profiles.length == 1 && profiles.single['id'] == userId;
          } finally {
            await old.close();
          }
          if (belongsToUser) {
            if (!await prefs.setString(legacyClaimKey, claimValue)) {
              throw StateError('Unable to reserve legacy account storage.');
            }
            await File(legacy).copy(target);
          }
        }
      }
    }
    _accountId = userId;
    await database;
  }

  Future<void> lockAccount() => _serializeAccountTransition(_lockAccount);

  Future<void> _lockAccount() async {
    await _waitForDatabaseOpen();
    await _database?.close();
    _database = null;
    _accountId = null;
  }

  /// Irreversibly removes every local trace of [userId] after the server
  /// confirmed the account deletion: database files, their encryption keys and
  /// the remembered-account preferences.
  Future<void> deleteAccountData(
    String userId,
  ) => _serializeAccountTransition(() async {
    if (!RegExp(r'^[a-fA-F0-9-]{36}$').hasMatch(userId)) {
      throw ArgumentError('Invalid account id');
    }
    if (_accountId == userId) await _lockAccount();
    final directory = await _factory.getDatabasesPath();
    for (final name in [
      _accountFileName(userId),
      'muthbat_account_$userId.db',
    ]) {
      for (final suffix in const ['', '-wal', '-shm', '-journal']) {
        final file = File(join(directory, '$name$suffix'));
        if (await file.exists()) await file.delete();
      }
      if (debugDatabaseFactory == null) {
        await _keyStore.removePassphrase(name);
      }
    }
    // Same scope as the database files removed above.
    final attachments = await _attachmentsDirectory(userId);
    if (await attachments.exists()) await attachments.delete(recursive: true);
    final prefs = await SharedPreferences.getInstance();
    // The pre-account database is copied, not moved, into the account
    // file. Remove the original too when it is this account's data.
    const legacyClaimKey = 'muthbat_legacy_database_claim_v1';
    final legacyPath = join(directory, _dbName);
    var ownsLegacy =
        prefs.getString(legacyClaimKey)?.endsWith(':$userId') ?? false;
    if (!ownsLegacy && await File(legacyPath).exists()) {
      try {
        final old = await _factory.openDatabase(
          legacyPath,
          options: OpenDatabaseOptions(readOnly: true, singleInstance: false),
        );
        try {
          final profiles = await old.query('local_profiles', columns: ['id']);
          ownsLegacy = profiles.length == 1 && profiles.single['id'] == userId;
        } finally {
          await old.close();
        }
      } catch (_) {
        // Unreadable or another format: ownership is unproven, keep it.
        ownsLegacy = false;
      }
    }
    if (ownsLegacy) {
      for (final suffix in const ['', '-wal', '-shm', '-journal']) {
        final file = File('$legacyPath$suffix');
        if (await file.exists()) await file.delete();
      }
      if (debugDatabaseFactory == null) {
        await _keyStore.removePassphrase(_dbName);
      }
      await prefs.remove(legacyClaimKey);
    }
    for (final key in [_rememberedOwnerKey, _rememberedCustomerKey]) {
      if (prefs.getString(key) == userId) await prefs.remove(key);
    }
    await prefs.remove('muthbat_legacy_account_claim_v1_$userId');
  });

  /// Reopens this account's database after another Flutter engine closed the
  /// native sqflite connection while this isolate retained a stale handle.
  Future<void> reopenAccount(String userId) =>
      _serializeAccountTransition(() => _reopenAccount(userId));

  Future<void> _reopenAccount(String userId) async {
    await _waitForDatabaseOpen();
    if (_accountId != userId) {
      throw StateError('Account changed while recovering local storage');
    }
    final stale = _database;
    _database = null;
    try {
      await stale?.close();
    } catch (_) {
      // A different engine may already have closed the native connection.
    }
    if (_accountId != userId) {
      throw StateError('Account changed while recovering local storage');
    }
    await database;
  }

  Future<void> _waitForDatabaseOpen() async {
    try {
      await _openingDatabase;
    } catch (_) {
      // The caller opening the database receives the error. A failed open
      // must not prevent locking or switching away from the account.
    }
  }

  Future<T> _serializeAccountTransition<T>(Future<T> Function() operation) {
    final previous = _accountTransition;
    final gate = Completer<void>();
    _accountTransition = gate.future;
    return () async {
      await previous;
      try {
        return await operation();
      } finally {
        gate.complete();
      }
    }();
  }

  Future<Database> get database async {
    if (_accountId == null) throw StateError('Account storage is locked');
    final current = _database;
    if (current != null && current.isOpen) return current;
    // WorkManager runs in another Flutter engine. If that engine closed the
    // native sqflite connection, discard the stale Dart handle and reopen the
    // currently bound account database on demand.
    _database = null;
    // Startup services can request storage together. With singleInstance:false,
    // separate opens would contend on migrations and SQLCipher initialization.
    final opening = _openingDatabase ??= _initDatabase();
    try {
      final opened = await opening;
      _database = opened;
      return opened;
    } finally {
      if (identical(_openingDatabase, opening)) _openingDatabase = null;
    }
  }

  Future<Database> _initDatabase() async {
    final dbPath = await _factory.getDatabasesPath();
    final fileName = _accountId == null
        ? _dbName
        : _accountFileName(_accountId!);
    final path = join(dbPath, fileName);
    final usingRealEncryption = debugDatabaseFactory == null;

    Future<void> onConfigure(Database db) async {
      await db.execute('PRAGMA foreign_keys = ON');
    }

    if (!usingRealEncryption) {
      return _factory.openDatabase(
        path,
        options: OpenDatabaseOptions(
          singleInstance: false,
          version: _dbVersion,
          onCreate: _onCreate,
          onUpgrade: _onUpgrade,
          onConfigure: onConfigure,
        ),
      );
    }

    final passphrase = await _keyStore.passphraseFor(fileName);
    // Covers both a normal in-place upgrade and the legacy bindAccount() file
    // copy above, which copies the old plaintext file verbatim.
    await migratePlaintextSqliteToEncrypted(path: path, passphrase: passphrase);

    return _factory.openDatabase(
      path,
      options: SqlCipherOpenDatabaseOptions(
        // WorkManager has a separate Dart singleton but shares the native
        // plugin. Its cleanup must never close the foreground connection.
        singleInstance: false,
        password: passphrase,
        version: _dbVersion,
        onCreate: _onCreate,
        onUpgrade: _onUpgrade,
        onConfigure: onConfigure,
      ),
    );
  }

  // ==================== الترحيلات المنهجية (Migrations) ====================

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await _migrateToV2(db);
    }
    if (oldVersion < 3) {
      await _migrateToV3(db);
    }
    if (oldVersion < 4) {
      await _migrateToV4(db);
    }
    if (oldVersion < 5) {
      await _migrateToV5(db);
    }
    if (oldVersion < 6) {
      await _migrateToV6(db);
    }
    if (oldVersion < 7) {
      await _migrateToV7(db);
    }
    if (oldVersion < 8) {
      await db.execute(
        'ALTER TABLE local_ledger_entries ADD COLUMN local_category_label TEXT',
      );
    }
    if (oldVersion < 9) {
      await _migrateToV9(db);
    }
    if (oldVersion < 10) await _migrateToV10(db);
    if (oldVersion < 11) await _migrateToV11(db);
    if (oldVersion < 12) await _migrateToV12(db);
    if (oldVersion < 13) await _migrateToV13(db, existingQueue: true);
    if (oldVersion < 14) await _migrateToV14(db);
    if (oldVersion < 15) await _migrateToV15(db);
    if (oldVersion < 16) await _migrateToV16(db);
  }

  /// v16: entries are found by customer and by store, newest first, without
  /// reading the whole table or sorting it.
  Future<void> _migrateToV16(Database db) async {
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_entries_customer_time '
      'ON local_ledger_entries'
      '(business_customer_id, occurred_at DESC, created_at DESC)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_entries_business_time '
      'ON local_ledger_entries'
      '(business_id, occurred_at DESC, created_at DESC)',
    );
  }

  /// v15: amendments of entries, both those waiting to be sent and a copy of
  /// the server's, so an entry's history opens without internet.
  Future<void> _migrateToV15(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS local_ledger_entry_amendments (
        id TEXT PRIMARY KEY,
        business_id TEXT NOT NULL,
        original_entry_id TEXT NOT NULL,
        reversal_entry_id TEXT NOT NULL,
        replacement_entry_id TEXT NOT NULL,
        before_json TEXT NOT NULL,
        after_json TEXT NOT NULL,
        reason TEXT NOT NULL,
        created_at TEXT NOT NULL,
        sync_status TEXT NOT NULL DEFAULT 'synced'
      )
    ''');
    for (final column in ['original_entry_id', 'replacement_entry_id']) {
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_local_amendments_$column '
        'ON local_ledger_entry_amendments($column)',
      );
    }
  }

  /// v14: independent customer profile fields + itemized debt lines.
  Future<void> _migrateToV14(Database db) async {
    await _addColumnIfMissing(
      db,
      'local_profiles',
      'customer_display_name',
      'customer_display_name TEXT',
    );
    await _addColumnIfMissing(
      db,
      'local_profiles',
      'customer_city',
      'customer_city TEXT',
    );
    await db.execute('''
      CREATE TABLE IF NOT EXISTS local_ledger_entry_items (
        entry_id TEXT NOT NULL,
        line_no INTEGER NOT NULL,
        item_name TEXT NOT NULL,
        unit TEXT,
        quantity REAL NOT NULL,
        unit_price REAL NOT NULL,
        line_total REAL NOT NULL,
        PRIMARY KEY (entry_id, line_no)
      )
    ''');
  }

  /// v13: `dispatched_at` records the first time a command was handed to the
  /// network. A command that was never dispatched cannot exist on the server,
  /// so the merchant may cancel it locally without a reversal.
  Future<void> _migrateToV13(Database db, {required bool existingQueue}) async {
    await _addColumnIfMissing(
      db,
      'offline_mutations_queue',
      'dispatched_at',
      'dispatched_at TEXT',
    );
    if (existingQueue) {
      // History before this column is unknown: treat every queued command as
      // possibly sent, so none of them becomes cancellable by mistake.
      await db.execute(
        'UPDATE offline_mutations_queue SET dispatched_at = created_at '
        'WHERE dispatched_at IS NULL',
      );
    }
  }

  Future<void> _migrateToV11(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS local_dispute_messages (
        id TEXT PRIMARY KEY,
        dispute_id TEXT NOT NULL,
        sender_user_id TEXT NOT NULL,
        message TEXT NOT NULL,
        created_at TEXT NOT NULL,
        sync_status TEXT NOT NULL DEFAULT 'synced',
        client_request_id TEXT UNIQUE
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_dispute_messages ON local_dispute_messages(dispute_id,created_at)',
    );
  }

  Future<void> _migrateToV12(Database db) async {
    await _addColumnIfMissing(
      db,
      'local_dispute_messages',
      'sender_workspace',
      'sender_workspace TEXT',
    );
  }

  Future<void> _migrateToV10(Database db) async {
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_customer_directory ON local_business_customers(business_id,is_archived,updated_at DESC,local_display_name ASC)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_currency_business ON local_customer_currency_balances(business_id,business_customer_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_queue_dependency ON offline_mutations_queue(depends_on_client_request_id)',
    );
    final rejected = await db.query(
      'offline_mutations_queue',
      columns: ['client_request_id'],
      where:
          "status='dead_letter' AND COALESCE(last_error_code,'') != 'dependency_failed'",
    );
    for (final row in rejected) {
      final id = row['client_request_id'] as String;
      await _setDirectoryFailure(db, id, 'dead_letter');
      await _blockMutationDescendants(db, id);
    }
  }

  Future<bool> _columnExists(
    DatabaseExecutor db,
    String table,
    String column,
  ) async {
    final rows = await db.rawQuery('PRAGMA table_info($table)');
    return rows.any((r) => r['name'] == column);
  }

  Future<void> _addColumnIfMissing(
    DatabaseExecutor db,
    String table,
    String column,
    String columnDef,
  ) async {
    if (!await _columnExists(db, table, column)) {
      await db.execute('ALTER TABLE $table ADD COLUMN $columnDef');
    }
  }

  /// الترقية إلى v2: أرصدة العملات + أعمدة التصنيف والسداد للقيود.
  Future<void> _migrateToV2(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS local_customer_currency_balances (
        id TEXT PRIMARY KEY,
        business_id TEXT NOT NULL,
        business_customer_id TEXT NOT NULL,
        currency_code TEXT NOT NULL,
        current_balance REAL DEFAULT 0.0,
        total_debits REAL DEFAULT 0.0,
        total_credits REAL DEFAULT 0.0,
        entry_count INTEGER DEFAULT 0,
        last_entry_at TEXT,
        updated_at TEXT,
        UNIQUE(business_customer_id, currency_code)
      )
    ''');

    await _addColumnIfMissing(
      db,
      'local_ledger_entries',
      'category',
      'category TEXT DEFAULT "goods"',
    );
    await _addColumnIfMissing(
      db,
      'local_ledger_entries',
      'payment_method',
      'payment_method TEXT DEFAULT "cash"',
    );
    await _addColumnIfMissing(
      db,
      'local_ledger_entries',
      'reference_number',
      'reference_number TEXT',
    );
    await _addColumnIfMissing(
      db,
      'local_ledger_entries',
      'bank_or_agent_name',
      'bank_or_agent_name TEXT',
    );
    await _addColumnIfMissing(
      db,
      'local_ledger_entries',
      'attachment_path',
      'attachment_path TEXT',
    );
  }

  /// الترقية إلى v3: دورة حياة الطابور + تسوية المعرّفات + نقاط التحقق.
  Future<void> _migrateToV3(Database db) async {
    // 1. أعمدة دورة حياة الطابور
    await _addColumnIfMissing(
      db,
      'offline_mutations_queue',
      'status',
      "status TEXT NOT NULL DEFAULT 'pending'",
    );
    await _addColumnIfMissing(
      db,
      'offline_mutations_queue',
      'next_retry_at',
      'next_retry_at TEXT',
    );
    await _addColumnIfMissing(
      db,
      'offline_mutations_queue',
      'last_error_code',
      'last_error_code TEXT',
    );
    await _addColumnIfMissing(
      db,
      'offline_mutations_queue',
      'server_entity_id',
      'server_entity_id TEXT',
    );
    await _addColumnIfMissing(
      db,
      'offline_mutations_queue',
      'local_ref_id',
      'local_ref_id TEXT',
    );
    await _addColumnIfMissing(
      db,
      'offline_mutations_queue',
      'depends_on_client_request_id',
      'depends_on_client_request_id TEXT',
    );

    // العناصر القديمة (قبل دورة الحياة) تعود إلى pending لتُعاد جدولتها
    await db.rawUpdate(
      "UPDATE offline_mutations_queue SET status = 'pending' WHERE status IS NULL OR status = ''",
    );

    // 2. جدول تسوية المعرّفات المحلية مع معرّفات السيرفر
    await db.execute('''
      CREATE TABLE IF NOT EXISTS local_id_map (
        local_id TEXT PRIMARY KEY,
        server_id TEXT NOT NULL,
        entity_type TEXT NOT NULL,
        created_at TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_id_map_server ON local_id_map(server_id)',
    );

    // 3. نقاط تحقق السحب التزايدي (مرآة محلية لـ public.sync_checkpoints)
    await db.execute('''
      CREATE TABLE IF NOT EXISTS local_sync_checkpoints (
        business_id TEXT PRIMARY KEY,
        cursor_value TEXT,
        updated_at TEXT
      )
    ''');

    // 4. حالة المزامنة العامة (مثل معرّف الجهاز الثابت)
    await db.execute('''
      CREATE TABLE IF NOT EXISTS local_sync_state (
        key TEXT PRIMARY KEY,
        value TEXT
      )
    ''');

    // 5. رصيد السيرفر المنفصل (حماية الدلتا التفاؤلية من الكتابة الفوقية)
    await _addColumnIfMissing(
      db,
      'local_business_customers',
      'server_balance',
      'server_balance REAL',
    );
    await _addColumnIfMissing(
      db,
      'local_business_customers',
      'overdue_balance',
      'overdue_balance REAL DEFAULT 0.0',
    );
    await _addColumnIfMissing(
      db,
      'local_businesses',
      'additional_currencies',
      'additional_currencies TEXT DEFAULT \'[]\'',
    );
  }

  Future<void> _migrateToV4(Database db) async {
    await _addColumnIfMissing(
      db,
      'local_businesses',
      'additional_currencies',
      "additional_currencies TEXT DEFAULT '[]'",
    );
  }

  Future<void> _migrateToV5(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS local_currencies (
        code TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        symbol TEXT NOT NULL,
        decimal_scale INTEGER NOT NULL DEFAULT 4,
        is_active INTEGER NOT NULL DEFAULT 1,
        updated_at TEXT
      )
    ''');
    await _addColumnIfMissing(
      db,
      'local_ledger_entries',
      'amount_minor',
      'amount_minor INTEGER',
    );
    await _addColumnIfMissing(
      db,
      'local_customer_currency_balances',
      'current_balance_minor',
      'current_balance_minor INTEGER DEFAULT 0',
    );
    await _addColumnIfMissing(
      db,
      'local_customer_currency_balances',
      'total_debits_minor',
      'total_debits_minor INTEGER DEFAULT 0',
    );
    await _addColumnIfMissing(
      db,
      'local_customer_currency_balances',
      'total_credits_minor',
      'total_credits_minor INTEGER DEFAULT 0',
    );
    await db.transaction((txn) async {
      for (final currency in CurrencyCatalog.defaults) {
        await txn.insert(
          'local_currencies',
          currency.toMap(),
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
      final entries = await txn.query('local_ledger_entries');
      for (final row in entries) {
        final amount = (row['amount'] as num?)?.toDouble();
        if (amount != null) {
          await txn.update(
            'local_ledger_entries',
            {'amount_minor': Money.fromNum(amount).minorUnits},
            where: 'id = ?',
            whereArgs: [row['id']],
          );
        }
      }
    });
  }

  Future<void> _migrateToV7(Database db) async {
    await _addColumnIfMissing(
      db,
      'local_businesses',
      'address',
      'address TEXT',
    );
    await _addColumnIfMissing(
      db,
      'local_businesses',
      'logo_path',
      'logo_path TEXT',
    );
    await _addColumnIfMissing(
      db,
      'local_businesses',
      'timezone',
      "timezone TEXT DEFAULT 'Asia/Aden'",
    );
  }

  /// v9 makes integer minor units the local accounting source of truth.
  /// REAL columns remain temporarily as read compatibility projections only.
  Future<void> _migrateToV9(Database db) async {
    for (final column in const [
      'credit_limit_minor',
      'current_balance_minor',
      'amount_customer_owes_minor',
      'amount_business_owes_customer_minor',
      'overdue_balance_minor',
      'server_balance_minor',
    ]) {
      await _addColumnIfMissing(
        db,
        'local_business_customers',
        column,
        '$column INTEGER',
      );
    }
    await db.transaction((txn) async {
      final customers = await txn.query('local_business_customers');
      for (final row in customers) {
        int? minor(String field) {
          final value = row[field] as num?;
          return value == null ? null : Money.fromNum(value).minorUnits;
        }

        await txn.update(
          'local_business_customers',
          {
            'credit_limit_minor': minor('credit_limit'),
            'current_balance_minor': minor('current_balance') ?? 0,
            'amount_customer_owes_minor': minor('amount_customer_owes') ?? 0,
            'amount_business_owes_customer_minor':
                minor('amount_business_owes_customer') ?? 0,
            'overdue_balance_minor': minor('overdue_balance') ?? 0,
            'server_balance_minor': minor('server_balance'),
          },
          where: 'id = ?',
          whereArgs: [row['id']],
        );
      }
      for (final currency in CurrencyCatalog.defaults) {
        await txn.insert(
          'local_currencies',
          currency.toMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  /// v6: repair databases created by builds that shipped the column in the
  /// model but did not bump the SQLite schema version.
  Future<void> _migrateToV6(Database db) async {
    await _addColumnIfMissing(
      db,
      'local_business_customers',
      'overdue_balance',
      'overdue_balance REAL DEFAULT 0.0',
    );
  }

  Future<void> _onCreate(Database db, int version) async {
    // 1. جدول الملف الشخصي المحلي
    await db.execute('''
      CREATE TABLE local_profiles (
        id TEXT PRIMARY KEY,
        display_name TEXT NOT NULL,
        avatar_path TEXT,
        city TEXT,
        customer_display_name TEXT,
        customer_city TEXT,
        preferred_language TEXT DEFAULT 'ar',
        user_type TEXT DEFAULT 'merchant',
        phone TEXT,
        created_at TEXT,
        updated_at TEXT
      )
    ''');

    // 2. جدول المحلات المحلية
    await db.execute('''
      CREATE TABLE local_businesses (
        id TEXT PRIMARY KEY,
        owner_user_id TEXT NOT NULL,
        name TEXT NOT NULL,
        business_type TEXT,
        currency_code TEXT DEFAULT 'YER',
        additional_currencies TEXT DEFAULT '[]',
        country_code TEXT DEFAULT 'YE',
        city TEXT,
        address TEXT,
        contact_phone TEXT,
        logo_path TEXT,
        timezone TEXT DEFAULT 'Asia/Aden',
        is_active INTEGER DEFAULT 1,
        created_at TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE local_currencies (
        code TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        symbol TEXT NOT NULL,
        decimal_scale INTEGER NOT NULL DEFAULT 4,
        is_active INTEGER NOT NULL DEFAULT 1,
        updated_at TEXT
      )
    ''');
    for (final currency in CurrencyCatalog.defaults) {
      await db.insert('local_currencies', currency.toMap());
    }

    // 3. جدول عملاء المحل المحليين
    await db.execute('''
      CREATE TABLE local_business_customers (
        id TEXT PRIMARY KEY,
        business_id TEXT NOT NULL,
        customer_id TEXT,
        local_display_name TEXT NOT NULL,
        local_note TEXT,
        phone TEXT,
        credit_limit REAL,
        default_due_days INTEGER,
        link_status TEXT DEFAULT 'unlinked',
        current_balance REAL DEFAULT 0.0,
        amount_customer_owes REAL DEFAULT 0.0,
        amount_business_owes_customer REAL DEFAULT 0.0,
        overdue_balance REAL DEFAULT 0.0,
        server_balance REAL,
        credit_limit_minor INTEGER,
        current_balance_minor INTEGER NOT NULL DEFAULT 0,
        amount_customer_owes_minor INTEGER NOT NULL DEFAULT 0,
        amount_business_owes_customer_minor INTEGER NOT NULL DEFAULT 0,
        overdue_balance_minor INTEGER NOT NULL DEFAULT 0,
        server_balance_minor INTEGER,
        is_archived INTEGER DEFAULT 0,
        sync_status TEXT DEFAULT 'synced',
        created_at TEXT,
        updated_at TEXT
      )
    ''');

    // 4. جدول القيود والديون المالية المحلية
    await db.execute('''
      CREATE TABLE local_ledger_entries (
        id TEXT PRIMARY KEY,
        business_id TEXT NOT NULL,
        business_customer_id TEXT NOT NULL,
        customer_id TEXT,
        entry_type TEXT NOT NULL,
        direction TEXT NOT NULL,
        amount REAL NOT NULL,
        amount_minor INTEGER,
        currency_code TEXT DEFAULT 'YER',
        category TEXT DEFAULT 'goods',
        local_category_label TEXT,
        payment_method TEXT DEFAULT 'cash',
        reference_number TEXT,
        bank_or_agent_name TEXT,
        attachment_path TEXT,
        description TEXT NOT NULL,
        occurred_at TEXT NOT NULL,
        due_date TEXT,
        external_reference TEXT,
        client_request_id TEXT UNIQUE NOT NULL,
        confirmation_status TEXT DEFAULT 'not_available',
        dispute_status TEXT DEFAULT 'none',
        is_reversed INTEGER DEFAULT 0,
        sync_status TEXT DEFAULT 'synced',
        created_at TEXT
      )
    ''');

    // 5. جدول أرصدة العملاء متعددة العملات
    await db.execute('''
      CREATE TABLE local_customer_currency_balances (
        id TEXT PRIMARY KEY,
        business_id TEXT NOT NULL,
        business_customer_id TEXT NOT NULL,
        currency_code TEXT NOT NULL,
        current_balance REAL DEFAULT 0.0,
        current_balance_minor INTEGER DEFAULT 0,
        total_debits REAL DEFAULT 0.0,
        total_debits_minor INTEGER DEFAULT 0,
        total_credits REAL DEFAULT 0.0,
        total_credits_minor INTEGER DEFAULT 0,
        entry_count INTEGER DEFAULT 0,
        last_entry_at TEXT,
        updated_at TEXT,
        UNIQUE(business_customer_id, currency_code)
      )
    ''');

    // 6. جدول طابور الأوامر غير المتصلة (Offline Mutation Queue) بدورة حياة كاملة
    await db.execute('''
      CREATE TABLE offline_mutations_queue (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        client_request_id TEXT UNIQUE NOT NULL,
        command_type TEXT NOT NULL,
        payload_json TEXT NOT NULL,
        local_ref_id TEXT,
        status TEXT NOT NULL DEFAULT 'pending',
        attempt_count INTEGER DEFAULT 0,
        next_retry_at TEXT,
        last_error TEXT,
        last_error_code TEXT,
        server_entity_id TEXT,
        depends_on_client_request_id TEXT,
        created_at TEXT NOT NULL
      )
    ''');
    await _migrateToV13(db, existingQueue: false);

    // 7. جدول النزاعات المحلية
    await db.execute('''
      CREATE TABLE local_disputes (
        id TEXT PRIMARY KEY,
        entry_id TEXT NOT NULL,
        business_id TEXT NOT NULL,
        customer_id TEXT NOT NULL,
        reason TEXT NOT NULL,
        description TEXT NOT NULL,
        status TEXT DEFAULT 'open',
        resolution_note TEXT,
        created_at TEXT
      )
    ''');
    await _migrateToV11(db);
    await _migrateToV12(db);

    // 8. جدول تسوية المعرّفات المحلية مع معرّفات السيرفر
    await db.execute('''
      CREATE TABLE local_id_map (
        local_id TEXT PRIMARY KEY,
        server_id TEXT NOT NULL,
        entity_type TEXT NOT NULL,
        created_at TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_local_id_map_server ON local_id_map(server_id)',
    );

    // 9. نقاط تحقق السحب التزايدي (مرآة محلية لـ public.sync_checkpoints)
    await db.execute('''
      CREATE TABLE local_sync_checkpoints (
        business_id TEXT PRIMARY KEY,
        cursor_value TEXT,
        updated_at TEXT
      )
    ''');

    // 10. حالة المزامنة العامة (مثل معرّف الجهاز الثابت)
    await db.execute('''
      CREATE TABLE local_sync_state (
        key TEXT PRIMARY KEY,
        value TEXT
      )
    ''');
    await _migrateToV10(db);
    await _migrateToV14(db);
    await _migrateToV15(db);
    await _migrateToV16(db);
  }

  Future<void> saveLedgerEntryItems(
    String entryId,
    List<Map<String, dynamic>> items, {
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await database;
    await _writeTransaction(db, (txn) async {
      await txn.delete(
        'local_ledger_entry_items',
        where: 'entry_id = ?',
        whereArgs: [entryId],
      );
      for (var i = 0; i < items.length; i++) {
        final item = items[i];
        await txn.insert('local_ledger_entry_items', {
          'entry_id': entryId,
          'line_no': (item['line_no'] as num?)?.toInt() ?? (i + 1),
          'item_name': (item['item_name'] ?? '').toString(),
          'unit': item['unit'],
          'quantity': (item['quantity'] as num).toDouble(),
          'unit_price': (item['unit_price'] as num).toDouble(),
          'line_total': (item['line_total'] as num).toDouble(),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    });
  }

  Future<List<Map<String, dynamic>>> getLedgerEntryItems(String entryId) async {
    final db = await database;
    var rows = await db.query(
      'local_ledger_entry_items',
      where: 'entry_id = ?',
      whereArgs: [entryId],
      orderBy: 'line_no ASC',
    );
    if (rows.isEmpty) {
      final mapped = await getServerId(entryId);
      if (mapped != null && mapped != entryId) {
        rows = await db.query(
          'local_ledger_entry_items',
          where: 'entry_id = ?',
          whereArgs: [mapped],
          orderBy: 'line_no ASC',
        );
      }
    }
    return rows;
  }

  Future<Map<String, List<Map<String, dynamic>>>> getLedgerEntryItemsForEntries(
    Iterable<String> entryIds,
  ) async {
    final unique = entryIds.toSet().toList();
    if (unique.isEmpty) return const {};
    final db = await database;
    final marks = List.filled(unique.length, '?').join(',');
    final rows = await db.rawQuery(
      'SELECT entry_id, line_no, item_name, unit, quantity, unit_price, line_total '
      'FROM local_ledger_entry_items WHERE entry_id IN ($marks) '
      'ORDER BY entry_id ASC, line_no ASC',
      unique,
    );
    final grouped = <String, List<Map<String, dynamic>>>{};
    for (final row in rows) {
      final id = row['entry_id'] as String;
      grouped.putIfAbsent(id, () => []).add(row);
    }
    return grouped;
  }

  Future<List<Map<String, dynamic>>> getContactsNeedingRefresh(
    String businessId,
  ) async {
    final db = await database;
    return db.rawQuery(
      '''SELECT c.id,c.updated_at FROM local_business_customers c
      LEFT JOIN local_sync_state s ON s.key='contact:'||c.id
      WHERE c.business_id=? AND c.is_archived=0 AND c.sync_status='synced'
      AND (s.value IS NULL OR s.value != COALESCE(c.updated_at,'')) ORDER BY c.id''',
      [businessId],
    );
  }

  Future<void> cacheCustomerContacts(
    String businessId,
    List<Map<String, dynamic>> requested,
    Map<String, String> phones,
  ) async {
    final db = await database;
    await db.transaction((txn) async {
      for (final row in requested) {
        final id = row['id'] as String;
        final version = row['updated_at'] as String? ?? '';
        if (phones.containsKey(id)) {
          await txn.update(
            'local_business_customers',
            {'phone': phones[id]},
            where:
                "id=? AND business_id=? AND sync_status='synced' AND COALESCE(updated_at,'')=?",
            whereArgs: [id, businessId, version],
          );
        }
        await txn.insert('local_sync_state', {
          'key': 'contact:$id',
          'value': version,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    });
  }

  // ==================== عمليات الملف الشخصي والمحل ====================

  Future<void> saveProfile(Map<String, dynamic> profile) async {
    final db = await database;
    await db.insert(
      'local_profiles',
      profile,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Changes only [fields] of the saved profile, leaving the rest as it is.
  Future<void> updateProfileFields(
    String userId,
    Map<String, dynamic> fields,
  ) async {
    if (fields.isEmpty) return;
    final db = await database;
    await db.update(
      'local_profiles',
      {...fields, 'updated_at': DateTime.now().toIso8601String()},
      where: 'id = ?',
      whereArgs: [userId],
    );
  }

  Future<Map<String, dynamic>?> getProfile(String userId) async {
    final db = await database;
    final results = await db.query(
      'local_profiles',
      where: 'id = ?',
      whereArgs: [userId],
      limit: 1,
    );
    return results.isNotEmpty ? results.first : null;
  }

  Future<Map<String, dynamic>?> getProfileByPhone(String phone) async {
    final db = await database;
    final results = await db.query(
      'local_profiles',
      where: 'phone = ?',
      whereArgs: [phone],
      limit: 1,
    );
    return results.isNotEmpty ? results.first : null;
  }

  Future<void> saveBusiness(Map<String, dynamic> business) async {
    final db = await database;
    await db.transaction((txn) async {
      final pending = await txn.query(
        'offline_mutations_queue',
        columns: ['id'],
        // A refused edit (dead letter) must not keep hiding the server's
        // values; only an edit still on its way does.
        where:
            "local_ref_id=? AND command_type='update_business_profile' "
            "AND status!='dead_letter'",
        whereArgs: [business['id']],
        limit: 1,
      );
      final row = Map<String, dynamic>.from(business);
      if (pending.isNotEmpty) {
        final saved = await txn.query(
          'local_businesses',
          where: 'id=?',
          whereArgs: [business['id']],
          limit: 1,
        );
        if (saved.isNotEmpty) {
          for (final field in const [
            'name',
            'business_type',
            'country_code',
            'city',
            'address',
            'contact_phone',
            'timezone',
          ]) {
            row[field] = saved.first[field];
          }
        }
      }
      await txn.insert(
        'local_businesses',
        row,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });
    await rememberOwner();
  }

  Future<Map<String, dynamic>?> getBusinessByOwnerId(String ownerUserId) async {
    final db = await database;
    // Honor the account-scoped workspace selected after a notebook import,
    // including remembered/offline owner entry points.
    final rawAccess = await getSyncStateValue('business_access_v1');
    if (rawAccess != null) {
      try {
        final access = jsonDecode(rawAccess);
        if (access is Map &&
            access['user_id'] == ownerUserId &&
            access['role'] == 'owner' &&
            access['business_id'] is String) {
          final selected = await db.query(
            'local_businesses',
            where: 'id = ? AND owner_user_id = ? AND is_active = 1',
            whereArgs: [access['business_id'], ownerUserId],
            limit: 1,
          );
          if (selected.isNotEmpty) return selected.first;
        }
      } on FormatException {
        // A malformed UI preference cannot grant access or hide valid data.
      }
    }
    final results = await db.query(
      'local_businesses',
      where: 'owner_user_id = ? AND is_active = 1',
      whereArgs: [ownerUserId],
      limit: 1,
    );
    return results.isNotEmpty ? results.first : null;
  }

  Future<Map<String, dynamic>?> getActiveBusiness([String? ownerUserId]) async {
    final db = await database;
    if (ownerUserId != null && ownerUserId.isNotEmpty) {
      final res = await getBusinessByOwnerId(ownerUserId);
      if (res != null) return res;
    }
    if (ownerUserId == null || ownerUserId != _accountId) return null;
    final raw = await getSyncStateValue('business_access_v1');
    if (raw == null) return null;
    final access = jsonDecode(raw);
    if (access is! Map ||
        access['user_id'] != ownerUserId ||
        access['business_id'] is! String) {
      return null;
    }
    final results = await db.query(
      'local_businesses',
      where: 'id = ? AND is_active = 1',
      whereArgs: [access['business_id']],
      limit: 1,
    );
    return results.isEmpty ? null : results.first;
  }

  // ==================== عمليات العملاء (Customers) ====================

  Future<List<Map<String, dynamic>>> getBusinessCustomers(
    String businessId, {
    bool archived = false,
    String? searchQuery,
    int? limit,
    int offset = 0,
  }) async {
    final db = await database;
    String whereClause =
        'business_id = ? AND is_archived = ${archived ? 1 : 0}';
    List<dynamic> whereArgs = [businessId];

    if (searchQuery != null && searchQuery.trim().isNotEmpty) {
      whereClause += ' AND (local_display_name LIKE ? OR phone LIKE ?)';
      final q = '%${searchQuery.trim()}%';
      whereArgs.addAll([q, q]);
    }

    return await db.query(
      'local_business_customers',
      where: whereClause,
      whereArgs: whereArgs,
      orderBy: 'updated_at DESC, local_display_name ASC, id ASC',
      limit: limit,
      offset: offset,
    );
  }

  Future<Map<String, dynamic>?> getCustomerById(String customerId) async {
    final db = await database;
    final results = await db.query(
      'local_business_customers',
      where: 'id = ?',
      whereArgs: [customerId],
      limit: 1,
    );
    return results.isNotEmpty ? results.first : null;
  }

  /// إدراج/تحديث عميل مع حماية السجلات المعلقة من الكتابة الفوقية.
  ///
  /// عند [fromServer] = true وسجل محلي `sync_status` يبدأ بـ `pending`:
  /// لا تُمس الحقول الوصفية (الاسم/الملاحة/الحد) ولا الحالة، ويُخزَّن رصيد
  /// السيرفر في `server_balance` فقط (العرض = رصيد السيرفر + الدلتا التفاؤلية).
  Future<void> upsertBusinessCustomer(
    Map<String, dynamic> customer, {
    bool fromServer = false,
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await database;
    final id = customer['id'] as String?;

    if (fromServer && id != null) {
      return _writeTransaction(db, (txn) async {
        final existing = await txn.query(
          'local_business_customers',
          where: 'id = ?',
          whereArgs: [id],
          limit: 1,
        );

        final profileCommands = await txn.query(
          'offline_mutations_queue',
          columns: ['id'],
          where: "local_ref_id=? AND command_type='mutate_customer_profile'",
          whereArgs: [id],
          limit: 1,
        );
        final pendingCustomer =
            (profileCommands.isNotEmpty && existing.isNotEmpty) ||
            existing.isNotEmpty &&
                (existing.first['sync_status'] as String? ?? '').startsWith(
                  'pending',
                );
        final row = pendingCustomer
            ? Map<String, dynamic>.from(existing.first)
            : Map<String, dynamic>.from(customer);
        row['link_status'] = customer['link_status'] ?? row['link_status'];
        // The server still says "archived" until a queued restore reaches it.
        if (profileCommands.isEmpty ||
            (customer['is_archived'] == 1 &&
                await _queuedArchiveAction(txn, id) != 'restore')) {
          row['is_archived'] = customer['is_archived'] ?? row['is_archived'];
        }
        // Phone is private directory data, absent from the public customer
        // projection. Absence is not a request to erase the device's contact.
        if (!customer.containsKey('phone') && existing.isNotEmpty) {
          row['phone'] = existing.first['phone'];
        }
        row['server_balance'] =
            (customer['current_balance'] as num?)?.toDouble() ?? 0.0;
        final business = await txn.query(
          'local_businesses',
          columns: ['currency_code'],
          where: 'id=?',
          whereArgs: [customer['business_id']],
          limit: 1,
        );
        final base = business.isEmpty
            ? 'YER'
            : business.first['currency_code'] as String? ?? 'YER';
        final delta = await _pendingDelta(txn, id, base);
        final displayed = Money.fromMinorUnits(
          Money.fromNum(customer['current_balance'] as num? ?? 0).minorUnits +
              delta.$1,
        ).toDouble();
        row['current_balance'] = displayed;
        row['amount_customer_owes'] = displayed > 0 ? displayed : 0.0;
        row['amount_business_owes_customer'] = displayed < 0 ? -displayed : 0.0;
        _addCustomerMinorUnits(row);
        await txn.insert(
          'local_business_customers',
          row,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        return;
      });
    }

    final row = Map<String, dynamic>.from(customer);
    _addCustomerMinorUnits(row);
    await db.insert(
      'local_business_customers',
      row,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  static void _addCustomerMinorUnits(Map<String, dynamic> row) {
    const fields = {
      'credit_limit': 'credit_limit_minor',
      'current_balance': 'current_balance_minor',
      'amount_customer_owes': 'amount_customer_owes_minor',
      'amount_business_owes_customer': 'amount_business_owes_customer_minor',
      'overdue_balance': 'overdue_balance_minor',
      'server_balance': 'server_balance_minor',
    };
    for (final entry in fields.entries) {
      final value = row[entry.key] as num?;
      if (value != null) row[entry.value] = Money.fromNum(value).minorUnits;
    }
  }

  Future<(int, int, int, int)> _pendingDelta(
    DatabaseExecutor db,
    String customerId,
    String currency,
  ) async {
    final rows = await db.query(
      'local_ledger_entries',
      where:
          "business_customer_id=? AND currency_code=? AND (sync_status LIKE 'pending%' OR sync_status IN ('failed','blocked'))",
      whereArgs: [customerId, currency],
    );
    var debit = 0, credit = 0;
    for (final row in rows) {
      final amount =
          (row['amount_minor'] as num?)?.toInt() ??
          Money.fromNum(row['amount'] as num).minorUnits;
      if (row['direction'] == 'debit') {
        debit += amount;
      } else {
        credit += amount;
      }
    }
    return (debit - credit, debit, credit, rows.length);
  }

  // ==================== أرصدة العملات المتعددة للعملاء ====================

  Future<Map<String, double>> getCustomerCurrencyBalances(
    String businessCustomerId,
  ) async {
    final db = await database;
    final rows = await db.query(
      'local_customer_currency_balances',
      where: 'business_customer_id = ?',
      whereArgs: [businessCustomerId],
    );

    final Map<String, double> balances = {};
    for (final row in rows) {
      final curr = (row['currency_code'] as String?)?.toUpperCase() ?? 'YER';
      final minor = (row['current_balance_minor'] as num?)?.toInt();
      balances[curr] = minor == null
          ? ((row['current_balance'] as num?)?.toDouble() ?? 0.0)
          : Money.fromMinorUnits(minor).toDouble();
    }
    return balances;
  }

  /// One indexed scan for the whole directory, rather than N per-customer reads.
  Future<Map<String, Map<String, double>>> getBusinessCurrencyBalances(
    String businessId, {
    List<String>? customerIds,
  }) async {
    final db = await database;
    final rows = await db.query(
      'local_customer_currency_balances',
      columns: [
        'business_customer_id',
        'currency_code',
        'current_balance_minor',
        'current_balance',
      ],
      where:
          'business_id=?${customerIds == null ? '' : ' AND business_customer_id IN (${List.filled(customerIds.length, '?').join(',')})'}',
      whereArgs: [businessId, ...?customerIds],
    );
    final result = <String, Map<String, double>>{};
    for (final row in rows) {
      final minor = (row['current_balance_minor'] as num?)?.toInt();
      (result[row['business_customer_id'] as String] ??=
          {})[(row['currency_code'] as String).toUpperCase()] = minor == null
          ? (row['current_balance'] as num? ?? 0).toDouble()
          : Money.fromMinorUnits(minor).toDouble();
    }
    return result;
  }

  Future<List<CurrencyInfo>> getCurrencies() async {
    final db = await database;
    final rows = await db.query(
      'local_currencies',
      where: 'is_active = 1',
      orderBy: 'code ASC',
    );
    return rows.map(CurrencyInfo.fromMap).toList();
  }

  Future<void> upsertCurrencies(List<Map<String, dynamic>> rows) async {
    final db = await database;
    await db.transaction((txn) async {
      for (final row in rows) {
        await txn.insert('local_currencies', {
          'code': (row['code'] as String).toUpperCase(),
          'name': row['name'],
          'symbol': row['symbol'],
          'decimal_scale': (row['decimal_scale'] as num?)?.toInt() ?? 4,
          'is_active': row['is_active'] == true || row['is_active'] == 1
              ? 1
              : 0,
          'updated_at': row['updated_at'],
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    });
  }

  Future<List<Map<String, dynamic>>> getAllCurrencyTotalsForBusiness(
    String businessId,
  ) async {
    final db = await database;
    return await db.rawQuery(
      '''
      SELECT 
        currency_code,
        SUM(CASE WHEN current_balance_minor > 0 THEN current_balance_minor ELSE 0 END) / 10000.0 as total_receivables,
        SUM(CASE WHEN current_balance_minor < 0 THEN ABS(current_balance_minor) ELSE 0 END) / 10000.0 as total_payables,
        COUNT(DISTINCT business_customer_id) as customer_count
      FROM local_customer_currency_balances
      WHERE business_id = ?
      GROUP BY currency_code
    ''',
      [businessId],
    );
  }

  Future<int> countActiveCustomers(String businessId) async {
    final db = await database;
    return Sqflite.firstIntValue(
          await db.rawQuery(
            'SELECT COUNT(*) FROM local_business_customers WHERE business_id=? AND is_archived=0',
            [businessId],
          ),
        ) ??
        0;
  }

  Future<List<Map<String, dynamic>>> getActiveCustomerTotals(
    String businessId,
    String baseCurrency,
  ) async {
    final db = await database;
    return db.rawQuery(
      '''WITH amounts AS (
      SELECT b.currency_code,COALESCE(b.current_balance_minor,ROUND(b.current_balance*10000)) minor
      FROM local_customer_currency_balances b JOIN local_business_customers c ON c.id=b.business_customer_id
      WHERE c.business_id=? AND c.is_archived=0
      UNION ALL SELECT ?,COALESCE(c.current_balance_minor,ROUND(c.current_balance*10000))
      FROM local_business_customers c WHERE c.business_id=? AND c.is_archived=0
      AND NOT EXISTS(SELECT 1 FROM local_customer_currency_balances b WHERE b.business_customer_id=c.id)
    ) SELECT currency_code,
      SUM(CASE WHEN minor>0 THEN minor ELSE 0 END)/10000.0 receivables,
      SUM(CASE WHEN minor<0 THEN -minor ELSE 0 END)/10000.0 payables,
      SUM(CASE WHEN minor!=0 THEN 1 ELSE 0 END) customers FROM amounts GROUP BY currency_code''',
      [businessId, baseCurrency, businessId],
    );
  }

  /// كتابة أرصدة العملات القادمة من السيرفر (Server-wins) مع حماية
  /// أرصدة العملاء الذين لديهم قيود تفاؤلية معلقة لم تُزامَن بعد.
  Future<void> upsertCurrencyBalancesFromServer(
    String businessId,
    List<Map<String, dynamic>> rows, {
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await database;
    await _writeTransaction(db, (txn) async {
      final pending = await txn.rawQuery(
        '''SELECT business_customer_id,currency_code,
        SUM(CASE WHEN direction='debit' THEN COALESCE(amount_minor,ROUND(amount*10000)) ELSE 0 END) AS debit,
        SUM(CASE WHEN direction='credit' THEN COALESCE(amount_minor,ROUND(amount*10000)) ELSE 0 END) AS credit,
        COUNT(*) AS count FROM local_ledger_entries WHERE business_id=?
        AND (sync_status LIKE 'pending%' OR sync_status IN ('failed','blocked'))
        GROUP BY business_customer_id,currency_code''',
        [businessId],
      );
      final deltas = <String, (int, int, int, int)>{};
      for (final row in pending) {
        final debit = (row['debit'] as num).toInt(),
            credit = (row['credit'] as num).toInt();
        deltas['${row['business_customer_id']}:${row['currency_code']}'] = (
          debit - credit,
          debit,
          credit,
          (row['count'] as num).toInt(),
        );
      }
      for (final row in rows) {
        final custId = row['business_customer_id'] as String?;
        if (custId == null) continue;

        final currency =
            (row['currency_code'] as String?)?.toUpperCase() ?? 'YER';
        final delta = deltas['$custId:$currency'] ?? (0, 0, 0, 0);
        final serverBalance = Money.fromMinorUnits(
          Money.fromNum(row['current_balance'] as num? ?? 0).minorUnits +
              delta.$1,
        ).toDouble();
        final serverDebits = (row['total_debits'] as num?)?.toDouble() ?? 0.0;
        final serverCredits = (row['total_credits'] as num?)?.toDouble() ?? 0.0;
        await txn.insert(
          'local_customer_currency_balances',
          {
            'id': 'bal-$custId-$currency',
            'business_id': businessId,
            'business_customer_id': custId,
            'currency_code': currency,
            'current_balance': serverBalance,
            'current_balance_minor': Money.fromNum(serverBalance).minorUnits,
            'total_debits': Money.fromMinorUnits(
              Money.fromNum(serverDebits).minorUnits + delta.$2,
            ).toDouble(),
            'total_debits_minor':
                Money.fromNum(serverDebits).minorUnits + delta.$2,
            'total_credits': Money.fromMinorUnits(
              Money.fromNum(serverCredits).minorUnits + delta.$3,
            ).toDouble(),
            'total_credits_minor':
                Money.fromNum(serverCredits).minorUnits + delta.$3,
            'entry_count':
                ((row['entry_count'] as num?)?.toInt() ?? 0) + delta.$4,
            'last_entry_at': row['last_entry_at'],
            'updated_at': DateTime.now().toIso8601String(),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  // ==================== عمليات القيود المالية (Ledger Entries) ====================

  /// Name of the business that owns [businessCustomerId], for documents.
  Future<String?> getBusinessNameForCustomer(String businessCustomerId) async {
    final db = await database;
    final rows = await db.rawQuery(
      '''SELECT b.name FROM local_business_customers c
      JOIN local_businesses b ON b.id = c.business_id
      WHERE c.id = ? LIMIT 1''',
      [businessCustomerId],
    );
    final name = rows.isEmpty ? null : rows.single['name'] as String?;
    return name == null || name.trim().isEmpty ? null : name.trim();
  }

  Future<List<Map<String, dynamic>>> getLedgerEntries(
    String businessCustomerId, {
    String? currencyCode,
  }) async {
    final db = await database;
    String whereClause = 'business_customer_id = ?';
    List<dynamic> whereArgs = [businessCustomerId];

    if (currencyCode != null && currencyCode.isNotEmpty) {
      whereClause += ' AND currency_code = ?';
      whereArgs.add(currencyCode.toUpperCase());
    }

    return await db.query(
      'local_ledger_entries',
      where: whereClause,
      whereArgs: whereArgs,
      orderBy: 'occurred_at DESC, created_at DESC',
    );
  }

  Future<List<Map<String, dynamic>>> getRecentBusinessLedgerEntries(
    String businessId, {
    int limit = 10,
  }) async {
    final db = await database;
    return db.query(
      'local_ledger_entries',
      where: 'business_id = ?',
      whereArgs: [businessId],
      orderBy: 'occurred_at DESC, created_at DESC',
      limit: limit,
    );
  }

  Future<List<Map<String, dynamic>>> getBusinessLedgerEntriesSince(
    String businessId,
    DateTime since,
  ) async {
    final db = await database;
    return db.query(
      'local_ledger_entries',
      where: 'business_id = ? AND julianday(occurred_at) >= julianday(?)',
      whereArgs: [businessId, since.toIso8601String()],
      orderBy: 'occurred_at DESC, created_at DESC',
    );
  }

  /// حفظ قيد تفاؤلي + تحديث الأرصدة + إدراج أمر في الطابور (معاملة واحدة).
  /// The latest unsent change of the customer itself (its creation, an edit,
  /// a restore). Entries recorded after it are sent once it succeeded.
  Future<Map<String, Object?>?> _pendingCustomerCommand(
    DatabaseExecutor txn,
    String customerId,
  ) async => (await txn.query(
    'offline_mutations_queue',
    columns: ['client_request_id', 'status'],
    where:
        "local_ref_id = ? AND command_type IN ('customer_directory', 'add_business_customer', 'pending_directory','mutate_customer_profile')",
    whereArgs: [customerId],
    orderBy: 'id DESC',
    limit: 1,
  )).firstOrNull;

  Future<void> saveLedgerEntryOptimistic({
    required Map<String, dynamic> entry,
    required String commandType,
    required Map<String, dynamic> payload,
    String? dependsOnClientRequestId,
    Map<String, dynamic>? dependentMutation,
    String? reversalOfEntryId,
    List<Map<String, dynamic>>? items,
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      final givenId = entry['business_customer_id'] as String;
      final currentId = await _currentCustomerId(txn, givenId);
      if (currentId != givenId) {
        entry = {...entry, 'business_customer_id': currentId};
        payload = Map<String, dynamic>.from(
          replaceReconciledIdDeep(payload, givenId, currentId) as Map,
        );
      }
      final customer = await txn.query(
        'local_business_customers',
        columns: ['is_archived'],
        where: 'id=?',
        whereArgs: [entry['business_customer_id']],
        limit: 1,
      );
      if (customer.isNotEmpty && customer.first['is_archived'] == 1) {
        throw StateError('العميل مؤرشف؛ لا يمكن إضافة حركة جديدة');
      }
      // One request is one entry. A confirmed payment notice reuses its id, so
      // saving it again must not replace the entry and move the balance twice.
      final recorded = await txn.query(
        'local_ledger_entries',
        columns: ['id'],
        where: 'client_request_id = ?',
        whereArgs: [entry['client_request_id']],
        limit: 1,
      );
      if (recorded.isNotEmpty) {
        throw StateError('هذه الدفعة مسجلة من قبل في حساب العميل');
      }
      if (reversalOfEntryId != null) {
        final originals = await txn.query(
          'local_ledger_entries',
          where: 'id = ?',
          whereArgs: [reversalOfEntryId],
          limit: 1,
        );
        if (originals.isEmpty) {
          throw StateError('القيد الأصلي غير موجود على هذا الجهاز');
        }
        final original = originals.single;
        await _assertNoQueuedAmendment(txn, reversalOfEntryId);
        final originalAmount = Money.fromNum(
          (original['amount'] as num).toDouble(),
        );
        final reversalAmount = Money.fromNum(
          (entry['amount'] as num).toDouble(),
        );
        if (original['business_id'] != entry['business_id'] ||
            original['business_customer_id'] != entry['business_customer_id'] ||
            original['currency_code'] != entry['currency_code'] ||
            original['direction'] == entry['direction'] ||
            originalAmount.minorUnits != reversalAmount.minorUnits ||
            original['entry_type'] == 'reversal' ||
            original['sync_status'] != 'synced' ||
            original['is_reversed'] == 1) {
          throw StateError(
            'لا يمكن عكس هذا القيد؛ تحقق من العملة وحالة المزامنة',
          );
        }
        await txn.update(
          'local_ledger_entries',
          {'is_reversed': 1},
          where: 'id = ?',
          whereArgs: [reversalOfEntryId],
        );
      }
      // إذا أضيف القيد لعميل محلي جديد، اجعله يعتمد على أمر إنشاء العميل.
      // هذا يمنع سباق إرسال الدين قبل حصول العميل على معرّفه الخادمي.
      String? effectiveDependency = dependsOnClientRequestId;
      if (effectiveDependency == null) {
        final customerId = entry['business_customer_id'] as String?;
        if (customerId != null) {
          final parent = await _pendingCustomerCommand(txn, customerId);
          effectiveDependency = parent?['client_request_id'] as String?;
        }
      }
      // 1. حفظ القيد المالي فوراً في الكاش المحلي
      await txn.insert(
        'local_ledger_entries',
        entry,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      if (items != null && items.isNotEmpty) {
        final eid = entry['id'] as String;
        await txn.delete(
          'local_ledger_entry_items',
          where: 'entry_id = ?',
          whereArgs: [eid],
        );
        for (var i = 0; i < items.length; i++) {
          final item = items[i];
          await txn.insert(
            'local_ledger_entry_items',
            {
              'entry_id': eid,
              'line_no': (item['line_no'] as num?)?.toInt() ?? (i + 1),
              'item_name': (item['item_name'] ?? '').toString(),
              'unit': item['unit'],
              'quantity': (item['quantity'] as num).toDouble(),
              'unit_price': (item['unit_price'] as num).toDouble(),
              'line_total': (item['line_total'] as num).toDouble(),
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
      }

      final double amount = (entry['amount'] as num).toDouble();
      final money = Money.fromNum(amount);
      final amountMinor = money.minorUnits;
      await txn.update(
        'local_ledger_entries',
        {'amount_minor': amountMinor},
        where: 'id = ?',
        whereArgs: [entry['id']],
      );
      final String entryType = entry['entry_type'] as String;
      final String direction = (entry['direction'] as String?) ?? 'debit';
      final String custId = entry['business_customer_id'] as String;
      final String businessId = entry['business_id'] as String;
      final String currency =
          (entry['currency_code'] as String?)?.toUpperCase() ?? 'YER';
      final businessRows = await txn.query(
        'local_businesses',
        columns: ['currency_code'],
        where: 'id = ?',
        whereArgs: [businessId],
        limit: 1,
      );
      final baseCurrency =
          ((businessRows.isNotEmpty
                          ? businessRows.first['currency_code']
                          : null)
                      as String? ??
                  'YER')
              .toUpperCase();

      // 2. تحديث جدول الأرصدة متعددة العملات (local_customer_currency_balances)
      final existingCurrencyRow = await txn.query(
        'local_customer_currency_balances',
        where: 'business_customer_id = ? AND currency_code = ?',
        whereArgs: [custId, currency],
        limit: 1,
      );

      int currBalMinor = 0;
      int debitsMinor = 0;
      int creditsMinor = 0;
      int count = 0;

      if (existingCurrencyRow.isNotEmpty) {
        currBalMinor =
            (existingCurrencyRow.first['current_balance_minor'] as num?)
                ?.toInt() ??
            Money.fromNum(
              (existingCurrencyRow.first['current_balance'] as num?)
                      ?.toDouble() ??
                  0,
            ).minorUnits;
        debitsMinor =
            (existingCurrencyRow.first['total_debits_minor'] as num?)
                ?.toInt() ??
            Money.fromNum(
              (existingCurrencyRow.first['total_debits'] as num?)?.toDouble() ??
                  0,
            ).minorUnits;
        creditsMinor =
            (existingCurrencyRow.first['total_credits_minor'] as num?)
                ?.toInt() ??
            Money.fromNum(
              (existingCurrencyRow.first['total_credits'] as num?)
                      ?.toDouble() ??
                  0,
            ).minorUnits;
        count =
            (existingCurrencyRow.first['entry_count'] as num?)?.toInt() ?? 0;
      }

      // العكس (reversal) يُعامل حسب اتجاهه: debit يضيف وcredit يطرح
      if (entryType == 'debt' || entryType == 'fee') {
        currBalMinor += amountMinor;
        debitsMinor += amountMinor;
      } else if (entryType == 'payment' || entryType == 'discount') {
        currBalMinor -= amountMinor;
        creditsMinor += amountMinor;
      } else if (entryType == 'reversal') {
        if (direction == 'debit') {
          currBalMinor += amountMinor;
          debitsMinor += amountMinor;
        } else {
          currBalMinor -= amountMinor;
          creditsMinor += amountMinor;
        }
      }

      await txn.insert(
        'local_customer_currency_balances',
        {
          'id': 'bal-$custId-$currency',
          'business_id': businessId,
          'business_customer_id': custId,
          'currency_code': currency,
          'current_balance': Money.fromMinorUnits(currBalMinor).toDouble(),
          'current_balance_minor': currBalMinor,
          'total_debits': Money.fromMinorUnits(debitsMinor).toDouble(),
          'total_debits_minor': debitsMinor,
          'total_credits': Money.fromMinorUnits(creditsMinor).toDouble(),
          'total_credits_minor': creditsMinor,
          'entry_count': count + 1,
          'last_entry_at':
              entry['occurred_at'] ?? DateTime.now().toUtc().toIso8601String(),
          'updated_at': DateTime.now().toIso8601String(),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

      // 3. تحديث الرصيد المسطح الافتراضي في جدول العميل (للتوافق القديم)
      final custRows = await txn.query(
        'local_business_customers',
        where: 'id = ?',
        whereArgs: [custId],
        limit: 1,
      );

      if (custRows.isNotEmpty && currency == baseCurrency) {
        int currentBalMinor =
            (custRows.first['current_balance_minor'] as num?)?.toInt() ??
            Money.fromNum(
              (custRows.first['current_balance'] as num?)?.toDouble() ?? 0,
            ).minorUnits;
        if (entryType == 'debt' || entryType == 'fee') {
          currentBalMinor += amountMinor;
        } else if (entryType == 'payment' || entryType == 'discount') {
          currentBalMinor -= amountMinor;
        } else if (entryType == 'reversal') {
          currentBalMinor += direction == 'debit' ? amountMinor : -amountMinor;
        }

        final currentBal = Money.fromMinorUnits(currentBalMinor).toDouble();
        final double owes = currentBal > 0 ? currentBal : 0.0;
        final double advance = currentBal < 0 ? currentBal.abs() : 0.0;

        await txn.update(
          'local_business_customers',
          {
            'current_balance': currentBal,
            'current_balance_minor': currentBalMinor,
            'amount_customer_owes': owes,
            'amount_customer_owes_minor': currentBalMinor > 0
                ? currentBalMinor
                : 0,
            'amount_business_owes_customer': advance,
            'amount_business_owes_customer_minor': currentBalMinor < 0
                ? -currentBalMinor
                : 0,
            'updated_at': DateTime.now().toIso8601String(),
          },
          where: 'id = ?',
          whereArgs: [custId],
        );
      }

      // 4. إضافة الأمر إلى طابور المزامنة
      await txn.insert('offline_mutations_queue', {
        'client_request_id': entry['client_request_id'],
        'command_type': commandType,
        'payload_json': jsonEncode(payload),
        'local_ref_id': entry['id'],
        'status': 'pending',
        'attempt_count': 0,
        'depends_on_client_request_id': effectiveDependency,
        'created_at': DateTime.now().toIso8601String(),
      }, conflictAlgorithm: ConflictAlgorithm.replace);

      if (dependentMutation != null) {
        await txn.insert('offline_mutations_queue', {
          'client_request_id': dependentMutation['client_request_id'],
          'command_type': dependentMutation['command_type'],
          'payload_json': jsonEncode(dependentMutation['payload']),
          'local_ref_id': dependentMutation['local_ref_id'],
          'status': 'pending',
          'attempt_count': 0,
          'depends_on_client_request_id': entry['client_request_id'],
          'created_at': DateTime.now().toIso8601String(),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      if (effectiveDependency != null) {
        final parent = await txn.query(
          'offline_mutations_queue',
          columns: ['status'],
          where: 'client_request_id=?',
          whereArgs: [effectiveDependency],
        );
        if (parent.isNotEmpty && parent.first['status'] == 'dead_letter') {
          await _blockMutationDescendants(txn, effectiveDependency);
        }
      }
    });
  }

  /// كتابة قيد قادم من السيرفر (Server-wins، append-only) مع حماية
  /// القيود التفاؤلية المعلقة (نفس client_request_id بحالة pending).
  ///
  /// The server row does not name the entry's document, so this device's copy
  /// is carried over. A caller writing many rows passes [localAttachments]
  /// from [_localAttachments] instead of having it read for every row.
  Future<void> upsertLedgerEntryFromServer(
    Map<String, dynamic> row, {
    DatabaseExecutor? executor,
    Map<String, String>? localAttachments,
  }) async {
    final db = executor ?? await database;
    final crid = row['client_request_id'] as String?;
    localAttachments ??= await _localAttachments(
      db,
      row['business_id'] as String?,
    );

    // A server row confirms acceptance even if the command response was lost.
    await db.insert('local_ledger_entries', {
      'id': row['id'],
      'business_id': row['business_id'],
      'business_customer_id': row['business_customer_id'],
      'customer_id': row['customer_id'],
      'entry_type': row['entry_type'],
      'direction': row['direction'],
      'amount': (row['amount'] as num?)?.toDouble() ?? 0.0,
      'amount_minor': Money.fromNum(
        (row['amount'] as num?)?.toDouble() ?? 0.0,
      ).minorUnits,
      'currency_code':
          (row['currency_code'] as String?)?.toUpperCase() ?? 'YER',
      'category': row['category'] ?? 'goods',
      'local_category_label': row['local_category_label'],
      'payment_method': row['payment_method'] ?? 'cash',
      'reference_number': row['reference_number'],
      'bank_or_agent_name': row['bank_or_agent_name'],
      'attachment_path':
          row['attachment_path'] ??
          row['attachment_url'] ??
          localAttachments[row['id']] ??
          localAttachments[crid],
      'description': row['description'] ?? '',
      'occurred_at': row['occurred_at'],
      'due_date': row['due_date'],
      'external_reference': row['external_reference'],
      'client_request_id': crid ?? 'srv-${row['id']}',
      'confirmation_status': row['confirmation_status'] ?? 'not_available',
      'dispute_status': row['dispute_status'] ?? 'none',
      'is_reversed': (row['is_reversed'] == true || row['is_reversed'] == 1)
          ? 1
          : 0,
      'sync_status': 'synced',
      'created_at': row['created_at'],
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// This device's copies of entry documents, by entry id and by request id:
  /// an entry whose acceptance was not confirmed yet still has a local id.
  Future<Map<String, String>> _localAttachments(
    DatabaseExecutor db,
    String? businessId,
  ) async {
    final rows = await db.query(
      'local_ledger_entries',
      columns: ['id', 'client_request_id', 'attachment_path'],
      where: 'business_id = ? AND attachment_path IS NOT NULL',
      whereArgs: [businessId],
    );
    return {
      for (final row in rows)
        for (final key in [row['id'], row['client_request_id']])
          if (key is String) key: row['attachment_path'] as String,
    };
  }

  Future<String?> getEntryAttachmentPath(String entryId) async {
    final db = await database;
    final rows = await db.query(
      'local_ledger_entries',
      columns: ['attachment_path'],
      where: 'id = ?',
      whereArgs: [entryId],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.single['attachment_path'] as String?;
  }

  /// Keeps a document downloaded from the server as this entry's local copy.
  Future<String> saveDownloadedAttachment({
    required String entryId,
    required Uint8List bytes,
    required String fileExtension,
  }) => saveDownloadedFile(
    bytes: bytes,
    fileExtension: fileExtension,
    link: (db, path) => db.update(
      'local_ledger_entries',
      {'attachment_path': path},
      where: 'id = ?',
      whereArgs: [entryId],
    ),
  );

  /// Stores a downloaded file with the attachments. [link] writes the path to
  /// the row that shows it; until then the sweep leaves the file alone.
  Future<String> saveDownloadedFile({
    required Uint8List bytes,
    required String fileExtension,
    required Future<void> Function(Database db, String path) link,
  }) async {
    final userId = _accountId;
    if (userId == null) throw StateError('لا يوجد حساب مفتوح.');
    final directory = await _attachmentsDirectory(userId);
    await directory.create(recursive: true);
    final target = join(directory.path, '${_uuid.v4()}$fileExtension');
    _attachmentsBeingSaved.add(target);
    try {
      await File(target).writeAsBytes(bytes, flush: true);
      await link(await database, target);
      return target;
    } catch (_) {
      final file = File(target);
      if (await file.exists()) await file.delete();
      rethrow;
    } finally {
      _attachmentsBeingSaved.remove(target);
    }
  }

  Future<void> markLedgerEntrySynced(String clientRequestId) async {
    final db = await database;
    await db.update(
      'local_ledger_entries',
      {'sync_status': 'synced'},
      where: 'client_request_id = ?',
      whereArgs: [clientRequestId],
    );
  }

  // ==================== النزاعات المحلية (Server-wins) ====================

  /// A decision still waiting to be sent stays on screen while the server
  /// goes on reporting the dispute as open.
  Future<void> upsertLocalDispute(Map<String, dynamic> dispute) async {
    final db = await database;
    await db.transaction((txn) async {
      if (_isOpenDispute(dispute['status'])) {
        final waiting = await txn.rawQuery(
          '''SELECT d.status,d.resolution_note FROM local_disputes d
          JOIN offline_mutations_queue q ON q.local_ref_id=d.id
            AND q.command_type=? AND (q.status != 'dead_letter'
              OR q.last_error_code='dependency_failed')
          WHERE d.id=?''',
          [disputeDecisionCommand, dispute['id']],
        );
        if (waiting.isNotEmpty) dispute = {...dispute, ...waiting.first};
      }
      await txn.insert(
        'local_disputes',
        dispute,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });
  }

  // ==================== تصحيح القيود (تعديل القيد وقرار الاعتراض) ====================
  //
  // Amending an entry and accepting a dispute both post a reversal of the
  // original and, unless it is only cancelled, a corrected entry. Both are
  // recorded here at once, as unsent entries that count toward the balance,
  // and one queued command sends them. The server posts its own entries; these
  // rows only stand in for them until it does.

  /// Request ids of the entries that stand in for a queued correction. The
  /// server knows an amendment's two ids, but gives a dispute decision's
  /// entries ids of its own.
  static List<String> _standInRequests(Map<String, Object?> command) {
    final request = command['client_request_id'] as String;
    switch (command['command_type']) {
      case amendEntryCommand:
        final reversal = _commandPayload(command)['p_reversal_request_id'];
        return [if (reversal is String) reversal, request];
      case disputeDecisionCommand:
        return ['$request:rev', '$request:fix'];
      default:
        return const [];
    }
  }

  /// Whether a queued correction reverses its entry. Turning a dispute down
  /// changes nothing in the ledger.
  static bool _reversesEntry(Map<String, Object?> command) =>
      command['command_type'] != disputeDecisionCommand ||
      _commandPayload(command)['p_resolution'] != 'rejected';

  static Map<String, dynamic> _commandPayload(Map<String, Object?> command) {
    try {
      return Map<String, dynamic>.from(
        jsonDecode(command['payload_json'] as String) as Map,
      );
    } catch (_) {
      return const {};
    }
  }

  /// The entry a queued correction acts on, or null when it is not here.
  Future<Map<String, Object?>?> _correctedEntry(
    DatabaseExecutor txn,
    Map<String, Object?> command,
  ) async {
    var entryId = command['local_ref_id'] as String?;
    if (command['command_type'] == disputeDecisionCommand) {
      final disputes = await txn.query(
        'local_disputes',
        columns: ['entry_id'],
        where: 'id=?',
        whereArgs: [entryId],
        limit: 1,
      );
      entryId = disputes.firstOrNull?['entry_id'] as String?;
    }
    if (entryId == null) return null;
    final entries = await txn.query(
      'local_ledger_entries',
      where: 'id=?',
      whereArgs: [entryId],
      limit: 1,
    );
    return entries.firstOrNull;
  }

  Future<Map<String, Object?>?> _queuedCommand(
    DatabaseExecutor txn,
    String clientRequestId,
  ) async => (await txn.query(
    'offline_mutations_queue',
    where: 'client_request_id=?',
    whereArgs: [clientRequestId],
    limit: 1,
  )).firstOrNull;

  /// Throws when an earlier amendment of [entryId] is still in the queue, sent
  /// or refused: a second correction of the same entry would undo or repeat it.
  Future<void> _assertNoQueuedAmendment(
    DatabaseExecutor txn,
    String entryId,
  ) async {
    final queued = await txn.query(
      'offline_mutations_queue',
      columns: ['status'],
      where: 'command_type=? AND local_ref_id=?',
      whereArgs: [amendEntryCommand, entryId],
      limit: 1,
    );
    if (queued.isEmpty) return;
    throw StateError(
      queued.single['status'] == 'dead_letter'
          ? 'لهذا القيد تعديل سابق رفضه الخادم. راجعه في «عمليات رفضها الخادم» أولًا.'
          : 'لهذا القيد تعديل محفوظ لم يُرسل بعد.',
    );
  }

  Future<int> _currencyBalanceMinor(
    DatabaseExecutor txn, {
    required String businessId,
    required String customerId,
    required String currency,
  }) async {
    final rows = await txn.query(
      'local_customer_currency_balances',
      where: 'business_customer_id=? AND currency_code=?',
      whereArgs: [customerId, currency],
      limit: 1,
    );
    if (rows.isNotEmpty) {
      return (rows.single['current_balance_minor'] as num?)?.toInt() ??
          Money.fromNum(rows.single['current_balance'] as num? ?? 0).minorUnits;
    }
    // The corrections below adjust this row, so it has to exist.
    await txn.insert('local_customer_currency_balances', {
      'id': 'bal-$customerId-$currency',
      'business_id': businessId,
      'business_customer_id': customerId,
      'currency_code': currency,
      'updated_at': DateTime.now().toIso8601String(),
    });
    return 0;
  }

  Future<bool> _allowsCreditBalance(
    DatabaseExecutor txn,
    String businessId,
  ) async {
    final rows = await txn.query(
      'local_sync_state',
      columns: ['value'],
      where: 'key=?',
      whereArgs: [overpaymentPolicyKey(businessId)],
      limit: 1,
    );
    return rows.firstOrNull?['value'] != '0';
  }

  /// The server's rules for posting the corrected entry, so a correction it
  /// would refuse is refused here before anything is saved. [balanceMinor] is
  /// the customer's balance once the original is reversed.
  Future<void> _assertCorrectedEntryAllowed(
    DatabaseExecutor txn, {
    required Map<String, Object?> original,
    required int originalMinor,
    required int amountMinor,
    required int balanceMinor,
    required bool allowsCredit,
  }) async {
    final customers = await txn.query(
      'local_business_customers',
      columns: ['credit_limit', 'is_archived'],
      where: 'id=?',
      whereArgs: [original['business_customer_id']],
      limit: 1,
    );
    if (customers.firstOrNull?['is_archived'] == 1) {
      throw StateError('العميل مؤرشف. استعده أولًا ثم صحّح القيد.');
    }
    switch (original['entry_type']) {
      case 'debt' || 'opening_balance':
        final limit = customers.firstOrNull?['credit_limit'] as num?;
        // Lowering a debt is allowed even while the customer stays above it.
        if (limit != null &&
            amountMinor > originalMinor &&
            balanceMinor + amountMinor > Money.fromNum(limit).minorUnits) {
          throw const FormatException(
            'رصيد العميل بعد التصحيح يتجاوز حده الائتماني. ارفع الحد من بيانات العميل ثم أعد المحاولة.',
          );
        }
      case 'payment':
        if (!allowsCredit && amountMinor > balanceMinor) {
          throw const FormatException(
            'التصحيح يجعل رصيد العميل دائنًا، وإعدادات المتجر لا تسمح بذلك.',
          );
        }
      case 'discount':
        if (balanceMinor <= 0 || amountMinor > balanceMinor) {
          throw const FormatException(
            'لا يمكن أن يتجاوز الخصم الرصيد المستحق على العميل.',
          );
        }
    }
  }

  /// Saves the entries that stand in for a correction of [original] and shows
  /// the original as corrected. [occurredAt] is when the server will date them.
  Future<void> _insertStandIns(
    Transaction txn, {
    required Map<String, Object?> original,
    required String reversalRequest,
    required String reversalId,
    required String reversalText,
    required String occurredAt,
    String? correctedRequest,
    String? correctedId,
    int? correctedMinor,
    String? correctedText,
  }) async {
    final now = DateTime.now().toUtc().toIso8601String();
    final direction = original['direction'] as String? ?? 'debit';
    final minor =
        (original['amount_minor'] as num?)?.toInt() ??
        Money.fromNum(original['amount'] as num).minorUnits;
    final unsent = <String, Object?>{
      'occurred_at': occurredAt,
      'confirmation_status': 'not_available',
      'dispute_status': 'none',
      'is_reversed': 0,
      'sync_status': 'pending_insert',
      'created_at': now,
    };
    final rows = <Map<String, Object?>>[
      {
        'id': reversalId,
        'business_id': original['business_id'],
        'business_customer_id': original['business_customer_id'],
        'customer_id': original['customer_id'],
        'entry_type': 'reversal',
        'direction': direction == 'debit' ? 'credit' : 'debit',
        'amount': original['amount'],
        'amount_minor': minor,
        'currency_code': original['currency_code'],
        'description': reversalText,
        'client_request_id': reversalRequest,
        ...unsent,
      },
      if (correctedMinor != null)
        {
          ...original,
          'id': correctedId,
          'amount': Money.fromMinorUnits(correctedMinor).toDouble(),
          'amount_minor': correctedMinor,
          'description': correctedText,
          'client_request_id': correctedRequest,
          // The photo belongs to the original entry, as on the server.
          'attachment_path': null,
          ...unsent,
        },
    ];
    for (final row in rows) {
      await txn.insert('local_ledger_entries', row);
      await _applyEntryToLocalBalances(txn, row, add: true);
    }
    await txn.update(
      'local_ledger_entries',
      {'is_reversed': 1},
      where: 'id=?',
      whereArgs: [original['id']],
    );
  }

  /// Queues a correction behind an unsent change of the same customer (a new
  /// credit limit, a restore), which it may depend on.
  Future<void> _queueCorrection(
    Transaction txn, {
    required String clientRequestId,
    required String commandType,
    required Map<String, dynamic> payload,
    required String refId,
    required String customerId,
  }) async {
    final parent = await _pendingCustomerCommand(txn, customerId);
    await txn.insert('offline_mutations_queue', {
      'client_request_id': clientRequestId,
      'command_type': commandType,
      'payload_json': jsonEncode(payload),
      'local_ref_id': refId,
      'status': 'pending',
      'attempt_count': 0,
      'depends_on_client_request_id': parent?['client_request_id'],
      'created_at': DateTime.now().toUtc().toIso8601String(),
    });
    if (parent?['status'] == 'dead_letter') {
      await _blockMutationDescendants(
        txn,
        parent!['client_request_id'] as String,
      );
    }
  }

  /// Amends a posted entry on this device: its reversal, the replacement with
  /// [localItems], the balance, the amendment record and the command that
  /// sends them are saved together or not at all.
  Future<void> saveEntryAmendmentOptimistic({
    required String entryId,
    required double amount,
    required String description,
    required String reason,
    required String requestId,
    required String reversalRequestId,
    required String expectedRequestId,
    List<Map<String, dynamic>>? rpcItems,
    List<Map<String, dynamic>>? localItems,
  }) async {
    final text = description.trim();
    final why = reason.trim();
    if (!amount.isFinite ||
        Money.fromNum(amount).minorUnits <= 0 ||
        text.length < 2 ||
        text.length > 500 ||
        why.length < 2 ||
        // The server posts the reason inside the reversal's description.
        why.length > maxAmendmentReason) {
      throw const FormatException(
        'تحقق من المبلغ (أكبر من صفر)، والبيان والسبب (حرفان على الأقل).',
      );
    }
    final minor = Money.fromNum(amount).minorUnits;
    final db = await database;
    await db.transaction((txn) async {
      final mapped = await txn.query(
        'local_id_map',
        columns: ['server_id'],
        where: 'local_id=?',
        whereArgs: [entryId],
        limit: 1,
      );
      final targetId = mapped.firstOrNull?['server_id'] as String? ?? entryId;
      final original = (await txn.query(
        'local_ledger_entries',
        where: 'id=?',
        whereArgs: [targetId],
        limit: 1,
      )).firstOrNull;
      if (original == null) {
        throw StateError('القيد الأصلي غير موجود على هذا الجهاز. حدّث الحساب.');
      }
      await _assertNoQueuedAmendment(txn, targetId);
      if (original['sync_status'] != 'synced' ||
          // A corrected amount from a dispute decision: the server knows it
          // under a request id that only the next download brings.
          (original['client_request_id'] as String).endsWith(':fix')) {
        throw StateError('انتظر مزامنة القيد الأصلي قبل تعديله.');
      }
      if (original['is_reversed'] == 1) {
        throw StateError(
          'تغيّر القيد أو صُحّح سابقًا. حدّث الحساب ثم أعد المحاولة.',
        );
      }
      if (original['dispute_status'] == 'open') {
        throw StateError(
          'على هذا القيد اعتراض مفتوح. احسم الاعتراض أولًا ثم عدّل القيد.',
        );
      }
      final type = original['entry_type'] as String;
      if (!const {
        'debt',
        'payment',
        'discount',
        'opening_balance',
      }.contains(type)) {
        throw StateError('لا يمكن تعديل هذا النوع من القيود.');
      }
      final businessId = original['business_id'] as String;
      final customerId = original['business_customer_id'] as String;
      final isDebit = original['direction'] != 'credit';
      final originalMinor =
          (original['amount_minor'] as num?)?.toInt() ??
          Money.fromNum(original['amount'] as num).minorUnits;
      final reversed =
          await _currencyBalanceMinor(
            txn,
            businessId: businessId,
            customerId: customerId,
            currency: original['currency_code'] as String,
          ) -
          (isDebit ? originalMinor : -originalMinor);
      final allowsCredit = await _allowsCreditBalance(txn, businessId);
      await _assertCorrectedEntryAllowed(
        txn,
        original: original,
        originalMinor: originalMinor,
        amountMinor: minor,
        balanceMinor: reversed,
        allowsCredit: allowsCredit,
      );
      if (!allowsCredit && reversed + (isDebit ? minor : -minor) < 0) {
        throw const FormatException(
          'التعديل سيجعل رصيد العميل دائنًا، وإعدادات المتجر لا تسمح بذلك.',
        );
      }

      final replacementId = 'entry-$requestId';
      await _insertStandIns(
        txn,
        original: original,
        reversalRequest: reversalRequestId,
        reversalId: 'entry-$reversalRequestId',
        reversalText: 'تصحيح: $why',
        occurredAt: original['occurred_at'] as String,
        correctedRequest: requestId,
        correctedId: replacementId,
        correctedMinor: minor,
        correctedText: text,
      );
      // Without a list the server keeps a debt's items only while its amount
      // stays the same.
      final items =
          localItems ??
          (rpcItems == null && type == 'debt' && minor == originalMinor
              ? await txn.query(
                  'local_ledger_entry_items',
                  where: 'entry_id=?',
                  whereArgs: [targetId],
                  orderBy: 'line_no',
                )
              : const <Map<String, dynamic>>[]);
      for (final (index, item) in items.indexed) {
        await txn.insert('local_ledger_entry_items', {
          ...item,
          'entry_id': replacementId,
          'line_no': item['line_no'] ?? index + 1,
        });
      }
      await txn.insert('local_ledger_entry_amendments', {
        'id': requestId,
        'business_id': businessId,
        'original_entry_id': targetId,
        'reversal_entry_id': 'entry-$reversalRequestId',
        'replacement_entry_id': replacementId,
        'before_json': jsonEncode({
          'amount': original['amount'],
          'description': original['description'],
        }),
        'after_json': jsonEncode({'amount': amount, 'description': text}),
        'reason': why,
        'created_at': DateTime.now().toUtc().toIso8601String(),
        'sync_status': 'pending',
      });
      await _queueCorrection(
        txn,
        clientRequestId: requestId,
        commandType: amendEntryCommand,
        payload: {
          'p_entry_id': targetId,
          'p_amount': amount,
          'p_description': text,
          'p_request_id': requestId,
          'p_reversal_request_id': reversalRequestId,
          'p_reason': why,
          'p_expected_request_id': expectedRequestId,
          'p_items': ?rpcItems,
        },
        refId: targetId,
        customerId: customerId,
      );
    });
  }

  /// Decides a dispute on this device: the correction it leads to, the
  /// balance, the dispute's state and the command are saved together.
  Future<void> saveDisputeDecisionOptimistic({
    required String disputeId,
    required String resolution,
    required String note,
    required String clientRequestId,
    double? correctedAmount,
  }) async {
    final why = note.trim();
    final db = await database;
    await db.transaction((txn) async {
      final dispute = (await txn.query(
        'local_disputes',
        where: 'id=?',
        whereArgs: [disputeId],
        limit: 1,
      )).firstOrNull;
      final queued = await txn.query(
        'offline_mutations_queue',
        columns: ['id'],
        where: 'command_type=? AND local_ref_id=?',
        whereArgs: [disputeDecisionCommand, disputeId],
        limit: 1,
      );
      if (queued.isNotEmpty) {
        throw StateError(
          'يوجد قرار محفوظ لهذا الاعتراض. راجع نتيجة إرساله أولًا.',
        );
      }
      if (dispute == null || !_isOpenDispute(dispute['status'])) {
        throw StateError('هذا الاعتراض غير متاح للمعالجة. حدّث بيانات الحساب.');
      }
      final original = (await txn.query(
        'local_ledger_entries',
        where: 'id=?',
        whereArgs: [dispute['entry_id']],
        limit: 1,
      )).firstOrNull;
      final minor = original == null
          ? 0
          : (original['amount_minor'] as num?)?.toInt() ??
                Money.fromNum(original['amount'] as num).minorUnits;
      final correctedMinor = correctedAmount != null && correctedAmount.isFinite
          ? Money.fromNum(correctedAmount).minorUnits
          : null;
      final partial = resolution == 'partially_accepted';
      if (partial &&
          (correctedMinor == null ||
              correctedMinor <= 0 ||
              correctedMinor >= minor)) {
        throw const FormatException(
          'المبلغ المصحح يجب أن يكون أكبر من صفر وأقل من مبلغ العملية.',
        );
      }
      if (!partial && correctedAmount != null) {
        throw const FormatException(
          'إدخال مبلغ جديد متاح عند اختيار تصحيح المبلغ فقط.',
        );
      }
      if (resolution != 'rejected') {
        if (original == null) {
          throw StateError(
            'القيد المعترض عليه غير موجود على هذا الجهاز. حدّث الحساب.',
          );
        }
        if (original['is_reversed'] == 1) {
          throw StateError('صُحّح هذا القيد سابقًا. حدّث بيانات الحساب.');
        }
        final businessId = original['business_id'] as String;
        final isDebit = original['direction'] != 'credit';
        final reversed =
            await _currencyBalanceMinor(
              txn,
              businessId: businessId,
              customerId: original['business_customer_id'] as String,
              currency: original['currency_code'] as String,
            ) -
            (isDebit ? minor : -minor);
        final allowsCredit = await _allowsCreditBalance(txn, businessId);
        // Checked by the server before the corrected amount is posted.
        if (isDebit && !allowsCredit && reversed < 0) {
          throw const FormatException(
            'إلغاء العملية يجعل رصيد العميل دائنًا، وإعدادات المتجر لا تسمح بذلك.',
          );
        }
        if (partial) {
          await _assertCorrectedEntryAllowed(
            txn,
            original: original,
            originalMinor: minor,
            amountMinor: correctedMinor!,
            balanceMinor: reversed,
            allowsCredit: allowsCredit,
          );
        }
        final text = 'تصحيح بسبب اعتراض: $why';
        await _insertStandIns(
          txn,
          original: original,
          reversalRequest: '$clientRequestId:rev',
          reversalId: 'entry-$clientRequestId-rev',
          reversalText: text.length > 500 ? text.substring(0, 500) : text,
          occurredAt: DateTime.now().toUtc().toIso8601String(),
          correctedRequest: '$clientRequestId:fix',
          correctedId: 'entry-$clientRequestId-fix',
          correctedMinor: partial ? correctedMinor : null,
          correctedText: correctedEntryDescription,
        );
      }
      await txn.update(
        'local_ledger_entries',
        {'dispute_status': 'resolved'},
        where: 'id=?',
        whereArgs: [dispute['entry_id']],
      );
      await txn.update(
        'local_disputes',
        {'status': resolution, 'resolution_note': why},
        where: 'id=?',
        whereArgs: [disputeId],
      );
      await _queueCorrection(
        txn,
        clientRequestId: clientRequestId,
        commandType: disputeDecisionCommand,
        payload: {
          'p_dispute_id': disputeId,
          'p_resolution': resolution,
          'p_resolution_note': why,
          'p_corrected_amount': correctedAmount,
          'p_client_request_id': clientRequestId,
        },
        refId: disputeId,
        customerId: original?['business_customer_id'] as String? ?? '',
      );
    });
  }

  static bool _isOpenDispute(Object? status) => const {
    null,
    'open',
    'awaiting_merchant',
    'awaiting_customer',
    'escalated',
  }.contains(status);

  /// The server posted an amendment: its two entries take their server ids.
  Future<void> completeEntryAmendment({
    required String clientRequestId,
    required String reversalRequestId,
    required String replacementServerId,
    required String reversalServerId,
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      await _reconcileEntryId(
        txn,
        'entry-$reversalRequestId',
        reversalServerId,
      );
      await _reconcileEntryId(
        txn,
        'entry-$clientRequestId',
        replacementServerId,
      );
      await txn.update(
        'local_ledger_entry_amendments',
        {
          'reversal_entry_id': reversalServerId,
          'replacement_entry_id': replacementServerId,
          'sync_status': 'synced',
        },
        where: 'id=?',
        whereArgs: [clientRequestId],
      );
      await txn.delete(
        'offline_mutations_queue',
        where: 'client_request_id=?',
        whereArgs: [clientRequestId],
      );
    });
  }

  /// The server applied a dispute decision and named the last entry it
  /// posted. After an amount correction the reversal's id is not known, so its
  /// stand-in stays until the next download brings the reversal itself.
  Future<void> completeDisputeDecision({
    required String clientRequestId,
    required String resolution,
    String? serverEntryId,
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      if (serverEntryId != null) {
        await _reconcileEntryId(
          txn,
          'entry-$clientRequestId-'
          '${resolution == 'partially_accepted' ? 'fix' : 'rev'}',
          serverEntryId,
        );
      }
      await txn.update(
        'local_ledger_entries',
        {'sync_status': 'synced'},
        where: 'client_request_id=?',
        whereArgs: ['$clientRequestId:rev'],
      );
      await txn.delete(
        'offline_mutations_queue',
        where: 'client_request_id=?',
        whereArgs: [clientRequestId],
      );
    });
  }

  /// Takes a correction's stand-ins out of the balance and off this device.
  /// Entries the server already sent under the same ids are left alone.
  Future<void> _removeStandIns(
    Transaction txn,
    Map<String, Object?> command,
  ) async {
    for (final request in _standInRequests(command)) {
      final row = (await txn.query(
        'local_ledger_entries',
        where: "client_request_id=? AND sync_status != 'synced'",
        whereArgs: [request],
        limit: 1,
      )).firstOrNull;
      if (row == null) continue;
      if (_countsTowardLocalBalance(row['sync_status'] as String?)) {
        await _applyEntryToLocalBalances(txn, row, add: false);
      }
      await txn.delete(
        'local_ledger_entry_items',
        where: 'entry_id=?',
        whereArgs: [row['id']],
      );
      await txn.delete(
        'local_ledger_entries',
        where: 'id=?',
        whereArgs: [row['id']],
      );
    }
  }

  /// Withdraws a correction that was never sent, or that the server refused.
  Future<void> _dropCorrection(
    Transaction txn,
    Map<String, Object?> command,
  ) async {
    await _removeStandIns(txn, command);
    await txn.delete(
      'local_ledger_entry_amendments',
      where: "id=? AND sync_status != 'synced'",
      whereArgs: [command['client_request_id']],
    );
  }

  /// The server refused a correction: its entries stop counting, and the
  /// original stands again unless something else corrected it meanwhile.
  Future<void> _rejectCorrection(
    Transaction txn,
    Map<String, Object?> command,
    String error,
  ) async {
    for (final request in _standInRequests(command)) {
      final row = (await txn.query(
        'local_ledger_entries',
        where: "client_request_id=? AND sync_status != 'synced'",
        whereArgs: [request],
        limit: 1,
      )).firstOrNull;
      if (row == null) continue;
      if (_countsTowardLocalBalance(row['sync_status'] as String?)) {
        await _applyEntryToLocalBalances(txn, row, add: false);
      }
      await txn.update(
        'local_ledger_entries',
        {'sync_status': 'dead_letter'},
        where: 'id=?',
        whereArgs: [row['id']],
      );
    }
    await txn.update(
      'local_ledger_entry_amendments',
      {'sync_status': 'dead_letter'},
      where: "id=? AND sync_status != 'synced'",
      whereArgs: [command['client_request_id']],
    );
    final original = await _correctedEntry(txn, command);
    final isDecision = command['command_type'] == disputeDecisionCommand;
    final decidedElsewhere = error.contains('already resolved');
    final correctedElsewhere =
        decidedElsewhere ||
        error.contains('already corrected') ||
        error.contains('already reversed');
    final flags = {
      if (_reversesEntry(command) && !correctedElsewhere) 'is_reversed': 0,
      if (isDecision && !decidedElsewhere) 'dispute_status': 'open',
    };
    if (original != null) {
      if (flags.isNotEmpty) {
        await txn.update(
          'local_ledger_entries',
          flags,
          where: 'id=?',
          whereArgs: [original['id']],
        );
      }
      // What changed on the server may have been downloaded before the refusal
      // and hidden behind this correction, so read the store afresh.
      await txn.delete(
        'local_sync_state',
        where: 'key=?',
        whereArgs: ['snapshot:${original['business_id']}'],
      );
    }
    if (isDecision && !decidedElsewhere) {
      await txn.update(
        'local_disputes',
        {'status': 'awaiting_merchant', 'resolution_note': null},
        where: 'id=?',
        whereArgs: [command['local_ref_id']],
      );
    }
  }

  /// Applies a refused correction again before it is sent once more.
  Future<void> _reapplyCorrection(
    Transaction txn,
    Map<String, Object?> command,
  ) async {
    final original = await _correctedEntry(txn, command);
    final isDecision = command['command_type'] == disputeDecisionCommand;
    if (_reversesEntry(command) && original?['is_reversed'] == 1) {
      throw StateError(
        'صُحّح القيد الأصلي بطريقة أخرى، فلا يمكن تكرار هذه العملية. احذفها من هنا.',
      );
    }
    final payload = _commandPayload(command);
    if (isDecision) {
      final dispute = (await txn.query(
        'local_disputes',
        columns: ['status'],
        where: 'id=?',
        whereArgs: [command['local_ref_id']],
        limit: 1,
      )).firstOrNull;
      if (dispute != null && !_isOpenDispute(dispute['status'])) {
        throw StateError(
          'حُسم هذا الاعتراض بقرار آخر. احذف هذا القرار من هنا.',
        );
      }
      await txn.update(
        'local_disputes',
        {
          'status': payload['p_resolution'],
          'resolution_note': payload['p_resolution_note'],
        },
        where: 'id=?',
        whereArgs: [command['local_ref_id']],
      );
    }
    var standIns = 0;
    for (final request in _standInRequests(command)) {
      final row = (await txn.query(
        'local_ledger_entries',
        where: "client_request_id=? AND sync_status='dead_letter'",
        whereArgs: [request],
        limit: 1,
      )).firstOrNull;
      if (row == null) continue;
      standIns++;
      await _applyEntryToLocalBalances(txn, row, add: true);
      await txn.update(
        'local_ledger_entries',
        {'sync_status': 'pending_insert'},
        where: 'id=?',
        whereArgs: [row['id']],
      );
    }
    await txn.update(
      'local_ledger_entry_amendments',
      {'sync_status': 'pending'},
      where: "id=? AND sync_status='dead_letter'",
      whereArgs: [command['client_request_id']],
    );
    if (original != null && (standIns > 0 || isDecision)) {
      await txn.update(
        'local_ledger_entries',
        {
          if (standIns > 0) 'is_reversed': 1,
          if (isDecision) 'dispute_status': 'resolved',
        },
        where: 'id=?',
        whereArgs: [original['id']],
      );
    }
  }

  /// Brings queued corrections in line with the entries the server just sent,
  /// before any balance is worked out. [reversed] holds what it says about
  /// each of them.
  ///
  /// An original it shows as reversed was corrected there: usually by this
  /// very command, whose answer was lost, so the server's entries are in this
  /// download and the stand-ins must not be counted as well. One it still
  /// shows as standing goes back to being shown as corrected here.
  Future<void> _settleQueuedCorrections(
    Transaction txn,
    String businessId,
    Map<String, bool> reversed,
  ) async {
    // A confirmed decision's reversal: this download has the real one.
    await txn.delete(
      'local_ledger_entries',
      where:
          "business_id=? AND sync_status='synced' AND id LIKE 'entry-%' "
          "AND client_request_id LIKE '%:rev'",
      whereArgs: [businessId],
    );
    final commands = await txn.query(
      'offline_mutations_queue',
      where:
          'command_type IN (?,?,?) AND '
          "(status != 'dead_letter' OR last_error_code='dependency_failed')",
      whereArgs: [
        amendEntryCommand,
        disputeDecisionCommand,
        'reverse_ledger_entry',
      ],
      orderBy: 'id',
    );
    for (final command in commands) {
      final isReversal = command['command_type'] == 'reverse_ledger_entry';
      final originalId = isReversal
          ? _commandPayload(command)['p_entry_id'] as String?
          : (await _correctedEntry(txn, command))?['id'] as String?;
      final onServer = reversed[originalId];
      if (originalId == null || onServer == null) continue;
      if (onServer) {
        await _removeStandIns(txn, command);
        continue;
      }
      final isDecision = command['command_type'] == disputeDecisionCommand;
      final standIns = isReversal
          ? [command['client_request_id']]
          : _standInRequests(command);
      final waiting = Sqflite.firstIntValue(
        await txn.rawQuery(
          'SELECT COUNT(*) FROM local_ledger_entries WHERE client_request_id '
          "IN (${List.filled(standIns.length, '?').join(',')}) "
          "AND sync_status != 'synced'",
          standIns,
        ),
      );
      if (waiting == 0 && !isDecision) continue;
      await txn.update(
        'local_ledger_entries',
        {
          if (waiting != 0) 'is_reversed': 1,
          if (isDecision) 'dispute_status': 'resolved',
        },
        where: 'id=?',
        whereArgs: [originalId],
      );
    }
  }

  /// Amendments saved on this device that [entryId] was the original or the
  /// replacement of, oldest first.
  Future<List<Map<String, dynamic>>> getLocalEntryAmendments(
    String entryId,
  ) async {
    final db = await database;
    final ids = {entryId, ?await getServerId(entryId)}.toList();
    final marks = List.filled(ids.length, '?').join(',');
    return db.query(
      'local_ledger_entry_amendments',
      where:
          'original_entry_id IN ($marks) OR replacement_entry_id IN ($marks)',
      whereArgs: [...ids, ...ids],
      orderBy: 'created_at',
    );
  }

  /// Keeps amendments read from the server, so an entry's history also opens
  /// without internet.
  Future<void> saveEntryAmendments(List<Map<String, dynamic>> rows) async {
    if (rows.isEmpty) return;
    final db = await database;
    final batch = db.batch();
    for (final row in rows) {
      batch.insert(
        'local_ledger_entry_amendments',
        {
          'id': row['id'],
          'business_id': row['business_id'],
          'original_entry_id': row['original_entry_id'],
          'reversal_entry_id': row['reversal_entry_id'],
          'replacement_entry_id': row['replacement_entry_id'],
          'before_json': jsonEncode(row['before_data'] ?? const {}),
          'after_json': jsonEncode(row['after_data'] ?? const {}),
          'reason': row['reason'] ?? '',
          'created_at': row['created_at'],
          'sync_status': 'synced',
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
  }

  // ==================== إدارة طابور المزامنة (Offline Queue) ====================

  /// إدراج أمر عام في الطابور (يستخدمه مزوّد الواجهة لأوامر مثل
  /// تأكيد قيد / فتح نزاع / إضافة عميل عبر customer-directory).
  Future<String> enqueueMutation({
    required String commandType,
    required Map<String, dynamic> payload,
    String? clientRequestId,
    String? localRefId,
    String? dependsOnClientRequestId,
  }) async {
    final db = await database;
    final crid = clientRequestId ?? _uuid.v4();
    await db.insert('offline_mutations_queue', {
      'client_request_id': crid,
      'command_type': commandType,
      'payload_json': jsonEncode(payload),
      'local_ref_id': localRefId,
      'status': 'pending',
      'attempt_count': 0,
      'depends_on_client_request_id': dependsOnClientRequestId,
      'created_at': DateTime.now().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    return crid;
  }

  /// كل عناصر الطابور بالترتيب (للتوافق القديم — المحرك يستخدم getDueMutations).
  Future<List<Map<String, dynamic>>> getPendingMutations() async {
    final db = await database;
    return await db.query('offline_mutations_queue', orderBy: 'id ASC');
  }

  /// العناصر المستحقة للإرسال الآن: pending أو failed انقضت مهلة backoff لها.
  /// مع [includeWaiting] تُضم أيضًا عناصر failed التي لم تنقضِ مهلتها.
  Future<List<Map<String, dynamic>>> getDueMutations(
    DateTime now, {
    bool includeWaiting = false,
  }) async {
    final db = await database;
    if (includeWaiting) {
      return db.query(
        'offline_mutations_queue',
        where: "status IN ('pending', 'failed')",
        orderBy: 'id ASC',
      );
    }
    return await db.query(
      'offline_mutations_queue',
      where:
          "status = 'pending' "
          "OR (status = 'failed' AND (next_retry_at IS NULL OR next_retry_at <= ?))",
      whereArgs: [now.toIso8601String()],
      orderBy: 'id ASC',
    );
  }

  /// استرجاع العناصر العالقة في syncing بعد إغلاق مفاجئ للتطبيق.
  Future<void> recoverStuckSyncingMutations() async {
    final db = await database;
    await db.update('offline_mutations_queue', {
      'status': 'pending',
    }, where: "status = 'syncing'");
  }

  /// Recover only the two confirmed deployment defects, once per request.
  /// Request IDs and payloads stay unchanged; authorization failures from
  /// business rules or other financial commands are never retried here.
  Future<int> recoverDeploymentContractFailures() async {
    final db = await database;
    var recovered = 0;
    await db.transaction((txn) async {
      final rows = await txn.rawQuery('''
        SELECT q.* FROM offline_mutations_queue q
        WHERE q.status='dead_letter' AND (
          (q.command_type='add_dispute_message' AND q.last_error_code='PGRST202') OR
          (q.command_type='update_business_profile' AND q.last_error_code='42501'
            AND q.last_error LIKE '%permission denied for table businesses%'))
        AND NOT EXISTS (SELECT 1 FROM local_sync_state s
          WHERE s.key='contract-repair-20261022:'||q.client_request_id)
      ''');
      for (final row in rows) {
        final id = row['client_request_id'] as String;
        await txn.update(
          'offline_mutations_queue',
          {
            'status': 'pending',
            'attempt_count': 0,
            'last_error': null,
            'last_error_code': null,
            'next_retry_at': null,
          },
          where: 'client_request_id=?',
          whereArgs: [id],
        );
        await txn.update(
          'local_dispute_messages',
          {'sync_status': 'pending'},
          where: 'client_request_id=?',
          whereArgs: [id],
        );
        await txn.insert('local_sync_state', {
          'key': 'contract-repair-20261022:$id',
          'value': '1',
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
        recovered++;
      }
    });
    return recovered;
  }

  /// Claims a due command for dispatch. Returns false when the command is no
  /// longer due (for example the merchant cancelled it a moment ago); the
  /// caller must then not send it.
  Future<bool> markMutationSyncing(String clientRequestId) async {
    final db = await database;
    final claimed = await db.rawUpdate(
      "UPDATE offline_mutations_queue SET status = 'syncing', "
      'dispatched_at = COALESCE(dispatched_at, ?) '
      "WHERE client_request_id = ? AND status IN ('pending', 'failed')",
      [DateTime.now().toIso8601String(), clientRequestId],
    );
    return claimed > 0;
  }

  /// Client request ids of ledger entries that were saved on this device and
  /// have not been handed to the network yet, so they can still be cancelled.
  Future<Set<String>> getCancellableEntryRequestIds(
    String businessCustomerId,
  ) async {
    final db = await database;
    final rows = await db.rawQuery(
      '''SELECT q.client_request_id FROM offline_mutations_queue q
      JOIN local_ledger_entries e ON e.client_request_id = q.client_request_id
      WHERE e.business_customer_id = ? AND e.sync_status != 'synced'
        AND q.status = 'pending' AND q.dispatched_at IS NULL''',
      [businessCustomerId],
    );
    return rows.map((row) => row['client_request_id'] as String).toSet();
  }

  /// Cancels a ledger entry (or a queued reversal) that never left this
  /// device. The check and the withdrawal run in one transaction against the
  /// same row the sync engine claims, so a command is either cancelled or
  /// sent, never both. Returns the local attachment files to delete.
  Future<List<String>> cancelUnsentLedgerEntry(String clientRequestId) async {
    final db = await database;
    final attachments = <String>[];
    await db.transaction((txn) async {
      final rows = await txn.query(
        'offline_mutations_queue',
        where: 'client_request_id = ?',
        whereArgs: [clientRequestId],
        limit: 1,
      );
      if (rows.isEmpty) {
        throw StateError('تمت مزامنة هذا القيد؛ استخدم «عكس القيد» لتصحيحه.');
      }
      final mutation = rows.single;
      if (!isFinancialSyncCommand(mutation['command_type'] as String? ?? '')) {
        throw StateError('هذه العملية ليست قيدًا ماليًا.');
      }
      final requests = [
        ...await _mutationDescendants(txn, clientRequestId),
        clientRequestId,
      ];
      final placeholders = List.filled(requests.length, '?').join(',');
      final sent = Sqflite.firstIntValue(
        await txn.rawQuery(
          'SELECT COUNT(*) FROM offline_mutations_queue '
          'WHERE client_request_id IN ($placeholders) '
          "AND (dispatched_at IS NOT NULL OR status = 'syncing')",
          requests,
        ),
      );
      if (mutation['status'] != 'pending' || (sent ?? 0) > 0) {
        throw StateError(
          'بدأ إرسال هذا القيد إلى الخادم ولا يمكن إلغاؤه الآن. '
          'انتظر اكتمال المزامنة ثم استخدم «عكس القيد».',
        );
      }
      // Children first, so a cancelled parent never leaves an orphan behind.
      for (final request in requests) {
        final queued = await txn.query(
          'offline_mutations_queue',
          where: 'client_request_id = ?',
          whereArgs: [request],
          limit: 1,
        );
        if (queued.isNotEmpty &&
            queued.single['command_type'] == 'upload_attachment') {
          try {
            final payload =
                jsonDecode(queued.single['payload_json'] as String) as Map;
            final path = payload['localPath'] as String?;
            if (path != null) attachments.add(path);
          } catch (_) {}
        }
        if (queued.isNotEmpty &&
            queued.single['command_type'] == amendEntryCommand) {
          await _dropCorrection(txn, queued.single);
          await txn.update(
            'local_ledger_entries',
            {'is_reversed': 0},
            where: 'id = ?',
            whereArgs: [queued.single['local_ref_id']],
          );
        }
        await txn.rawDelete(
          'DELETE FROM local_ledger_entry_items WHERE entry_id IN ('
          'SELECT id FROM local_ledger_entries WHERE client_request_id = ?)',
          [request],
        );
        await _withdrawOptimisticLedgerEntry(txn, request);
        await txn.delete(
          'local_dispute_messages',
          where: "client_request_id = ? AND sync_status != 'synced'",
          whereArgs: [request],
        );
        await txn.delete(
          'offline_mutations_queue',
          where: 'client_request_id = ?',
          whereArgs: [request],
        );
      }
    });
    return attachments;
  }

  // ==================== مرفقات القيود غير المرفوعة ====================

  static const String _attachmentsDirName = 'muthbat_attachments';

  /// Files copied but whose entry is not committed yet; the sweep skips them.
  final Set<String> _attachmentsBeingSaved = {};

  /// Scoped like the account database, so two environments on one install
  /// never sweep or delete each other's files.
  Future<Directory> _attachmentsDirectory(String userId) async => Directory(
    join(
      await _factory.getDatabasesPath(),
      _attachmentsDirName,
      _environmentNamespace,
      userId,
    ),
  );

  /// Copies a picked file into this account's private storage. The picker
  /// hands out a path in the OS cache, which the system may purge long before
  /// a queued upload runs; the copy lives until the upload is confirmed.
  Future<String> persistAttachment(String sourcePath) async {
    final userId = _accountId;
    if (userId == null) throw StateError('لا يوجد حساب مفتوح.');
    final source = File(sourcePath);
    if (!await source.exists()) {
      throw const FileSystemException('attachment_file_missing');
    }
    final directory = await _attachmentsDirectory(userId);
    await directory.create(recursive: true);
    final target = join(
      directory.path,
      '${_uuid.v4()}${extension(sourcePath).toLowerCase()}',
    );
    _attachmentsBeingSaved.add(target);
    try {
      await source.copy(target);
    } catch (_) {
      _attachmentsBeingSaved.remove(target);
      rethrow;
    }
    return target;
  }

  /// Ends the sweep protection of [persistAttachment] once the entry that
  /// refers to the file is committed. When [saved] is false the copy is
  /// removed, because nothing will ever refer to it.
  Future<void> finishAttachmentSave(String path, {required bool saved}) async {
    try {
      if (!saved) await deleteStoredAttachment(path);
    } finally {
      _attachmentsBeingSaved.remove(path);
    }
  }

  /// Deletes a file only when it is one of this account's stored attachments.
  Future<void> deleteStoredAttachment(String path) async {
    final userId = _accountId;
    if (userId == null) return;
    final directory = await _attachmentsDirectory(userId);
    if (!isWithin(directory.path, path)) return;
    final file = File(path);
    if (await file.exists()) await file.delete();
  }

  /// Removes stored attachments that no queued upload and no local entry
  /// refers to any more (uploaded and replaced by the server copy).
  Future<int> pruneOrphanAttachments() async {
    final userId = _accountId;
    if (userId == null) return 0;
    final directory = await _attachmentsDirectory(userId);
    if (!await directory.exists()) return 0;
    final db = await database;
    // The customer's outbox is created on first use, so it may not exist yet.
    final hasOutbox = (await db.rawQuery(
      "SELECT 1 FROM sqlite_master WHERE type='table' AND name='customer_outbox'",
    )).isNotEmpty;
    // Neither may the store's cash table, or its columns for photos.
    final cashColumns = [
      for (final column in await db.rawQuery(
        'PRAGMA table_info(${StoreCashRepository.table})',
      ))
        if (const {
          'receipt_path',
          'receipt_server_path',
        }.contains(column['name']))
          column['name'],
    ];
    var removed = 0;
    await for (final item in directory.list()) {
      if (item is! File || _attachmentsBeingSaved.contains(item.path)) continue;
      final name = basename(item.path);
      final queued = Sqflite.firstIntValue(
        await db.rawQuery(
          'SELECT COUNT(*) FROM offline_mutations_queue '
          "WHERE command_type = 'upload_attachment' AND instr(payload_json, ?) > 0",
          [name],
        ),
      );
      final shown = Sqflite.firstIntValue(
        await db.rawQuery(
          'SELECT COUNT(*) FROM local_ledger_entries '
          'WHERE attachment_path IS NOT NULL AND instr(attachment_path, ?) > 0',
          [name],
        ),
      );
      if ((queued ?? 0) > 0 || (shown ?? 0) > 0) continue;
      if (hasOutbox &&
          (await db.rawQuery(
            'SELECT 1 FROM customer_outbox WHERE instr(payload, ?) > 0 LIMIT 1',
            [name],
          )).isNotEmpty) {
        continue;
      }
      if (cashColumns.isNotEmpty &&
          (await db.rawQuery(
            'SELECT 1 FROM ${StoreCashRepository.table} WHERE '
            '${cashColumns.map((c) => 'instr($c, ?) > 0').join(' OR ')} '
            'LIMIT 1',
            [for (final _ in cashColumns) name],
          )).isNotEmpty) {
        continue;
      }
      if (_accountId != userId) return removed;
      if (_attachmentsBeingSaved.contains(item.path)) continue;
      await item.delete();
      removed++;
    }
    return removed;
  }

  /// What the server will compare a new entry against: the customer's credit
  /// limit and the balance in [currencyCode], including unsynced entries.
  Future<({int balanceMinor, int? creditLimitMinor})> getEntryLimitSnapshot(
    String businessCustomerId,
    String currencyCode,
  ) async {
    final db = await database;
    businessCustomerId = await _currentCustomerId(db, businessCustomerId);
    final balances = await db.query(
      'local_customer_currency_balances',
      columns: ['current_balance', 'current_balance_minor'],
      where: 'business_customer_id = ? AND currency_code = ?',
      whereArgs: [businessCustomerId, currencyCode],
      limit: 1,
    );
    var balanceMinor = 0;
    if (balances.isNotEmpty) {
      final row = balances.single;
      balanceMinor =
          (row['current_balance_minor'] as num?)?.toInt() ??
          Money.fromNum((row['current_balance'] as num?) ?? 0).minorUnits;
    }
    final customers = await db.query(
      'local_business_customers',
      columns: ['credit_limit'],
      where: 'id = ?',
      whereArgs: [businessCustomerId],
      limit: 1,
    );
    final limit = customers.isEmpty
        ? null
        : customers.single['credit_limit'] as num?;
    return (
      balanceMinor: balanceMinor,
      creditLimitMinor: limit == null ? null : Money.fromNum(limit).minorUnits,
    );
  }

  /// Creation time of the oldest command that has not reached the server.
  Future<DateTime?> getOldestUnsyncedMutationAt() async {
    final db = await database;
    final rows = await db.rawQuery(
      'SELECT MIN(created_at) AS oldest FROM offline_mutations_queue '
      "WHERE status IN ('pending', 'syncing', 'failed')",
    );
    final raw = rows.isEmpty ? null : rows.single['oldest'] as String?;
    return raw == null ? null : DateTime.tryParse(raw);
  }

  Future<void> markMutationFailed(
    String clientRequestId, {
    required int attemptCount,
    required String error,
    String? errorCode,
    required DateTime nextRetryAt,
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.update(
        'offline_mutations_queue',
        {
          'status': 'failed',
          'attempt_count': attemptCount,
          'last_error': error,
          'last_error_code': errorCode,
          'next_retry_at': nextRetryAt.toIso8601String(),
        },
        where: 'client_request_id = ?',
        whereArgs: [clientRequestId],
      );
      await txn.update(
        'local_ledger_entries',
        {'sync_status': 'failed'},
        where: 'client_request_id = ?',
        whereArgs: [clientRequestId],
      );
      // A temporary failure is retried automatically; the message is not
      // rejected, so it must not be recorded as dead_letter.
      await txn.update(
        'local_dispute_messages',
        {'sync_status': 'failed'},
        where: 'client_request_id = ?',
        whereArgs: [clientRequestId],
      );
      await _setDirectoryFailure(txn, clientRequestId, 'failed');
    });
  }

  /// الفشل الدائم: العنصر لا يُحذف أبداً ويبقى مرئياً للمراجعة اليدوية.
  Future<void> markMutationDeadLetter(
    String clientRequestId, {
    required int attemptCount,
    required String error,
    String? errorCode,
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.update(
        'offline_mutations_queue',
        {
          'status': 'dead_letter',
          'attempt_count': attemptCount,
          'last_error': error,
          'last_error_code': errorCode,
          'next_retry_at': null,
        },
        where: 'client_request_id = ?',
        whereArgs: [clientRequestId],
      );
      // A rejected entry stops counting toward the displayed balance at once,
      // exactly as the next server pull would compute it.
      final rejected = await txn.query(
        'local_ledger_entries',
        where: 'client_request_id = ?',
        whereArgs: [clientRequestId],
        limit: 1,
      );
      if (rejected.isNotEmpty &&
          _countsTowardLocalBalance(
            rejected.single['sync_status'] as String?,
          )) {
        await _applyEntryToLocalBalances(txn, rejected.single, add: false);
      }
      await txn.update(
        'local_ledger_entries',
        {'sync_status': 'dead_letter'},
        where: 'client_request_id = ?',
        whereArgs: [clientRequestId],
      );
      await txn.update(
        'local_dispute_messages',
        {'sync_status': 'dead_letter'},
        where: 'client_request_id = ?',
        whereArgs: [clientRequestId],
      );
      final command = await _queuedCommand(txn, clientRequestId);
      if (command != null && _standInRequests(command).isNotEmpty) {
        await _rejectCorrection(txn, command, error);
      }
      await _setDirectoryFailure(txn, clientRequestId, 'dead_letter');
      await _blockMutationDescendants(txn, clientRequestId);
    });
  }

  Future<void> rollbackRejectedBusinessCurrencies(
    String businessId,
    String requested,
    String previous,
  ) async {
    final db = await database;
    await db.transaction((txn) async {
      final row = await txn.query(
        'local_businesses',
        columns: ['additional_currencies'],
        where: 'id=?',
        whereArgs: [businessId],
        limit: 1,
      );
      if (row.isNotEmpty && row.first['additional_currencies'] == requested) {
        await txn.update(
          'local_businesses',
          {'additional_currencies': previous},
          where: 'id=?',
          whereArgs: [businessId],
        );
      }
    });
  }

  Future<List<Map<String, dynamic>>> getLocalDisputeMessages(
    String disputeId,
  ) async {
    final db = await database;
    return db.query(
      'local_dispute_messages',
      where: 'dispute_id=?',
      whereArgs: [disputeId],
      orderBy: 'created_at ASC',
    );
  }

  Future<void> saveDisputeMessage(Map<String, dynamic> message) async {
    final db = await database;
    await db.insert(
      'local_dispute_messages',
      message,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> reconcileDisputeMessage(
    String requestId,
    String serverId,
  ) async {
    final db = await database;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'local_dispute_messages',
        where: 'client_request_id=?',
        whereArgs: [requestId],
        limit: 1,
      );
      if (rows.isNotEmpty) {
        await txn.update(
          'local_dispute_messages',
          {'id': serverId, 'sync_status': 'synced'},
          where: 'client_request_id=?',
          whereArgs: [requestId],
        );
      }
    });
  }

  Future<void> _blockMutationDescendants(
    DatabaseExecutor txn,
    String clientRequestId,
  ) async {
    final descendants = await _mutationDescendants(txn, clientRequestId);
    for (final child in descendants) {
      // Keep the financial row and its amount; it is waiting on its parent.
      await txn.update(
        'offline_mutations_queue',
        {
          'status': 'dead_letter',
          'last_error_code': 'dependency_failed',
          'last_error':
              'توقفت المزامنة بسبب فشل العملية السابقة. القيد محفوظ محليًا؛ أعد محاولة العملية الأصلية لاستئنافه.',
          'next_retry_at': null,
        },
        where: "client_request_id=? AND status != 'dead_letter'",
        whereArgs: [child],
      );
      await txn.update(
        'local_ledger_entries',
        {'sync_status': 'blocked'},
        where:
            "client_request_id=? AND sync_status != 'synced' AND sync_status != 'dead_letter'",
        whereArgs: [child],
      );
    }
  }

  /// Undoes [_blockMutationDescendants]: the waiting work can be sent again.
  Future<void> _releaseMutationDescendants(
    DatabaseExecutor txn,
    String clientRequestId,
  ) async {
    for (final child in await _mutationDescendants(txn, clientRequestId)) {
      await txn.update(
        'offline_mutations_queue',
        {
          'status': 'pending',
          'attempt_count': 0,
          'last_error': null,
          'last_error_code': null,
          'next_retry_at': null,
        },
        where: "client_request_id=? AND last_error_code='dependency_failed'",
        whereArgs: [child],
      );
      await txn.update(
        'local_ledger_entries',
        {'sync_status': 'pending_insert'},
        where: "client_request_id=? AND sync_status='blocked'",
        whereArgs: [child],
      );
    }
  }

  Future<void> _setDirectoryFailure(
    DatabaseExecutor db,
    String requestId,
    String status,
  ) async {
    await db.rawUpdate(
      '''UPDATE local_business_customers SET sync_status=?
      WHERE id IN (SELECT local_ref_id FROM offline_mutations_queue
      WHERE client_request_id=? AND command_type IN ('customer_directory','pending_directory','add_business_customer','mutate_customer_profile'))''',
      [status, requestId],
    );
  }

  Future<List<String>> _mutationDescendants(
    DatabaseExecutor db,
    String root,
  ) async {
    final rows = await db.rawQuery(
      '''WITH RECURSIVE descendants(request_id) AS (
      SELECT client_request_id FROM offline_mutations_queue WHERE depends_on_client_request_id=?
      UNION SELECT q.client_request_id FROM offline_mutations_queue q
      JOIN descendants d ON q.depends_on_client_request_id=d.request_id)
      SELECT request_id FROM descendants''',
      [root],
    );
    return rows.map((row) => row['request_id'] as String).toList();
  }

  Future<List<Map<String, dynamic>>> getDeadLetterMutations() async {
    final db = await database;
    final rows = await db.rawQuery(
      '''SELECT q.*,
      (SELECT local_display_name FROM local_business_customers
        WHERE id=COALESCE(${_commandCustomerSql('q')},q.local_ref_id)) AS customer_name,
      (SELECT COUNT(*) FROM offline_mutations_queue c WHERE c.depends_on_client_request_id=q.client_request_id) AS dependent_count,
      (SELECT COUNT(*) FROM local_ledger_entries e
        WHERE e.business_customer_id=q.local_ref_id AND e.sync_status != 'synced') AS customer_entry_count
      FROM offline_mutations_queue q WHERE q.status='dead_letter' ORDER BY q.id ASC''',
    );
    return [
      for (final row in rows) {...row, 'store_name': await _storeName(db, row)},
    ];
  }

  /// The store a queued command was meant for. The list covers every store of
  /// the account, not only the open one. Null once the store's data has left
  /// this device, as happens after leaving it.
  Future<String?> _storeName(Database db, Map<String, dynamic> command) async {
    Object? payload;
    try {
      payload = jsonDecode(command['payload_json'] as String);
    } on FormatException {
      payload = null;
    }
    final named = payload is Map ? payload : const {};
    final ref = command['local_ref_id'];
    final rows = await db.rawQuery(
      '''SELECT name FROM local_businesses WHERE id=COALESCE(
        (SELECT id FROM local_businesses WHERE id IN (?,?)),
        (SELECT business_id FROM local_disputes WHERE id IN (?,?)),
        (SELECT business_id FROM local_ledger_entries
          WHERE id=? OR client_request_id=?),
        (SELECT business_id FROM local_business_customers WHERE id IN (?,?)))''',
      [
        named['p_business_id'] ?? '',
        ref ?? '',
        named['p_dispute_id'] ?? '',
        ref ?? '',
        ref ?? '',
        command['client_request_id'],
        named['p_business_customer_id'] ?? '',
        ref ?? '',
      ],
    );
    return rows.isEmpty ? null : rows.first['name'] as String?;
  }

  Future<Map<String, dynamic>?> getMutationByClientRequestId(
    String clientRequestId,
  ) async {
    final db = await database;
    final rows = await db.query(
      'offline_mutations_queue',
      where: 'client_request_id = ?',
      whereArgs: [clientRequestId],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }

  Future<int> getDeadLetterCount() async {
    final db = await database;
    final result = await db.rawQuery(
      "SELECT COUNT(*) AS count FROM offline_mutations_queue WHERE status = 'dead_letter'",
    );
    return Sqflite.firstIntValue(result) ?? 0;
  }

  /// إعادة عنصر dead_letter إلى الدورة (تصفير العداد) — بقرار صريح من المستخدم.
  Future<void> retryDeadLetterMutation(String clientRequestId) async {
    final db = await database;
    await db.transaction((txn) async {
      // Retrying a blocked child repairs its original dependency first.
      var root = clientRequestId;
      final visited = <String>{};
      while (visited.add(root)) {
        final row = await txn.query(
          'offline_mutations_queue',
          where: 'client_request_id=?',
          whereArgs: [root],
        );
        if (row.isEmpty ||
            row.first['last_error_code'] != 'dependency_failed') {
          break;
        }
        final parent = row.first['depends_on_client_request_id'] as String?;
        if (parent == null) break;
        root = parent;
      }
      await _releaseMutationDescendants(txn, root);
      clientRequestId = root;
      final command = await _queuedCommand(txn, root);
      final isCorrection =
          command != null &&
          command['status'] == 'dead_letter' &&
          _standInRequests(command).isNotEmpty;
      if (isCorrection) await _reapplyCorrection(txn, command);
      await txn.update(
        'offline_mutations_queue',
        {
          'status': 'pending',
          'attempt_count': 0,
          'next_retry_at': null,
          'last_error': null,
          'last_error_code': null,
        },
        where: 'client_request_id = ?',
        whereArgs: [clientRequestId],
      );
      if (isCorrection) return;
      final retried = await txn.query(
        'local_ledger_entries',
        where: "client_request_id = ? AND sync_status = 'dead_letter'",
        whereArgs: [clientRequestId],
        limit: 1,
      );
      if (retried.isNotEmpty) {
        await _applyEntryToLocalBalances(txn, retried.single, add: true);
      }
      await txn.update(
        'local_ledger_entries',
        {'sync_status': 'pending_insert'},
        where: 'client_request_id = ?',
        whereArgs: [clientRequestId],
      );
      await _setDirectoryFailure(txn, clientRequestId, 'pending_directory');
    });
  }

  /// تجاهل عنصر dead_letter بقرار صريح من المستخدم.
  ///
  /// الأوامر غير المالية يُحذف طلبها فقط. تعديل العميل المرفوض تعود معه بيانات
  /// الخادم وتُرسل القيود التي كانت تنتظره. القيد المالي الذي رفضه الخادم نهائيًا
  /// يُسحب من هذا الجهاز: يُحذف القيد التفاؤلي ويُعكس أثره على الرصيد المحلي
  /// وتُزال العمليات التابعة له. الخادم يبقى المرجع؛ إن كان قد قبل القيد فعلًا
  /// فستعيده المزامنة التالية.
  Future<void> discardDeadLetterMutation(String clientRequestId) async {
    final db = await database;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'offline_mutations_queue',
        where: 'client_request_id = ?',
        whereArgs: [clientRequestId],
        limit: 1,
      );
      if (rows.isEmpty) return;
      final mutation = rows.single;
      final command = mutation['command_type'] as String? ?? '';
      if (canDiscardSyncCommand(command)) {
        await txn.delete(
          'offline_mutations_queue',
          where: 'client_request_id = ?',
          whereArgs: [clientRequestId],
        );
        return;
      }
      if (!isFinancialSyncCommand(command) &&
          !isCustomerCreationCommand(command) &&
          command != disputeDecisionCommand &&
          command != disputeReplyCommand &&
          command != customerProfileCommand) {
        throw StateError('نوع العملية غير معروف ولا يمكن حذفه بأمان.');
      }
      if (mutation['status'] != 'dead_letter') {
        throw StateError('لا يمكن تجاهل عملية ما زالت قيد المزامنة.');
      }
      if (mutation['last_error_code'] == 'dependency_failed') {
        throw StateError(
          'هذه العملية تنتظر عملية سابقة؛ عالج العملية الأصلية أولًا.',
        );
      }
      if (command == customerProfileCommand) {
        await _discardCustomerProfileChange(txn, mutation);
        return;
      }
      if (isCustomerCreationCommand(command)) {
        await _discardRefusedCustomer(txn, mutation);
        return;
      }
      if (_standInRequests(mutation).isNotEmpty) {
        // The original already stands again since the refusal.
        await _dropCorrection(txn, mutation);
      }
      final requests = [
        ...await _mutationDescendants(txn, clientRequestId),
        clientRequestId,
      ];
      // Children first, so a withdrawn parent never leaves an orphan behind.
      for (final request in requests) {
        await _withdrawOptimisticLedgerEntry(txn, request);
        await txn.delete(
          'local_dispute_messages',
          where: "client_request_id = ? AND sync_status != 'synced'",
          whereArgs: [request],
        );
        await txn.delete(
          'offline_mutations_queue',
          where: 'client_request_id = ?',
          whereArgs: [request],
        );
      }
    });
  }

  /// Removes a customer the server refused to create, with everything recorded
  /// for it: none of it can ever be sent.
  Future<void> _discardRefusedCustomer(
    Transaction txn,
    Map<String, Object?> mutation,
  ) async {
    final root = mutation['client_request_id'] as String;
    final customerId = mutation['local_ref_id'] as String?;
    if (customerId == null || !customerId.startsWith('cust-')) {
      throw StateError('تعذر تحديد العميل المرفوض.');
    }
    final requests = <String>{root, ...await _mutationDescendants(txn, root)};
    final naming = await txn.query(
      'offline_mutations_queue',
      columns: ['client_request_id'],
      where: 'local_ref_id=? OR instr(payload_json,?)>0',
      whereArgs: [customerId, customerId],
    );
    for (final row in naming) {
      final request = row['client_request_id'] as String;
      requests
        ..add(request)
        ..addAll(await _mutationDescendants(txn, request));
    }
    for (final request in requests) {
      await _withdrawOptimisticLedgerEntry(txn, request);
      await txn.delete(
        'local_dispute_messages',
        where: "client_request_id = ? AND sync_status != 'synced'",
        whereArgs: [request],
      );
      await txn.delete(
        'offline_mutations_queue',
        where: 'client_request_id = ?',
        whereArgs: [request],
      );
    }
    await txn.delete(
      'local_ledger_entries',
      where: "business_customer_id=? AND sync_status != 'synced'",
      whereArgs: [customerId],
    );
    await txn.delete(
      'local_customer_currency_balances',
      where: 'business_customer_id=?',
      whereArgs: [customerId],
    );
    await txn.delete(
      'local_business_customers',
      where: 'id=?',
      whereArgs: [customerId],
    );
  }

  /// Drops a customer edit the server refused. The debts recorded after it are
  /// valid on their own, so they are released and sent, not deleted with it.
  Future<void> _discardCustomerProfileChange(
    Transaction txn,
    Map<String, Object?> mutation,
  ) async {
    final requestId = mutation['client_request_id'] as String;
    final customerId = mutation['local_ref_id'] as String;
    final action =
        (jsonDecode(mutation['payload_json'] as String) as Map)['p_action'];
    await _releaseMutationDescendants(txn, requestId);
    await txn.delete(
      'offline_mutations_queue',
      where: 'client_request_id = ?',
      whereArgs: [requestId],
    );
    final customers = await txn.query(
      'local_business_customers',
      columns: ['business_id'],
      where: 'id = ?',
      whereArgs: [customerId],
      limit: 1,
    );
    if (customers.isEmpty) return;
    final laterChanges = await txn.query(
      'offline_mutations_queue',
      columns: ['id'],
      where: 'local_ref_id = ? AND command_type = ?',
      whereArgs: [customerId, customerProfileCommand],
      limit: 1,
    );
    // A later archive or restore still decides where the customer is listed.
    final undoArchive =
        (action == 'archive' || action == 'restore') &&
        await _queuedArchiveAction(txn, customerId) == null;
    await txn.update(
      'local_business_customers',
      {
        'sync_status': laterChanges.isEmpty ? 'synced' : 'pending_update',
        if (undoArchive) 'is_archived': action == 'archive' ? 0 : 1,
      },
      where: 'id = ?',
      whereArgs: [customerId],
    );
    // Nothing changed for this customer on the server, so a changes-only
    // download would leave the refused values on this device.
    await txn.delete(
      'local_sync_state',
      where: 'key = ?',
      whereArgs: [fullSnapshotKey(customers.single['business_id'] as String)],
    );
  }

  /// Removes an unsynced optimistic entry. A rejected (dead_letter) entry was
  /// already taken out of the balances when it was rejected; any other
  /// unsynced entry is still counted and is taken out here.
  Future<void> _withdrawOptimisticLedgerEntry(
    Transaction txn,
    String clientRequestId,
  ) async {
    final entries = await txn.query(
      'local_ledger_entries',
      where: "client_request_id = ? AND sync_status != 'synced'",
      whereArgs: [clientRequestId],
      limit: 1,
    );
    if (entries.isEmpty) return;
    final entry = entries.single;
    final entryType = entry['entry_type'] as String;

    if (entryType == 'reversal') {
      final queued = await txn.query(
        'offline_mutations_queue',
        columns: ['payload_json', 'last_error'],
        where: 'client_request_id = ?',
        whereArgs: [clientRequestId],
        limit: 1,
      );
      String? originalId;
      // "Entry already reversed" means the original really is reversed.
      if (queued.isNotEmpty &&
          !((queued.single['last_error'] as String?) ?? '').contains(
            'already reversed',
          )) {
        try {
          final payload =
              jsonDecode(queued.single['payload_json'] as String) as Map;
          originalId = payload['p_entry_id'] as String?;
        } catch (_) {
          originalId = null;
        }
      }
      if (originalId != null) {
        await txn.update(
          'local_ledger_entries',
          {'is_reversed': 0},
          where: 'id = ?',
          whereArgs: [originalId],
        );
      }
    }

    if (_countsTowardLocalBalance(entry['sync_status'] as String?)) {
      await _applyEntryToLocalBalances(txn, entry, add: false);
    }
    await txn.delete(
      'local_ledger_entries',
      where: 'id = ?',
      whereArgs: [entry['id']],
    );
  }

  /// Mirrors the pull logic: the displayed balance is the server balance plus
  /// every unsynced entry that may still be accepted. Rejected entries are
  /// never part of it.
  static bool _countsTowardLocalBalance(String? syncStatus) =>
      syncStatus != null &&
      (syncStatus.startsWith('pending') ||
          syncStatus == 'failed' ||
          syncStatus == 'blocked');

  /// Adds or removes one unsynced entry from the cached balance projections.
  Future<void> _applyEntryToLocalBalances(
    Transaction txn,
    Map<String, Object?> entry, {
    required bool add,
  }) async {
    final amountMinor =
        (entry['amount_minor'] as num?)?.toInt() ??
        Money.fromNum((entry['amount'] as num).toDouble()).minorUnits;
    final isDebit = ((entry['direction'] as String?) ?? 'debit') == 'debit';
    final isCredit = !isDebit;
    final custId = entry['business_customer_id'] as String;
    final currency =
        (entry['currency_code'] as String?)?.toUpperCase() ?? 'YER';
    final factor = add ? -1 : 1;
    final signed = factor * (isDebit ? amountMinor : -amountMinor);
    final amount = factor * amountMinor;

    final balances = await txn.query(
      'local_customer_currency_balances',
      where: 'business_customer_id = ? AND currency_code = ?',
      whereArgs: [custId, currency],
      limit: 1,
    );
    if (balances.isNotEmpty) {
      final row = balances.single;
      int minor(String key, String legacy) =>
          (row[key] as num?)?.toInt() ??
          Money.fromNum((row[legacy] as num?)?.toDouble() ?? 0).minorUnits;
      final balance =
          minor('current_balance_minor', 'current_balance') - signed;
      final debits =
          minor('total_debits_minor', 'total_debits') - (isDebit ? amount : 0);
      final credits =
          minor('total_credits_minor', 'total_credits') -
          (isCredit ? amount : 0);
      final count = ((row['entry_count'] as num?)?.toInt() ?? 0) - factor;
      await txn.update(
        'local_customer_currency_balances',
        {
          'current_balance': Money.fromMinorUnits(balance).toDouble(),
          'current_balance_minor': balance,
          'total_debits': Money.fromMinorUnits(debits).toDouble(),
          'total_debits_minor': debits,
          'total_credits': Money.fromMinorUnits(credits).toDouble(),
          'total_credits_minor': credits,
          'entry_count': count < 0 ? 0 : count,
          'updated_at': DateTime.now().toIso8601String(),
        },
        where: 'business_customer_id = ? AND currency_code = ?',
        whereArgs: [custId, currency],
      );
    }

    final businessRows = await txn.query(
      'local_businesses',
      columns: ['currency_code'],
      where: 'id = ?',
      whereArgs: [entry['business_id']],
      limit: 1,
    );
    final baseCurrency =
        ((businessRows.isNotEmpty ? businessRows.first['currency_code'] : null)
                    as String? ??
                'YER')
            .toUpperCase();
    final customers = await txn.query(
      'local_business_customers',
      where: 'id = ?',
      whereArgs: [custId],
      limit: 1,
    );
    if (customers.isNotEmpty && currency == baseCurrency) {
      final current =
          (customers.single['current_balance_minor'] as num?)?.toInt() ??
          Money.fromNum(
            (customers.single['current_balance'] as num?)?.toDouble() ?? 0,
          ).minorUnits;
      final balance = current - signed;
      await txn.update(
        'local_business_customers',
        {
          'current_balance': Money.fromMinorUnits(balance).toDouble(),
          'current_balance_minor': balance,
          'amount_customer_owes': balance > 0
              ? Money.fromMinorUnits(balance).toDouble()
              : 0.0,
          'amount_customer_owes_minor': balance > 0 ? balance : 0,
          'amount_business_owes_customer': balance < 0
              ? Money.fromMinorUnits(-balance).toDouble()
              : 0.0,
          'amount_business_owes_customer_minor': balance < 0 ? -balance : 0,
          'updated_at': DateTime.now().toIso8601String(),
        },
        where: 'id = ?',
        whereArgs: [custId],
      );
    }
  }

  Future<bool> hasMutation(String clientRequestId) async {
    final db = await database;
    final result = await db.rawQuery(
      'SELECT COUNT(*) AS count FROM offline_mutations_queue WHERE client_request_id = ?',
      [clientRequestId],
    );
    return (Sqflite.firstIntValue(result) ?? 0) > 0;
  }

  Future<void> removeMutation(String clientRequestId) async {
    final db = await database;
    await db.delete(
      'offline_mutations_queue',
      where: 'client_request_id = ?',
      whereArgs: [clientRequestId],
    );
  }

  Future<void> updateMutationAttempt(
    String clientRequestId,
    String error,
  ) async {
    final db = await database;
    await db.rawUpdate(
      '''
      UPDATE offline_mutations_queue 
      SET attempt_count = attempt_count + 1, last_error = ? 
      WHERE client_request_id = ?
    ''',
      [error, clientRequestId],
    );
  }

  /// عدد العناصر النشطة (pending/syncing/failed) — dead_letter لا تُحسب هنا.
  Future<int> getPendingMutationsCount() async {
    final db = await database;
    final result = await db.rawQuery(
      "SELECT COUNT(*) AS count FROM offline_mutations_queue WHERE status != 'dead_letter'",
    );
    return Sqflite.firstIntValue(result) ?? 0;
  }

  /// عدّادات الطابور مجمعة حسب الحالة (لشريط حالة المزامنة).
  Future<Map<String, int>> getMutationStatusCounts() async {
    final db = await database;
    final rows = await db.rawQuery(
      'SELECT status, COUNT(*) AS count FROM offline_mutations_queue GROUP BY status',
    );
    final Map<String, int> counts = {};
    for (final row in rows) {
      counts[(row['status'] as String?) ?? 'pending'] =
          (row['count'] as num?)?.toInt() ?? 0;
    }
    return counts;
  }

  // ==================== تسوية المعرّفات (ID Reconciliation) ====================

  Future<void> saveIdMapping({
    required String localId,
    required String serverId,
    required String entityType,
  }) async {
    final db = await database;
    await db.insert('local_id_map', {
      'local_id': localId,
      'server_id': serverId,
      'entity_type': entityType,
      'created_at': DateTime.now().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<String?> getServerId(String localId) async {
    final db = await database;
    final rows = await db.query(
      'local_id_map',
      where: 'local_id = ?',
      whereArgs: [localId],
      limit: 1,
    );
    return rows.isNotEmpty ? rows.first['server_id'] as String? : null;
  }

  /// Whether the entry the server knows as [serverId] was entered on this
  /// device, which then has everything recorded with it. A replacement made by
  /// an amendment does not count: the server may have carried over items this
  /// device never had.
  Future<bool> wasEntryRecordedHere(String serverId) async {
    final db = await database;
    final rows = await db.rawQuery(
      '''SELECT 1 FROM local_id_map m
      WHERE m.server_id=? AND m.entity_type='ledger_entry'
        AND NOT EXISTS(SELECT 1 FROM local_ledger_entry_amendments a
          WHERE a.replacement_entry_id=m.server_id)
      LIMIT 1''',
      [serverId],
    );
    return rows.isNotEmpty;
  }

  Future<Map<String, dynamic>> resolveMutationReferences(
    Map<String, dynamic> payload,
  ) async {
    final db = await database;
    final mappings = await db.query('local_id_map');
    dynamic resolved = payload;
    for (final mapping in mappings) {
      resolved = replaceReconciledIdDeep(
        resolved,
        mapping['local_id'] as String,
        mapping['server_id'] as String,
      );
    }
    return Map<String, dynamic>.from(resolved as Map);
  }

  Future<void> applyRemoteLedgerStates(
    String businessId,
    List<Map<String, dynamic>> rows, {
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await database;
    await _writeTransaction(db, (txn) async {
      for (final row in rows) {
        if (row['entry_id'] is! String ||
            row['confirmation_status'] is! String ||
            row['dispute_status'] is! String ||
            row['is_reversed'] is! bool) {
          throw StateError('Invalid ledger state response');
        }
        await txn.update(
          'local_ledger_entries',
          {
            'confirmation_status': row['confirmation_status'],
            'dispute_status': row['dispute_status'],
            'is_reversed': row['is_reversed'] == true ? 1 : 0,
          },
          where: 'id=? AND business_id=?',
          whereArgs: [row['entry_id'], businessId],
        );
      }
    });
  }

  static String _partialLedgerKey(String businessId) =>
      'ledger_partial:$businessId';

  /// Whether only the newest entries of this store have been downloaded so
  /// far. Balances are complete even then; sums over entries are not.
  Future<bool> isLedgerPartial(String businessId) async =>
      await getSyncStateValue(_partialLedgerKey(businessId)) != null;

  Future<void> applyMerchantSnapshot(
    String businessId,
    List<Map<String, dynamic>> items, {
    String? snapshotId,
    // False when the server left out customers and balances that did not
    // change since this device's last snapshot.
    bool complete = true,
    // True when older entries of this store are still on the server.
    bool hasMore = false,
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      final entries = items
          .where((r) => r['kind'] == 'entry')
          .map((r) => Map<String, dynamic>.from(r['payload'] as Map))
          .toList();
      final attachments = await _localAttachments(txn, businessId);
      for (final row in entries) {
        if (row['business_id'] != businessId) {
          throw StateError('Snapshot business mismatch');
        }
        await upsertLedgerEntryFromServer(
          row,
          executor: txn,
          localAttachments: attachments,
        );
      }
      final states = items
          .where((r) => r['kind'] == 'state')
          .map((r) => Map<String, dynamic>.from(r['payload'] as Map))
          .toList();
      await applyRemoteLedgerStates(businessId, states, executor: txn);
      await _settleQueuedCorrections(txn, businessId, {
        for (final row in entries)
          row['id'] as String:
              row['is_reversed'] == true || row['is_reversed'] == 1,
        for (final row in states)
          row['entry_id'] as String: row['is_reversed'] == true,
      });
      for (final item in items.where((r) => r['kind'] == 'customer')) {
        final c = Map<String, dynamic>.from(item['payload'] as Map);
        if (c['business_id'] != businessId) {
          throw StateError('Snapshot business mismatch');
        }
        final current = (c['current_balance'] as num? ?? 0).toDouble();
        await upsertBusinessCustomer(
          {
            'id': c['id'],
            'business_id': businessId,
            'customer_id': c['customer_id'],
            'local_display_name': c['local_display_name'],
            'local_note': c['local_note'],
            'credit_limit': c['credit_limit'],
            'default_due_days': c['default_due_days'],
            'link_status': c['link_status'],
            'current_balance': current,
            'amount_customer_owes': current > 0 ? current : 0,
            'amount_business_owes_customer': current < 0 ? -current : 0,
            'overdue_balance': c['overdue_balance'] ?? 0,
            'is_archived': c['is_archived'] == true ? 1 : 0,
            'sync_status': 'synced',
            'created_at': c['created_at'],
            'updated_at': c['updated_at'],
          },
          fromServer: true,
          executor: txn,
        );
      }
      final balances = items
          .where((r) => r['kind'] == 'balance')
          .map((r) => Map<String, dynamic>.from(r['payload'] as Map))
          .toList();
      // Only a complete set proves that a balance missing from it is zero;
      // a changes-only set simply left the unchanged ones out.
      final existingBalances = complete
          ? await txn.query(
              'local_customer_currency_balances',
              columns: ['business_customer_id', 'currency_code'],
              where: 'business_id=?',
              whereArgs: [businessId],
            )
          : const <Map<String, Object?>>[];
      final keys = balances
          .map((r) => '${r['business_customer_id']}:${r['currency_code']}')
          .toSet();
      for (final existing in existingBalances) {
        if (keys.add(
          '${existing['business_customer_id']}:${existing['currency_code']}',
        )) {
          balances.add({
            ...existing,
            'business_id': businessId,
            'current_balance': 0,
            'total_debits': 0,
            'total_credits': 0,
            'entry_count': 0,
          });
        }
      }
      if (balances.any((r) => r['business_id'] != businessId)) {
        throw StateError('Snapshot business mismatch');
      }
      await upsertCurrencyBalancesFromServer(
        businessId,
        balances,
        executor: txn,
      );
      final dates = entries.map((r) => r['created_at'] as String).toList()
        ..sort();
      final old = await txn.query(
        'local_sync_checkpoints',
        where: 'business_id=?',
        whereArgs: [businessId],
      );
      if (dates.isNotEmpty &&
          (old.isEmpty ||
              dates.last.compareTo(old.first['cursor_value'] as String) > 0)) {
        await txn.insert('local_sync_checkpoints', {
          'business_id': businessId,
          'cursor_value': dates.last,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      if (snapshotId != null) {
        await txn.insert('local_sync_state', {
          'key': 'snapshot:$businessId',
          'value': snapshotId,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      if (hasMore) {
        await txn.insert('local_sync_state', {
          'key': _partialLedgerKey(businessId),
          'value': '1',
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      } else {
        await txn.delete(
          'local_sync_state',
          where: 'key=?',
          whereArgs: [_partialLedgerKey(businessId)],
        );
      }
    });
  }

  final _businessPromotions = StreamController<BusinessPromotion>.broadcast();

  /// A store made on this phone got its server id, in the saved data first.
  Stream<BusinessPromotion> get businessPromotions =>
      _businessPromotions.stream;

  /// تسوية المنشأة التي أُنشئت دون اتصال. لا يكفي تغيير المفتاح في جدول
  /// المنشآت؛ كل أمر محفوظ بعده قد يحتوي `biz-*` داخل حمولة JSON.
  Future<void> reconcileBusinessId({
    required String localId,
    required String serverId,
  }) async {
    final account = accountId;
    final db = await database;
    await db.transaction((txn) async {
      await txn.insert('local_id_map', {
        'local_id': localId,
        'server_id': serverId,
        'entity_type': 'business',
        'created_at': DateTime.now().toIso8601String(),
      }, conflictAlgorithm: ConflictAlgorithm.replace);

      final serverRow = await txn.query(
        'local_businesses',
        where: 'id = ?',
        whereArgs: [serverId],
        limit: 1,
      );
      if (serverRow.isEmpty) {
        await txn.update(
          'local_businesses',
          {'id': serverId},
          where: 'id = ?',
          whereArgs: [localId],
        );
      } else {
        await txn.delete(
          'local_businesses',
          where: 'id = ?',
          whereArgs: [localId],
        );
      }
      await txn.update(
        'local_business_customers',
        {'business_id': serverId},
        where: 'business_id = ?',
        whereArgs: [localId],
      );
      await txn.update(
        'local_ledger_entries',
        {'business_id': serverId},
        where: 'business_id = ?',
        whereArgs: [localId],
      );
      await txn.update(
        'local_customer_currency_balances',
        {'business_id': serverId},
        where: 'business_id = ?',
        whereArgs: [localId],
      );
      await txn.update(
        'local_disputes',
        {'business_id': serverId},
        where: 'business_id = ?',
        whereArgs: [localId],
      );
      await _rewritePayloadsForReconciledId(txn, localId, serverId);
    });
    if (account != null) {
      _businessPromotions.add((
        account: account,
        localId: localId,
        serverId: serverId,
      ));
    }
  }

  /// تسوية معرّف عميل محلي (cust-*) بمعرّف السيرفر بعد نجاح الإنشاء:
  /// تحديث المفتاح المحلي وكل المراجع + إعادة كتابة حمولات الأوامر المعلقة.
  /// Replaces the local id of a customer the server has now saved.
  ///
  /// [alreadyExisted] says the store already had this customer: the one added
  /// here was a second copy, so only what was recorded for it is kept.
  Future<void> reconcileCustomerId({
    required String localId,
    required String serverId,
    bool alreadyExisted = false,
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.insert('local_id_map', {
        'local_id': localId,
        'server_id': serverId,
        'entity_type': 'business_customer',
        'created_at': DateTime.now().toIso8601String(),
      }, conflictAlgorithm: ConflictAlgorithm.replace);

      if (alreadyExisted) await _dropDuplicateCustomerEdits(txn, localId);

      final serverRowExists = await txn.query(
        'local_business_customers',
        where: 'id = ?',
        whereArgs: [serverId],
        limit: 1,
      );
      final localRows = await txn.query(
        'local_business_customers',
        where: 'id = ?',
        whereArgs: [localId],
        limit: 1,
      );

      if (serverRowExists.isNotEmpty) {
        if (localRows.isNotEmpty &&
            serverRowExists.first['phone'] == null &&
            localRows.first['phone'] != null) {
          await txn.update(
            'local_business_customers',
            {'phone': localRows.first['phone']},
            where: 'id = ?',
            whereArgs: [serverId],
          );
        }
        // السيرفر سُحب مسبقاً — السيرفر يكسب ويُحذف الصف المحلي المكرر
        await txn.delete(
          'local_business_customers',
          where: 'id = ?',
          whereArgs: [localId],
        );
        await _moveEntriesToExistingCustomer(txn, localId, serverId);
      } else {
        await txn.update(
          'local_business_customers',
          {
            'id': serverId,
            'sync_status': 'synced',
            if (alreadyExisted) 'is_archived': 0,
          },
          where: 'id = ?',
          whereArgs: [localId],
        );
        await txn.update(
          'local_ledger_entries',
          {'business_customer_id': serverId},
          where: 'business_customer_id = ?',
          whereArgs: [localId],
        );
        final balRows = await txn.query(
          'local_customer_currency_balances',
          where: 'business_customer_id = ?',
          whereArgs: [localId],
        );
        for (final bal in balRows) {
          final currency = (bal['currency_code'] as String?) ?? 'YER';
          await txn.update(
            'local_customer_currency_balances',
            {'id': 'bal-$serverId-$currency', 'business_customer_id': serverId},
            where: 'id = ?',
            whereArgs: [bal['id']],
          );
        }
      }
      // The copy here carries the name and limit just typed; the next download
      // has to bring the ones the store already had.
      if (alreadyExisted && localRows.isNotEmpty) {
        await txn.delete(
          'local_sync_state',
          where: 'key = ?',
          whereArgs: [
            fullSnapshotKey(localRows.first['business_id'] as String),
          ],
        );
      }
      await _rewritePayloadsForReconciledId(txn, localId, serverId);
    });
  }

  /// Edits made to a second copy of a customer must not reach the one the
  /// store already had: archiving the copy would archive the customer.
  Future<void> _dropDuplicateCustomerEdits(
    Transaction txn,
    String localId,
  ) async {
    final edits = await txn.query(
      'offline_mutations_queue',
      columns: ['client_request_id'],
      where: 'local_ref_id=? AND command_type=?',
      whereArgs: [localId, customerProfileCommand],
    );
    for (final edit in edits) {
      final request = edit['client_request_id'] as String;
      await _releaseMutationDescendants(txn, request);
      await txn.delete(
        'offline_mutations_queue',
        where: 'client_request_id=?',
        whereArgs: [request],
      );
    }
  }

  /// The customer is already on this device under [serverId]. What was
  /// recorded under the local copy moves there and is added to its balances,
  /// which may already have rows for the same currencies.
  Future<void> _moveEntriesToExistingCustomer(
    Transaction txn,
    String localId,
    String serverId,
  ) async {
    final entries = await txn.query(
      'local_ledger_entries',
      where: 'business_customer_id = ?',
      whereArgs: [localId],
    );
    await txn.update(
      'local_ledger_entries',
      {'business_customer_id': serverId},
      where: 'business_customer_id = ?',
      whereArgs: [localId],
    );
    await txn.delete(
      'local_customer_currency_balances',
      where: 'business_customer_id = ?',
      whereArgs: [localId],
    );
    for (final entry in entries) {
      if (!_countsTowardLocalBalance(entry['sync_status'] as String?)) {
        continue;
      }
      final moved = {...entry, 'business_customer_id': serverId};
      await _ensureBalanceRow(txn, moved);
      await _applyEntryToLocalBalances(txn, moved, add: true);
    }
  }

  /// A customer with no row for the store's own currency carries that balance
  /// on the customer itself, so a new row starts from it.
  Future<void> _ensureBalanceRow(
    Transaction txn,
    Map<String, Object?> entry,
  ) async {
    final customerId = entry['business_customer_id'] as String;
    final currency = ((entry['currency_code'] as String?) ?? 'YER')
        .toUpperCase();
    final rows = await txn.query(
      'local_customer_currency_balances',
      columns: ['id'],
      where: 'business_customer_id = ? AND currency_code = ?',
      whereArgs: [customerId, currency],
      limit: 1,
    );
    if (rows.isNotEmpty) return;
    var minor = 0;
    final businesses = await txn.query(
      'local_businesses',
      columns: ['currency_code'],
      where: 'id = ?',
      whereArgs: [entry['business_id']],
      limit: 1,
    );
    final base = (businesses.firstOrNull?['currency_code'] as String? ?? 'YER')
        .toUpperCase();
    if (currency == base) {
      final customer = (await txn.query(
        'local_business_customers',
        where: 'id = ?',
        whereArgs: [customerId],
        limit: 1,
      )).firstOrNull;
      minor =
          (customer?['current_balance_minor'] as num?)?.toInt() ??
          Money.fromNum(
            (customer?['current_balance'] as num?)?.toDouble() ?? 0,
          ).minorUnits;
    }
    await txn.insert('local_customer_currency_balances', {
      'id': 'bal-$customerId-$currency',
      'business_id': entry['business_id'],
      'business_customer_id': customerId,
      'currency_code': currency,
      'current_balance': Money.fromMinorUnits(minor).toDouble(),
      'current_balance_minor': minor,
      'updated_at': DateTime.now().toIso8601String(),
    });
  }

  /// تسوية معرّف قيد محلي (entry-*) بمعرّف السيرفر بعد نجاح الإرسال.
  Future<void> reconcileEntryId({
    required String localId,
    required String serverId,
  }) async {
    final db = await database;
    await db.transaction((txn) => _reconcileEntryId(txn, localId, serverId));
  }

  Future<void> _reconcileEntryId(
    Transaction txn,
    String localId,
    String serverId,
  ) async {
    await txn.insert('local_id_map', {
      'local_id': localId,
      'server_id': serverId,
      'entity_type': 'ledger_entry',
      'created_at': DateTime.now().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);

    final serverRowExists = await txn.query(
      'local_ledger_entries',
      where: 'id = ?',
      whereArgs: [serverId],
      limit: 1,
    );

    if (serverRowExists.isNotEmpty) {
      await txn.delete(
        'local_ledger_entries',
        where: 'id = ?',
        whereArgs: [localId],
      );
    } else {
      await txn.update(
        'local_ledger_entries',
        {'id': serverId, 'sync_status': 'synced'},
        where: 'id = ?',
        whereArgs: [localId],
      );
    }

    await txn.update(
      'local_disputes',
      {'entry_id': serverId},
      where: 'entry_id = ?',
      whereArgs: [localId],
    );
    final existingServerItems = await txn.query(
      'local_ledger_entry_items',
      columns: ['entry_id'],
      where: 'entry_id = ?',
      whereArgs: [serverId],
      limit: 1,
    );
    if (existingServerItems.isNotEmpty) {
      await txn.delete(
        'local_ledger_entry_items',
        where: 'entry_id = ?',
        whereArgs: [localId],
      );
    } else {
      await txn.update(
        'local_ledger_entry_items',
        {'entry_id': serverId},
        where: 'entry_id = ?',
        whereArgs: [localId],
      );
    }
    await _rewritePayloadsForReconciledId(txn, localId, serverId);
  }

  /// إعادة كتابة المعرّفات المحلية في حمولات الأوامر المعلقة بعد التسوية
  /// (مثلاً p_business_customer_id / p_entry_id للأوامر المعتمدة).
  Future<void> _rewritePayloadsForReconciledId(
    DatabaseExecutor db,
    String localId,
    String serverId,
  ) async {
    final preferences = await db.query(
      'local_sync_state',
      where: 'key = ?',
      whereArgs: ['business_access_v1'],
    );
    for (final preference in preferences) {
      final raw = preference['value'] as String?;
      if (raw == null || !raw.contains(localId)) continue;
      await db.update(
        'local_sync_state',
        {
          'value': jsonEncode(
            replaceReconciledIdDeep(jsonDecode(raw), localId, serverId),
          ),
        },
        where: 'key = ?',
        whereArgs: [preference['key']],
      );
    }
    await db.update(
      'offline_mutations_queue',
      {'local_ref_id': serverId},
      where: 'local_ref_id=?',
      whereArgs: [localId],
    );
    final rows = await db.query('offline_mutations_queue');
    for (final row in rows) {
      final payloadJson = row['payload_json'] as String?;
      if (payloadJson == null || !payloadJson.contains(localId)) continue;

      dynamic decoded;
      try {
        decoded = jsonDecode(payloadJson);
      } on FormatException {
        // A corrupt command is handled by the sender, not silently discarded.
        continue;
      }
      final rewritten = replaceReconciledIdDeep(decoded, localId, serverId);
      // Storage errors must abort the encompassing ID reconciliation transaction.
      await db.update(
        'offline_mutations_queue',
        {'payload_json': jsonEncode(rewritten)},
        where: 'client_request_id = ?',
        whereArgs: [row['client_request_id']],
      );
    }
  }

  // ==================== نقاط تحقق السحب التزايدي ====================

  Future<String?> getLocalCheckpoint(String businessId) async {
    final db = await database;
    final rows = await db.query(
      'local_sync_checkpoints',
      where: 'business_id = ?',
      whereArgs: [businessId],
      limit: 1,
    );
    return rows.isNotEmpty ? rows.first['cursor_value'] as String? : null;
  }

  Future<void> setLocalCheckpoint(String businessId, String cursorValue) async {
    final db = await database;
    await db.insert('local_sync_checkpoints', {
      'business_id': businessId,
      'cursor_value': cursorValue,
      'updated_at': DateTime.now().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<String?> getSyncStateValue(String key) async {
    final db = await database;
    final rows = await db.query(
      'local_sync_state',
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    return rows.isNotEmpty ? rows.first['value'] as String? : null;
  }

  Future<void> setSyncStateValue(String key, String value) async {
    final db = await database;
    await db.insert('local_sync_state', {
      'key': key,
      'value': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  // ==================== حارس signOut ضد الفقدان الصامت ====================

  /// لقطة سلامة الطابور قبل أي مسح: عدد العناصر النشطة وعدد dead_letter.
  Future<Map<String, int>> getQueueSafetySnapshot() async {
    final db = await database;
    final pending =
        Sqflite.firstIntValue(
          await db.rawQuery(
            "SELECT COUNT(*) AS count FROM offline_mutations_queue WHERE status != 'dead_letter'",
          ),
        ) ??
        0;
    final deadLetter =
        Sqflite.firstIntValue(
          await db.rawQuery(
            "SELECT COUNT(*) AS count FROM offline_mutations_queue WHERE status = 'dead_letter'",
          ),
        ) ??
        0;
    return {'pending': pending, 'deadLetter': deadLetter};
  }

  /// أرشفة الطابور والقيود/العملاء المعلقة إلى ملف JSON (خيار «أرشفة وخروج»).
  /// يعيد مسار الملف، أو null إن لم يوجد ما يُرشف.
  Future<String?> archivePendingMutations() async {
    final db = await database;
    final queue = await db.query('offline_mutations_queue', orderBy: 'id ASC');
    if (queue.isEmpty) return null;

    final pendingEntries = await db.query(
      'local_ledger_entries',
      where: "sync_status LIKE 'pending%'",
    );
    final pendingCustomers = await db.query(
      'local_business_customers',
      where: "sync_status LIKE 'pending%'",
    );

    final archive = {
      'version': 1,
      'exported_at': DateTime.now().toIso8601String(),
      'queue': queue,
      'pending_entries': pendingEntries,
      'pending_customers': pendingCustomers,
    };

    final dir = await _factory.getDatabasesPath();
    final file = File(
      join(dir, 'queue_archive_${DateTime.now().millisecondsSinceEpoch}.json'),
    );
    await file.writeAsString(
      const JsonEncoder.withIndent('  ').convert(archive),
    );
    return file.path;
  }

  /// استرجاع أرشيفة طابور سابقة (تُستدعى اليوم عند عرض رسالة الاسترجاع بعد الدخول).
  Future<int> restoreQueueFromArchive(String jsonContent) async {
    final db = await database;
    final decoded = jsonDecode(jsonContent);
    if (decoded is! Map<String, dynamic>) return 0;

    int restored = 0;
    await db.transaction((txn) async {
      final queue = decoded['queue'];
      if (queue is List) {
        for (final row in queue) {
          if (row is Map<String, dynamic>) {
            await txn.insert(
              'offline_mutations_queue',
              Map<String, dynamic>.from(row)..remove('id'),
              conflictAlgorithm: ConflictAlgorithm.ignore,
            );
            restored++;
          }
        }
      }
      final entries = decoded['pending_entries'];
      if (entries is List) {
        for (final row in entries) {
          if (row is Map<String, dynamic>) {
            await txn.insert(
              'local_ledger_entries',
              Map<String, dynamic>.from(row),
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }
        }
      }
      final customers = decoded['pending_customers'];
      if (customers is List) {
        for (final row in customers) {
          if (row is Map<String, dynamic>) {
            await txn.insert(
              'local_business_customers',
              Map<String, dynamic>.from(row),
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }
        }
      }
    });
    return restored;
  }

  /// مسح كل البيانات المحلية — محروس ضد الحذف الصامت للطابور.
  ///
  /// إن وُجدت عناصر معلقة أو dead_letter ولم يُمرَّر
  /// [allowWithPendingQueue] = true (بعد مزامنة أو أرشفة صريحة من المستخدم)،
  /// يُرمى [StateError] بدل فقدان بيانات مالية بصمت.
  Future<void> clearAll({bool allowWithPendingQueue = false}) async {
    final db = await database;

    if (!allowWithPendingQueue) {
      final snapshot = await getQueueSafetySnapshot();
      final total = (snapshot['pending'] ?? 0) + (snapshot['deadLetter'] ?? 0);
      if (total > 0) {
        throw StateError(
          'يوجد $total عملية غير مزامنة في الطابور. '
          'يجب إتمام المزامنة أو أرشفة الطابور قبل مسح البيانات المحلية.',
        );
      }
    }

    await db.transaction((txn) async {
      await txn.delete('local_customer_currency_balances');
      await txn.delete('local_disputes');
      await txn.delete('local_ledger_entry_amendments');
      await txn.delete('local_ledger_entries');
      await txn.delete('local_business_customers');
      await txn.delete('local_businesses');
      await txn.delete('local_profiles');
      await txn.delete('offline_mutations_queue');
      await txn.delete('local_id_map');
      await txn.delete('local_sync_checkpoints');
    });
  }
}
