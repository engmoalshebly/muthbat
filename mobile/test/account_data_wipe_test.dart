import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('deleting an account wipes only that account from the device', () async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    final folder = await Directory.systemTemp.createTemp('account-wipe-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
    final store = AppDatabase.instance;
    const deleted = 'a1950000-0000-4000-8000-000000000001';
    const kept = 'a1950000-0000-4000-8000-000000000002';

    for (final account in [kept, deleted]) {
      await store.bindAccount(account);
      await store.enqueueMutation(
        commandType: 'generate_statement',
        payload: const {},
      );
    }
    List<String> files() => folder
        .listSync()
        .map((entry) => entry.uri.pathSegments.last)
        .where((name) => name.contains('_account_'))
        .toList();
    expect(files().where((name) => name.contains(deleted)), isNotEmpty);

    await store.deleteAccountData(deleted);

    expect(store.accountId, isNull);
    expect(files().where((name) => name.contains(deleted)), isEmpty);
    expect(files().where((name) => name.contains(kept)), isNotEmpty);

    // The other account is untouched, and the deleted id starts empty again.
    await store.bindAccount(kept);
    expect(await store.getPendingMutationsCount(), 1);
    await store.bindAccount(deleted);
    expect(await store.getPendingMutationsCount(), 0);

    await store.lockAccount();

    // A pre-account database is removed only when it belongs to the deleted
    // account; another person's legacy data is left alone.
    Future<void> writeLegacy(String profileId) async {
      final legacy = await databaseFactoryFfi.openDatabase(
        '${folder.path}/muthbat_offline_ledger.db',
      );
      await legacy.execute(
        'CREATE TABLE IF NOT EXISTS local_profiles (id TEXT PRIMARY KEY)',
      );
      await legacy.delete('local_profiles');
      await legacy.insert('local_profiles', {'id': profileId});
      await legacy.close();
    }

    final legacyFile = File('${folder.path}/muthbat_offline_ledger.db');
    await writeLegacy(kept);
    await store.deleteAccountData(deleted);
    expect(await legacyFile.exists(), isTrue);
    await writeLegacy(deleted);
    await store.deleteAccountData(deleted);
    expect(await legacyFile.exists(), isFalse);

    await folder.delete(recursive: true);
  });
}
