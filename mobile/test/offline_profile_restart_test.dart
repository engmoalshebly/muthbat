import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:muthbat/core/config/supabase_config.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/database/pending_settings.dart';
import 'package:muthbat/core/sync/settings_sync.dart';
import 'package:muthbat/core/sync/sync_engine.dart';
import 'package:muthbat/features/auth/presentation/controllers/auth_controller.dart'
    as app;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _user = 'f3400000-0000-0000-0000-000000000001';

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
      'phone': '+12025550173',
      'created_at': '2026-01-01T00:00:00Z',
      'app_metadata': <String, Object>{},
      'user_metadata': {'display_name': 'قديم', 'user_type': 'customer'},
    },
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'a profile edited offline survives a restart and an old server read',
    () async {
      SharedPreferences.setMockInitialValues({});
      sqfliteFfiInit();
      AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
      final folder = await Directory.systemTemp.createTemp('muthbat-profile-');
      await databaseFactoryFfi.setDatabasesPath(folder.path);
      var refuseWrites = true;
      final writes = <Map<String, dynamic>>[];
      await Supabase.initialize(
        url: 'http://localhost:54321',
        anonKey: 'test-key',
        authOptions: const FlutterAuthClientOptions(
          autoRefreshToken: false,
          detectSessionInUri: false,
          localStorage: EmptyLocalStorage(),
        ),
        httpClient: MockClient((request) async {
          http.Response reply(Object? body) => http.Response.bytes(
            utf8.encode(jsonEncode(body)),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
            request: request,
          );
          final path = request.url.pathSegments.last;
          if (path == 'profiles' && request.method == 'PATCH') {
            if (refuseWrites) throw const SocketException('offline');
            writes.add(jsonDecode(request.body) as Map<String, dynamic>);
            return reply([
              {'id': _user},
            ]);
          }
          // Always the old row, as if read before the change arrived.
          if (path == 'profiles') {
            return reply({
              'display_name': 'قديم',
              'city': 'صنعاء',
              'customer_display_name': 'قديم',
              'customer_city': 'صنعاء',
              'avatar_path': null,
              'user_type': 'customer',
            });
          }
          return reply(<Object>[]);
        }),
      );
      await SyncEngine.instance.pauseAndDrain();
      final db = AppDatabase.instance;
      await db.bindAccount(_user);
      await db.saveProfile({
        'id': _user,
        'display_name': 'قديم',
        'city': 'صنعاء',
        'customer_display_name': 'قديم',
        'customer_city': 'صنعاء',
        'user_type': 'customer',
        'updated_at': '2026-01-01T00:00:00Z',
      });
      await db.rememberCustomer();
      SupabaseConfig.cloudReady = true;
      addTearDown(() => SupabaseConfig.cloudReady = false);

      // No session: the account opens from this device.
      final offline = app.AuthController();
      await offline.ready;
      expect(offline.state.status, app.AuthStatus.localOnly);
      expect(offline.state.customerCity, 'صنعاء');
      expect(
        await offline.updateCustomerProfile(
          customerDisplayName: 'اسم جديد',
          customerCity: '',
        ),
        isNull,
      );
      expect(offline.state.customerDisplayName, 'اسم جديد');
      expect(offline.state.customerCity, isNull);
      offline.dispose();

      final restarted = app.AuthController();
      await restarted.ready;
      expect(restarted.state.status, app.AuthStatus.localOnly);
      expect(restarted.state.customerDisplayName, 'اسم جديد');
      expect(restarted.state.customerCity, isNull);
      restarted.dispose();

      // Signed in, the server still has the old name.
      await Supabase.instance.client.auth.recoverSession(_session());
      final online = app.AuthController();
      await online.ready;
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(online.state.customerDisplayName, 'اسم جديد');
      expect(online.state.customerCity, isNull);
      expect(online.state.displayName, 'قديم');

      refuseWrites = false;
      await SettingsSync.flush(_user);
      expect(writes, [
        {'customer_display_name': 'اسم جديد', 'customer_city': null},
      ]);
      expect(await const PendingSettings().list(_user), isEmpty);
      online.dispose();
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
