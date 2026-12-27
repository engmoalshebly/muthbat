import 'package:flutter/foundation.dart';

import '../../features/customer/data/customer_cache.dart';
import 'app_database.dart';

/// The last server answer of a page, kept in the account's encrypted database
/// so the page still opens without internet. Never a source of permissions.
class SavedPages {
  SavedPages._();

  static final _cache = CustomerCache();

  /// [owner] limits the answer to that account; without it the account open
  /// now is meant. A failed read looks like an empty page unless [strict].
  static Future<Map<String, dynamic>?> read(
    String key, {
    String? owner,
    bool strict = false,
  }) async {
    owner ??= AppDatabase.instance.accountId;
    if (owner == null) return null;
    try {
      return await _cache.read(owner, 'page:$key');
    } catch (e) {
      debugPrint('[SavedPages] read $key: ${e.runtimeType}');
      if (strict) rethrow;
      return null;
    }
  }

  /// [owner] is the account the answer was requested for; it is dropped when
  /// another account is open by now.
  static Future<void> write(
    String? owner,
    String key,
    Map<String, dynamic> value,
  ) async {
    if (owner == null) return;
    try {
      await _cache.write(owner, 'page:$key', value);
    } catch (e) {
      debugPrint('[SavedPages] write $key: ${e.runtimeType}');
    }
  }

  static List<Map<String, dynamic>> rows(Object? value) => [
    for (final row in (value as List? ?? const []))
      Map<String, dynamic>.from(row as Map),
  ];
}
