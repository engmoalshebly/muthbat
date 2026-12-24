import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/database/pending_settings.dart';
import 'package:muthbat/core/database/saved_pages.dart';
import 'package:muthbat/core/sync/settings_sync.dart';
import 'package:muthbat/features/merchant/data/settings_pages.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _user = 'f3200000-0000-0000-0000-000000000001';
const _biz = 'f3200000-0000-0000-0000-0000000000b1';
const _rule = 'f3200000-0000-0000-0000-0000000000c1';

String _session() {
  String enc(Object v) =>
      base64Url.encode(utf8.encode(jsonEncode(v))).replaceAll('=', '');
  final exp = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
  return jsonEncode({
    'access_token':
        '${enc({'alg': 'HS256', 'typ': 'JWT'})}.${enc({'sub': _user, 'exp': exp})}.test',
    'refresh_token': 'test-refresh',
    'expires_in': 3600,
    'expires_at': exp,
    'token_type': 'bearer',
    'user': {
      'id': _user,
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
  final db = AppDatabase.instance;
  const store = PendingSettings();
  final calls = <http.Request>[];
  late Future<http.Response> Function(http.Request) answer;
  late SupabaseClient client;

  http.Response json(Object? body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    final folder = await Directory.systemTemp.createTemp('muthbat-settings-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
    client = SupabaseClient(
      'http://localhost:54321',
      'test-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        calls.add(request);
        final response = await answer(request);
        return http.Response.bytes(
          response.bodyBytes,
          response.statusCode,
          headers: response.headers,
          request: request,
        );
      }),
    );
    await client.auth.recoverSession(_session());
  });

  setUp(() async {
    await db.bindAccount(_user);
    for (final item in await store.list(_user)) {
      await store.forget(_user, item.key);
    }
    await db.saveProfile({
      'id': _user,
      'display_name': 'قديم',
      'city': 'صنعاء',
      'user_type': 'merchant',
      'updated_at': '2026-01-01T00:00:00Z',
    });
    calls.clear();
    answer = (_) async => json([
      {'id': _user},
    ]);
  });

  Future<String?> rename(String name) => SettingsSync.saveAndSend(
    _user,
    SettingsSync.profileKey,
    {'display_name': name, 'city': null},
    previous: {'display_name': 'قديم', 'city': 'صنعاء'},
    saved: () =>
        db.updateProfileFields(_user, {'display_name': name, 'city': null}),
  );

  test('a change made offline waits, then is sent once', () async {
    expect(await rename('جديد'), isNull);
    expect((await db.getProfile(_user))?['display_name'], 'جديد');
    expect((await db.getProfile(_user))?['city'], isNull);
    expect(await store.read(_user, SettingsSync.profileKey), isNotNull);

    answer = (_) async => throw const SocketException('offline');
    await SettingsSync.flush(_user, client: client);
    expect(
      (await store.read(_user, SettingsSync.profileKey))?.refused,
      isFalse,
    );

    answer = (_) async => json([
      {'id': _user},
    ]);
    calls.clear();
    await SettingsSync.flush(_user, client: client);
    await SettingsSync.flush(_user, client: client);
    expect(calls, hasLength(1));
    expect(jsonDecode(calls.single.body), {
      'display_name': 'جديد',
      'city': null,
    });
    expect(await store.read(_user, SettingsSync.profileKey), isNull);
  });

  test('a server fault keeps the change waiting', () async {
    await rename('جديد');
    answer = (_) async => json({'message': 'busy', 'code': '57014'}, 503);
    await SettingsSync.flush(_user, client: client);
    expect(
      (await store.read(_user, SettingsSync.profileKey))?.refused,
      isFalse,
    );
    expect((await db.getProfile(_user))?['display_name'], 'جديد');
  });

  test('a refused change is taken back, explained and not repeated', () async {
    await rename('جديد');
    answer = (_) async => json(<Object>[]);
    await SettingsSync.flush(_user, client: client);
    final item = await store.read(_user, SettingsSync.profileKey);
    expect(item?.error, isNotEmpty);
    expect((await db.getProfile(_user))?['display_name'], 'قديم');
    expect((await db.getProfile(_user))?['city'], 'صنعاء');
    calls.clear();
    await SettingsSync.flush(_user, client: client);
    expect(calls, isEmpty);
  });

  test(
    'a change made while sending is sent after it',
    () async {
      await rename('أول');
      var first = true;
      answer = (_) async {
        if (first) {
          first = false;
          await rename('ثان');
        }
        return json([
          {'id': _user},
        ]);
      };
      // The edit joins the running flush without a client of its own.
      await SettingsSync.flush(_user, client: client);
      await SettingsSync.flush(_user, client: client);
      expect(jsonDecode(calls.last.body)['display_name'], 'ثان');
      expect(await store.read(_user, SettingsSync.profileKey), isNull);
      expect((await db.getProfile(_user))?['display_name'], 'ثان');
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test('reminder settings: edited offline, kept, sent, not reverted', () async {
    expect(await AutomationPage.saved(_biz), isNull, reason: 'never read');
    final server = {
      'business_automation_settings': {'business_id': _biz, 'allow_push': true},
      'automation_rules': [
        {
          'id': _rule,
          'business_id': _biz,
          'trigger_type': 'on_due',
          'offset_days': 0,
          'is_active': true,
        },
      ],
    };
    answer = (r) async => r.method == 'GET'
        ? json(server[r.url.pathSegments.last])
        : json([
            {'id': _rule},
          ]);
    await AutomationPage.refresh(client, _biz);
    await store.save(_user, SettingsSync.automationKey(_biz), {
      'allow_push': false,
    });
    await store.save(_user, SettingsSync.ruleKey(_rule), {
      'is_active': false,
      'business_id': _biz,
    });
    const added = 'f3200000-0000-0000-0000-0000000000c2';
    await store.save(_user, SettingsSync.ruleKey(added), {
      SettingsSync.newRule: true,
      'business_id': _biz,
      'rule_key': 'default_before_due',
      'trigger_type': 'before_due',
      'offset_days': 1,
      'message_template': 'تذكير',
      'is_active': true,
    });
    Future<void> check() async {
      final page = (await AutomationPage.saved(_biz))!;
      expect(page.settings?['allow_push'], isFalse);
      expect(page.rules, hasLength(2));
      expect(page.rules.first['is_active'], isFalse);
      expect(page.rules.last['trigger_type'], 'before_due');
      expect(page.refusals, isEmpty);
    }

    await check();
    // The insert was stored by an earlier try whose answer was lost.
    answer = (r) async =>
        r.method == 'POST' && r.url.path.endsWith('automation_rules')
        ? json({'message': 'duplicate key', 'code': '23505'}, 409)
        : json([
            {'id': _rule},
          ]);
    calls.clear();
    await SettingsSync.flush(_user, client: client);
    expect(await store.list(_user), isEmpty);
    expect(
      calls.where((r) => r.body.contains(SettingsSync.newRule)),
      isEmpty,
      reason: 'the device mark never reaches the server',
    );
    await check();
  });

  test('a refused rule is listed with its reason', () async {
    await SavedPages.write(_user, 'automation:$_biz', {
      'settings': null,
      'rules': [
        {'id': _rule, 'business_id': _biz, 'is_active': true},
      ],
    });
    await store.save(_user, SettingsSync.ruleKey(_rule), {
      'is_active': false,
      'business_id': _biz,
    });
    answer = (_) async => json(<Object>[]);
    await SettingsSync.flush(_user, client: client);
    final page = (await AutomationPage.saved(_biz))!;
    expect(page.rules.single['is_active'], isTrue);
    expect(page.refusals.single.$2, isNotEmpty);
  });

  test('another account neither sees nor sends the change', () async {
    await rename('جديد');
    const other = 'f3200000-0000-0000-0000-000000000002';
    await db.bindAccount(other);
    calls.clear();
    await SettingsSync.flush(_user, client: client);
    await SettingsSync.flush(other, client: client);
    expect(calls, isEmpty);
    expect(await store.list(other), isEmpty);
  });
}
