import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:muthbat/core/services/network_status.dart';
import 'package:muthbat/features/local_ledger/local_ledger_store.dart';
import 'package:muthbat/features/local_ledger/notebook_cloud_backup.dart';
import 'package:muthbat/features/local_ledger/notebook_cloud_backup_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _alice = 'a6600000-0000-0000-0000-00000000000a';
const _bob = 'b6600000-0000-0000-0000-00000000000b';

String _session(String user) {
  String enc(Object v) =>
      base64Url.encode(utf8.encode(jsonEncode(v))).replaceAll('=', '');
  final exp = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
  return jsonEncode({
    'access_token':
        '${enc({'alg': 'HS256', 'typ': 'JWT'})}.${enc({'sub': user, 'exp': exp})}.test',
    'refresh_token': 'test-refresh',
    'expires_in': 3600,
    'expires_at': exp,
    'token_type': 'bearer',
    'user': {
      'id': user,
      'aud': 'authenticated',
      'role': 'authenticated',
      'created_at': '2026-01-01T00:00:00Z',
      'app_metadata': <String, Object>{},
      'user_metadata': <String, Object>{},
    },
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory folder;
  late LocalLedgerStore store;
  late SupabaseClient client;
  late NotebookCloudBackup backup;
  var count = 0;
  final saves = <Map<String, dynamic>>[];
  http.Response? refusal;
  var offline = false;

  http.Response json(Object? body, [int status = 200]) => http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    status,
    headers: {'content-type': 'application/json'},
  );

  setUpAll(() async {
    sqfliteFfiInit();
    folder = await Directory.systemTemp.createTemp('notebook-cloud-');
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    NetworkStatus.debugOnline = () async => !offline;
    saves.clear();
    refusal = null;
    offline = false;
    client = SupabaseClient(
      'http://localhost:54321',
      'test-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        if (offline) throw const SocketException('offline');
        http.Response answer;
        if (request.url.path.endsWith('my_notebook_backups')) {
          answer = json([
            for (final (i, save) in saves.indexed)
              {
                'id': 'c6600000-0000-0000-0000-00000000000$i',
                'device_id': save['deviceId'],
                'device_name': save['deviceName'],
                'saved_at': '2026-12-24T08:00:00Z',
                'notebook_count': save['notebookCount'],
                'entry_count': save['entryCount'],
                'size_bytes': 10,
              },
          ]);
        } else if (request.url.path.endsWith('delete_my_notebook_backups')) {
          saves.clear();
          answer = json(1);
        } else {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          if (refusal != null) {
            answer = refusal!;
          } else if (body['action'] == 'save') {
            saves.add(body);
            answer = json({'savedAt': '2026-12-24T08:00:00Z'});
          } else {
            answer = json({
              'content': saves.last['content'],
              'fingerprint': saves.last['fingerprint'],
            });
          }
        }
        return http.Response.bytes(
          answer.bodyBytes,
          answer.statusCode,
          headers: answer.headers,
          request: request,
        );
      }),
    );
    await client.auth.recoverSession(_session(_alice));
    store = LocalLedgerStore(
      factory: databaseFactoryFfi,
      databasePath: '${folder.path}/cloud-${count++}.db',
      viewer: () => client.auth.currentUser?.id,
    );
    backup = NotebookCloudBackup(store: store, client: client);
  });

  tearDown(() async => (await store.database).close());

  Future<void> debt(String amount) => store.record(
    customerName: 'سالم $amount',
    type: 'debt',
    amount: amount,
    description: 'قيد',
  );

  test('nothing leaves the phone until it is turned on', () async {
    await store.create('الدكان', 'YER');
    await debt('10');
    await backup.runQuietly(_alice);
    expect(await backup.backUp(), CloudBackupOutcome.skipped);
    expect(saves, isEmpty);
  });

  test('an empty notebook is not sent over a good copy', () async {
    await store.create('الدكان', 'YER');
    await backup.enable();
    expect(await backup.backUp(), CloudBackupOutcome.nothingToSave);
    expect(saves, isEmpty);
  });

  test(
    'a copy is sent once per change and restores on another phone',
    () async {
      await store.create('الدكان', 'YER');
      await debt('10');
      await backup.enable();
      expect(await backup.backUp(), CloudBackupOutcome.saved);
      expect(await backup.backUp(), CloudBackupOutcome.upToDate);
      expect((await store.backupStatus()).hasUnbackedChanges, isFalse);
      await debt('5');
      expect((await store.backupStatus()).hasUnbackedChanges, isTrue);
      expect(await backup.backUp(), CloudBackupOutcome.saved);
      expect(saves, hasLength(2));
      expect(saves.last['entryCount'], 2);
      expect(saves.last['notebookCount'], 1);

      final other = LocalLedgerStore(
        factory: databaseFactoryFfi,
        databasePath: '${folder.path}/other-${count++}.db',
        viewer: () => _alice,
      );
      final result = await NotebookCloudBackup(
        store: other,
        client: client,
      ).restore('c6600000-0000-0000-0000-000000000001');
      expect(result.added, 1);
      expect((await other.current())!['entries'], hasLength(2));
      await (await other.database).close();
    },
  );

  test('an older copy opens beside the changed notebook and says so', () async {
    await store.create('الدكان', 'YER');
    await debt('10');
    await backup.enable();
    expect(await backup.backUp(), CloudBackupOutcome.saved);
    await backup.disable();
    const copy = 'c6600000-0000-0000-0000-000000000001';
    expect((await backup.restore(copy)).added, 0, reason: 'nothing differs');
    await debt('5');
    expect((await backup.restore(copy)).added, 1);
    expect(await store.notebooks(), hasLength(2));
    expect((await store.current())!['entries'], hasLength(1));
    expect((await backup.restore(copy)).added, 0, reason: 'already opened');
    expect(await store.notebooks(), hasLength(2));
  });

  test('another account on the same phone sends nothing', () async {
    await store.create('الدكان', 'YER');
    await debt('10');
    await backup.enable();
    await client.auth.recoverSession(_session(_bob));
    expect((await backup.state()).enabled, isFalse);
    expect(await backup.backUp(), CloudBackupOutcome.skipped);
    expect(saves, isEmpty);
  });

  test('a lost connection is not kept as an error, a refusal is', () async {
    await store.create('الدكان', 'YER');
    await debt('10');
    await backup.enable();
    offline = true;
    await expectLater(backup.backUp(), throwsA(anything));
    expect((await backup.state()).error, isNull);
    expect((await store.backupStatus()).hasUnbackedChanges, isTrue);
    offline = false;
    refusal = json({
      'error': {'code': 'backup_too_large', 'message': 'x'},
    }, 413);
    await expectLater(backup.backUp(), throwsA(anything));
    expect((await backup.state()).error, contains('أكبر'));
    expect((await store.backupStatus()).hasUnbackedChanges, isTrue);
    refusal = null;
    await backup.backUp();
    expect((await backup.state()).error, isNull);
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: NotebookCloudBackupScreen(
            backup: backup,
            onSignIn: () async {},
          ),
        ),
      ),
    );
    await settle(tester);
  }

  testWidgets('turning it on asks first, then saves and lists the copy', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await store.create('الدكان', 'YER');
      await debt('10');
    });
    await open(tester);
    expect(find.text('لا توجد نسخ في حسابك بعد.'), findsOneWidget);
    await tester.tap(find.byType(Switch));
    await settle(tester);
    expect(find.textContaining('أسماء العملاء وأرقامهم'), findsOneWidget);
    expect(saves, isEmpty);
    await tester.tap(find.widgetWithText(FilledButton, 'تفعيل'));
    await settle(tester);
    await settle(tester);
    expect(saves, hasLength(1));
    expect(find.textContaining('هذا الجهاز، دفتر واحد، 1 حركة'), findsOne);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('offline shows a quiet note and no error', (tester) async {
    offline = true;
    await open(tester);
    expect(find.textContaining('عند توفر الإنترنت'), findsOneWidget);
    expect(find.textContaining('تعذر'), findsNothing);
  });
}
