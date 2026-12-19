import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../features/local_ledger/local_ledger_store.dart';
import '../config/supabase_config.dart';
import '../database/app_database.dart';

/// Erases everything this app keeps on this device: the device notebooks,
/// every account's local copy and unsent operations, the stored keys and
/// session, the app lock and the preferences. It is what "clear app data"
/// does on Android, and the only way to get it on iOS, where the Keychain
/// even survives uninstalling.
///
/// Used only when the app lock PIN is forgotten and no account can verify
/// the person. Data already on the server is not touched.
Future<void> wipeThisDevice() async {
  Future<void> attempt(Future<void> Function() step) async {
    try {
      await step();
    } catch (_) {
      // Erase as much as possible; one failing step must not stop the rest.
    }
  }

  await attempt(() => AppDatabase.instance.lockAccount());
  await attempt(() => LocalLedgerStore.instance.close());
  if (SupabaseConfig.cloudReady) {
    await attempt(
      () => Supabase.instance.client.auth.signOut(scope: SignOutScope.local),
    );
  }
  await attempt(() async {
    final directory = Directory(await getDatabasesPath());
    if (!await directory.exists()) return;
    await for (final entity in directory.list()) {
      // Every database of this app is named muthbat_…; other files there
      // (iOS keeps them in Documents) are left alone.
      if (entity is File && p.basename(entity.path).startsWith('muthbat')) {
        await entity.delete();
      }
    }
  });
  await attempt(() async {
    final support = await getApplicationSupportDirectory();
    if (!await support.exists()) return;
    await for (final entity in support.list()) {
      await entity.delete(recursive: true);
    }
  });
  await attempt(() async {
    final temp = await getTemporaryDirectory();
    if (!await temp.exists()) return;
    await for (final entity in temp.list()) {
      await entity.delete(recursive: true);
    }
  });
  await attempt(
    () => const FlutterSecureStorage(
      aOptions: AndroidOptions(resetOnError: false),
    ).deleteAll(),
  );
  await attempt(
    () => const FlutterSecureStorage(
      aOptions: AndroidOptions(
        storageNamespace: 'muthbat_supabase_auth',
        resetOnError: false,
      ),
      iOptions: IOSOptions(accountName: 'muthbat.supabase.auth'),
      mOptions: MacOsOptions(accountName: 'muthbat.supabase.auth'),
    ).deleteAll(),
  );
  await attempt(() async => (await SharedPreferences.getInstance()).clear());
}
