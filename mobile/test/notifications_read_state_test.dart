import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/features/notifications/notification_repository.dart';
import 'package:muthbat/features/notifications/notifications_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show FlutterAuthClientOptions, Supabase;

void main() {
  test('notification text shows amounts the way the app does', () {
    expect(
      readableNotificationText('تم تسجيل دين بمبلغ SAR 200.0000. راجع حسابك.'),
      'تم تسجيل دين بمبلغ \u2066200\u2069 ر.س. راجع حسابك.',
    );
    expect(
      readableNotificationText('تم تسجيل دين بمبلغ 200.0000 SAR. راجع حسابك.'),
      'تم تسجيل دين بمبلغ \u2066200\u2069 ر.س. راجع حسابك.',
    );
    // The server groups thousands; "2,000 YER" was once shown as "2,0 ر.ي".
    expect(
      readableNotificationText('بمبلغ 2,000 YER. راجع حسابك.'),
      'بمبلغ \u20662,000\u2069 ر.ي. راجع حسابك.',
    );
    expect(
      readableNotificationText('بمبلغ 1,010,050 SAR.'),
      'بمبلغ \u20661,010,050\u2069 ر.س.',
    );
    expect(readableNotificationText('لديك تحديث جديد'), 'لديك تحديث جديد');
  });

  testWidgets('opening a notification shows it as read and updates the count', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    const owner = 'f1950000-0000-0000-0000-000000000077';
    await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp('notice-read-');
      await databaseFactoryFfi.setDatabasesPath(directory.path);
      await Supabase.initialize(
        url: 'https://example.test',
        publishableKey: 'test-key',
        authOptions: const FlutterAuthClientOptions(
          autoRefreshToken: false,
          persistSession: false,
          detectSessionInUri: false,
        ),
        httpClient: MockClient((_) async => throw const SocketException('x')),
      );
      await AppDatabase.instance.bindAccount(owner);
      final now = DateTime.now().toUtc();
      await NotificationRepository().merge(owner, [
        for (final (id, title) in [('n1', 'تنبيه أول'), ('n2', 'تنبيه ثان')])
          {
            'id': id,
            'user_id': owner,
            'title': title,
            'body': 'نص $title',
            'created_at': now.toIso8601String(),
            'read_at': null,
            'data': {'workspace': 'customer'},
          },
      ]);
    });

    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(home: NotificationsScreen(workspace: 'customer')),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    // Database writes run on real time, which is slower on CI runners than
    // locally: keep pumping until the screen shows [finder] [count] times.
    Future<void> settleUntil(Finder finder, int count) async {
      for (var i = 0; i < 60; i++) {
        if (finder.evaluate().length == count) return;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await settle();
    expect(find.text('غير المقروءة (2)'), findsOneWidget);
    expect(find.byKey(const ValueKey('unread-dot')), findsNWidgets(2));

    await tester.tap(find.text('تنبيه أول'));
    await settle();
    // The notice opens in a sheet; close it and look at the list again.
    expect(find.text('نص تنبيه أول'), findsNWidgets(2));
    await tester.tapAt(const Offset(10, 10));
    await settle();
    await settleUntil(find.byKey(const ValueKey('unread-dot')), 1);

    expect(find.text('غير المقروءة (1)'), findsOneWidget);
    expect(find.byKey(const ValueKey('unread-dot')), findsOneWidget);
    final stored = await tester.runAsync(
      () => NotificationRepository().unread(owner, 'customer'),
    );
    expect(stored, 1);

    await tester.tap(find.byTooltip('تحديد الكل كمقروء'));
    await settle();
    await settleUntil(find.byKey(const ValueKey('unread-dot')), 0);
    expect(find.byKey(const ValueKey('unread-dot')), findsNothing);
    expect(find.text('غير المقروءة'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    // Realtime waits up to 50s before closing a removed channel.
    await tester.pump(const Duration(seconds: 60));
  });
}
