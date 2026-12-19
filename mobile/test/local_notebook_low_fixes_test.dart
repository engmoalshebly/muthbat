import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/formatting/arabic_elapsed.dart';
import 'package:muthbat/core/services/push_notification_service.dart';
import 'package:muthbat/features/local_ledger/local_ledger_store.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(sqfliteFfiInit);

  test('elapsed times agree with the number in Arabic', () {
    expect(arabicSince(const Duration(seconds: 20)), 'الآن');
    expect(arabicSince(const Duration(minutes: 1)), 'منذ دقيقة');
    expect(arabicSince(const Duration(minutes: 2)), 'منذ دقيقتين');
    expect(arabicSince(const Duration(minutes: 5)), 'منذ 5 دقائق');
    expect(arabicSince(const Duration(hours: 1)), 'منذ ساعة');
    expect(arabicSince(const Duration(hours: 2)), 'منذ ساعتين');
    expect(arabicSince(const Duration(hours: 13)), 'منذ 13 ساعة');
    expect(arabicSince(const Duration(days: 2)), 'منذ يومين');
    expect(arabicSince(const Duration(days: 4)), 'منذ 4 أيام');
    expect(arabicSince(const Duration(days: 11)), 'منذ 11 يومًا');
  });

  test('the backup reminder is due when the screen warning turns red', () {
    final last = DateTime.utc(2026, 12, 1, 9);
    expect(
      PushNotificationService.backupReminderDue(
        last,
        DateTime.utc(2026, 12, 3),
      ),
      DateTime.utc(2026, 12, 8, 9),
    );
    // Already overdue: the next same time of day, stable across reopenings.
    final morning = PushNotificationService.backupReminderDue(
      last,
      DateTime.utc(2026, 12, 20, 7),
    );
    final later = PushNotificationService.backupReminderDue(
      last,
      DateTime.utc(2026, 12, 20, 8, 59),
    );
    expect(morning, DateTime.utc(2026, 12, 20, 9));
    expect(later, morning);
  });

  test('a backup password opens with Arabic or Latin digits', () async {
    final folder = await Directory.systemTemp.createTemp('notebook-digits-');
    final source = LocalLedgerStore(
      factory: databaseFactoryFfi,
      databasePath: '${folder.path}/a.db',
    );
    await source.create('دكان', 'YER');
    final copy = await source.backupAll(password: 'sirr١٢٣٤٥٦');
    final target = LocalLedgerStore(
      factory: databaseFactoryFfi,
      databasePath: '${folder.path}/b.db',
    );
    expect(await target.restore(copy.text, password: 'sirr123456'), 1);
    await (await source.database).close();
    await (await target.database).close();
  });

  test('a file with two customers of the same name is refused', () async {
    final store = LocalLedgerStore(
      factory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    await store.create('دكان', 'YER');
    await store.record(
      customerName: 'سالم',
      type: 'debt',
      amount: '5',
      description: 'قيد',
    );
    final doc = (await store.current())!;
    final customer = (doc['customers'] as List).single as Map;
    (doc['customers'] as List).add({
      ...customer,
      'id': 'd1950000-0000-0000-0000-00000000000d',
      'name': ' سالم ',
    });
    final payload = jsonEncode(doc);
    final file = jsonEncode({
      'format': 'muthbat-notebook',
      'version': 1,
      'payload': payload,
      'sha256': sha256.convert(utf8.encode(payload)).toString(),
    });
    expect(
      () => LocalLedgerStore.decodeBackup(file),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('بالاسم نفسه'),
        ),
      ),
    );
    await (await store.database).close();
  });
}
