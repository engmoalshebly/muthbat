import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';

import 'account_local_store.dart';

/// A setting changed on this device that the server has not taken yet.
class PendingSetting {
  const PendingSetting({
    required this.key,
    required this.fields,
    required this.previous,
    required this.revision,
    this.error,
  });

  final String key;

  /// Only what changed, by server column.
  final Map<String, dynamic> fields;

  /// The values before the change, put back when the server refuses it.
  final Map<String, dynamic> previous;
  final int revision;

  /// Why the server refused it; null while it still waits to be sent.
  final String? error;

  bool get refused => error != null;
}

/// Setting changes waiting for internet, in the account's own database.
///
/// Changes of one key are merged, so only the latest values are sent.
class PendingSettings {
  const PendingSettings();

  /// Moves on every change, sent change and refusal.
  static final changes = ValueNotifier<int>(0);

  Future<Database> _db(String owner) async {
    final db = await accountLocalDatabase(owner);
    await db.execute(
      'CREATE TABLE IF NOT EXISTS pending_settings (key TEXT PRIMARY KEY, '
      'fields TEXT NOT NULL, previous TEXT NOT NULL, '
      'revision INTEGER NOT NULL, error TEXT)',
    );
    return db;
  }

  static PendingSetting _decode(Map<String, Object?> row) => PendingSetting(
    key: row['key'] as String,
    fields: Map<String, dynamic>.from(jsonDecode(row['fields'] as String)),
    previous: Map<String, dynamic>.from(jsonDecode(row['previous'] as String)),
    revision: row['revision'] as int,
    error: row['error'] as String?,
  );

  Future<void> save(
    String owner,
    String key,
    Map<String, dynamic> fields, {
    Map<String, dynamic> previous = const {},
  }) async {
    final db = await _db(owner);
    await db.transaction((tx) async {
      final rows = await tx.query(
        'pending_settings',
        where: 'key=?',
        whereArgs: [key],
      );
      final old = rows.isEmpty ? null : _decode(rows.single);
      // A refused change was already taken back: start over from here.
      final waiting = old == null || old.refused ? null : old;
      final now = DateTime.now().microsecondsSinceEpoch;
      await tx.rawInsert(
        'INSERT OR REPLACE INTO pending_settings'
        '(key,fields,previous,revision,error) VALUES(?,?,?,?,NULL)',
        [
          key,
          jsonEncode({...?waiting?.fields, ...fields}),
          // The oldest value wins: it is what the server still has.
          jsonEncode({...previous, ...?waiting?.previous}),
          old == null || now > old.revision ? now : old.revision + 1,
        ],
      );
    });
    changes.value++;
  }

  Future<PendingSetting?> read(String owner, String key) async {
    final rows = await (await _db(
      owner,
    )).query('pending_settings', where: 'key=?', whereArgs: [key]);
    return rows.isEmpty ? null : _decode(rows.single);
  }

  Future<List<PendingSetting>> list(String owner) async => [
    for (final row in await (await _db(
      owner,
    )).query('pending_settings', orderBy: 'revision'))
      _decode(row),
  ];

  /// Forgets a sent change, unless it was changed again meanwhile.
  Future<void> sent(String owner, PendingSetting item) async {
    await (await _db(owner)).delete(
      'pending_settings',
      where: 'key=? AND revision=?',
      whereArgs: [item.key, item.revision],
    );
    changes.value++;
  }

  /// Keeps a refused change with its [reason]; it is not sent again. Returns
  /// false when it was changed again meanwhile.
  Future<bool> refuse(String owner, PendingSetting item, String reason) async {
    final count = await (await _db(owner)).update(
      'pending_settings',
      {'error': reason},
      where: 'key=? AND revision=?',
      whereArgs: [item.key, item.revision],
    );
    changes.value++;
    return count > 0;
  }

  Future<void> forget(String owner, String key) async {
    await (await _db(
      owner,
    )).delete('pending_settings', where: 'key=?', whereArgs: [key]);
    changes.value++;
  }
}
