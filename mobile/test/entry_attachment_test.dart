import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/features/merchant/data/entry_attachment_repository.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_model.dart';
import 'package:muthbat/features/merchant/presentation/widgets/entry_attachment_section.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const owner = 'f2400000-0000-0000-0000-000000000001';
  const business = 'f2400000-0000-0000-0000-000000000002';
  const customer = 'f2400000-0000-0000-0000-000000000003';
  const request = 'f2400000-0000-0000-0000-0000000000a1';
  const serverId = 'f2400000-0000-0000-0000-0000000000a2';
  final store = AppDatabase.instance;
  late Directory folder;
  late SupabaseClient client;
  late EntryAttachmentRepository repository;
  final calls = <String>[];
  var linked = true;
  var online = true;

  Map<String, dynamic> row({String? attachment}) => {
    'id': 'entry-$request',
    'business_id': business,
    'business_customer_id': customer,
    'entry_type': 'debt',
    'direction': 'debit',
    'amount': 100,
    'currency_code': 'YER',
    'description': 'With a photo',
    'occurred_at': '2026-12-19T00:00:00Z',
    'client_request_id': request,
    'sync_status': 'pending_insert',
    'created_at': '2026-12-19T00:00:00Z',
    'attachment_path': attachment,
  };

  Future<void> download({bool complete = false}) =>
      store.applyMerchantSnapshot(business, [
        {
          'kind': 'entry',
          // The server row carries no trace of the document.
          'payload': {...row(), 'id': serverId, 'attachment_url': null}
            ..remove('attachment_path')
            ..remove('sync_status'),
        },
      ], complete: complete);

  Future<LedgerEntryModel> entry() async =>
      LedgerEntryModel.fromMap((await store.getLedgerEntries(customer)).single);

  Future<String> recordWithPhoto() async {
    final photo = File('${folder.path}/photo.jpg')..writeAsBytesSync([1, 2, 3]);
    final kept = await store.persistAttachment(photo.path);
    await store.saveLedgerEntryOptimistic(
      entry: row(attachment: kept),
      commandType: 'create_ledger_entry',
      payload: {'p_client_request_id': request},
    );
    await store.finishAttachmentSave(kept, saved: true);
    return kept;
  }

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    folder = await Directory.systemTemp.createTemp('entry-attachment-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
    await store.bindAccount(owner);
    client = SupabaseClient(
      'https://example.test',
      'test-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        http.Response respond(Object? data) => http.Response(
          jsonEncode(data),
          200,
          headers: {'content-type': 'application/json'},
          request: request,
        );
        final path = request.url.path;
        if (path.endsWith('/token')) {
          String encode(Object value) => base64Url
              .encode(utf8.encode(jsonEncode(value)))
              .replaceAll('=', '');
          return respond({
            'access_token':
                '${encode({'alg': 'HS256', 'typ': 'JWT'})}.${encode({'sub': owner, 'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600})}.test',
            'refresh_token': 'test-refresh',
            'token_type': 'bearer',
            'expires_in': 3600,
            'user': {
              'id': owner,
              'aud': 'authenticated',
              'role': 'authenticated',
              'created_at': '2026-01-01T00:00:00Z',
              'app_metadata': {},
              'user_metadata': {},
            },
          });
        }
        if (!online) throw const SocketException('offline');
        calls.add(path);
        if (path.endsWith('/ledger_entry_files')) {
          expect(request.url.queryParameters['entry_id'], 'eq.$serverId');
          return respond([
            if (linked)
              {
                'files': {
                  'bucket_id': 'ledger-documents',
                  'object_path': 'ledger_entry/$serverId/photo.png',
                  'mime_type': 'image/png',
                },
              },
          ]);
        }
        if (path.contains('/object/sign/')) {
          return respond({
            'signedURL':
                '/object/sign/ledger-documents/ledger_entry/$serverId/photo.png?token=t',
          });
        }
        return http.Response.bytes([9, 8, 7], 200, request: request);
      }),
    );
    await client.auth.signInWithPassword(
      email: 'photo@example.test',
      password: 'password',
    );
    repository = EntryAttachmentRepository(client: client);
  });
  tearDownAll(() async {
    await store.lockAccount();
    await client.dispose();
  });

  setUp(() async {
    calls.clear();
    linked = online = true;
    final db = await store.database;
    await db.delete('offline_mutations_queue');
    await db.delete('local_ledger_entries');
    await db.delete('local_id_map');
  });

  for (final complete in [false, true]) {
    test('a photo stays after a download, complete: $complete', () async {
      final kept = await recordWithPhoto();
      await store.reconcileEntryId(
        localId: 'entry-$request',
        serverId: serverId,
      );
      await store.removeMutation(request);
      await download(complete: complete);
      await store.pruneOrphanAttachments();

      expect((await entry()).syncStatus, 'synced');
      expect((await entry()).attachmentPath, kept);
      expect(File(kept).existsSync(), isTrue);
      expect(await repository.load(await entry()), kept);
      expect(calls, isEmpty);
    });
  }

  test('and when the server answer to saving it was lost', () async {
    final kept = await recordWithPhoto();
    await download();
    expect((await entry()).id, serverId);
    expect((await entry()).attachmentPath, kept);
  });

  test('a photo this device does not have is downloaded once', () async {
    await download();
    final stale = await entry();
    expect(stale.attachmentPath, isNull);

    final path = (await repository.load(stale))!;
    expect(File(path).readAsBytesSync(), [9, 8, 7]);
    expect(path, endsWith('.png'));
    expect(
      calls.last,
      endsWith('/object/ledger-documents/ledger_entry/$serverId/photo.png'),
    );
    await store.pruneOrphanAttachments();
    expect(File(path).existsSync(), isTrue);

    calls.clear();
    expect(await repository.load(stale), path);
    expect(calls, isEmpty);

    // A copy removed by the system is fetched again.
    File(path).deleteSync();
    expect(File((await repository.load(stale))!).existsSync(), isTrue);
    expect(calls, hasLength(2));
  });

  test('no document, an unreachable server and a lost one differ', () async {
    await download();
    linked = false;
    expect(await repository.load(await entry()), isNull);

    online = false;
    await expectLater(
      repository.load(await entry()),
      throwsA(isNot(isA<AttachmentUnavailable>())),
    );

    online = true;
    final db = await store.database;
    await db.update('local_ledger_entries', {'attachment_path': 'gone.jpg'});
    await expectLater(
      repository.load(await entry()),
      throwsA(isA<AttachmentUnavailable>()),
    );
  });

  test('a customer reads the document by a temporary address', () async {
    final url = await repository.remoteUrl(serverId);
    expect(url, startsWith('https://example.test/storage/v1/object/sign/'));
    expect(Uri.parse(url!).path, endsWith('/photo.png'));
    // Nothing is written on the device for an entry it does not hold.
    expect(
      calls.any((path) => path.contains('/object/ledger-documents/')),
      isFalse,
    );

    linked = false;
    expect(await repository.remoteUrl(serverId), isNull);

    online = false;
    await expectLater(repository.remoteUrl(serverId), throwsA(anything));
  });

  testWidgets('a failed check offers another try, not "no document"', (
    tester,
  ) async {
    var tries = 0;
    const model = LedgerEntryModel(
      id: serverId,
      businessId: business,
      businessCustomerId: customer,
      entryType: 'debt',
      direction: 'debit',
      amount: 1,
      currencyCode: 'YER',
      description: '',
      occurredAt: '2026-12-19T00:00:00Z',
      clientRequestId: request,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EntryAttachmentSection(
            entry: model,
            load: (_) async {
              if (tries++ == 0) throw const SocketException('offline');
              return null;
            },
          ),
        ),
      ),
    );
    expect(find.text('جارٍ تحميل المرفق...'), findsOneWidget);
    await tester.pump();
    expect(find.text('لا يوجد مرفق لهذه العملية'), findsNothing);
    await tester.tap(find.text('إعادة المحاولة'));
    await tester.pump();
    await tester.pump();
    expect(tries, 2);
    expect(find.text('لا يوجد مرفق لهذه العملية'), findsOneWidget);
  });
}
