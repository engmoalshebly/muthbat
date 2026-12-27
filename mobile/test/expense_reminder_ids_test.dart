import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/services/push_notification_service.dart';
import 'package:muthbat/features/expenses/data/expense_reminders.dart';

void main() {
  test('a change never takes away a reminder already on the screen', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    AndroidFlutterLocalNotificationsPlugin.registerWith();

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    // Starting the service also starts cloud messages, which are not used here.
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/firebase_messaging'),
      (_) async => null,
    );

    // The phone: what waits for its time, and what was cancelled.
    final waiting = <int, Map<Object?, Object?>>{};
    final cancelled = <int>[];
    messenger.setMockMethodCallHandler(
      const MethodChannel('dexterous.com/flutter/local_notifications'),
      (call) async {
        switch (call.method) {
          case 'initialize':
            return true;
          case 'pendingNotificationRequests':
            return waiting.values.toList();
          case 'zonedSchedule':
            final request = call.arguments as Map<Object?, Object?>;
            waiting[request['id'] as int] = {
              for (final key in ['id', 'title', 'body', 'payload'])
                key: request[key],
            };
          case 'cancel':
            final id = (call.arguments as Map)['id'] as int;
            cancelled.add(id);
            waiting.remove(id);
        }
        return null;
      },
    );

    final soon = DateTime.now().add(const Duration(days: 1));
    ExpenseReminder notice(int days, String name) =>
        ExpenseReminder(soon.add(Duration(days: days)), 'التزام اليوم', name);
    final rent = notice(0, 'إيجار');
    final power = notice(10, 'كهرباء');
    final water = notice(5, 'ماء');
    var notices = [rent, power];
    final push = PushNotificationService.instance;
    push.expenseReminderSource = () async => notices;
    await push.init();
    await push.syncExpenseReminders();
    int idOf(String name) =>
        waiting.values.singleWhere((r) => r['body'] == name)['id'] as int;
    expect(waiting, hasLength(2));

    // Its time comes: the phone shows it and it waits no more.
    final shown = idOf('إيجار');
    waiting.remove(shown);
    notices = [power];
    await push.syncExpenseReminders();
    // Then a bill is added before the ones waiting.
    notices = [water, power];
    await push.syncExpenseReminders();
    notices = [power];
    await push.syncExpenseReminders();

    expect(cancelled, isNot(contains(shown)));
    expect(waiting.keys, isNot(contains(shown)));
    expect(waiting.values.map((r) => r['body']), ['كهرباء']);
    expect(
      jsonDecode(waiting.values.single['payload'] as String)['type'],
      'expense_reminder',
    );
  });
}
