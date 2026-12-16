import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:muthbat/app/app.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/features/local_ledger/local_ledger_screen.dart';
import 'package:muthbat/features/local_ledger/local_ledger_store.dart';
import 'package:muthbat/features/splash/presentation/screens/welcome_screen.dart';

void main() {
  testWidgets(
    'returning user boots into local notebook without Supabase or an account',
    (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({
        WelcomeScreen.completedKey: true,
      });
      FlutterSecureStorage.setMockInitialValues({});
      sqfliteFfiInit();
      AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
      LocalLedgerStore.debugDatabaseFactory = databaseFactoryFfi;
      await tester.runAsync(() async {
        final folder = await Directory.systemTemp.createTemp(
          'muthbat-boot-test-',
        );
        await databaseFactoryFfi.setDatabasesPath(folder.path);
        await LocalLedgerStore.instance.database;
      });
      await tester.pumpWidget(const ProviderScope(child: MuthbatApp()));

      // Let each asynchronous boot step (including SQLite) run on the real
      // event loop before advancing Flutter's clock for route transitions.
      for (var attempt = 0; attempt < 100; attempt++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 100));
        if (find.byType(LocalLedgerScreen).evaluate().isNotEmpty &&
            !tester.binding.hasScheduledFrame)
          break;
      }
      expect(find.byType(LocalLedgerScreen), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.byType(LocalLedgerScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(
        () async => (await LocalLedgerStore.instance.database).close(),
      );
    },
  );
}
