import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const profilesUser = 'f7200000-0000-0000-0000-000000000001';

/// A signed-in client whose server is [answer], over a temporary database.
class ProfilesServer {
  final calls = <http.Request>[];
  late SupabaseClient client;

  /// The same server for someone whose session has ended.
  late SupabaseClient signedOut;
  Future<http.Response> Function(http.Request) answer = (_) async =>
      reply(null);

  static http.Response reply(Object? body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  static http.Response refused() =>
      reply({'message': 'Not authorized', 'code': '42501'}, 403);

  Future<void> start() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    final folder = await Directory.systemTemp.createTemp('muthbat-profiles-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
    client = _client();
    signedOut = _client();
    await client.auth.recoverSession(_session());
  }

  SupabaseClient _client() => SupabaseClient(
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

  static String _session() {
    String enc(Object v) =>
        base64Url.encode(utf8.encode(jsonEncode(v))).replaceAll('=', '');
    final exp = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
    return jsonEncode({
      'access_token':
          '${enc({'alg': 'HS256', 'typ': 'JWT'})}.${enc({'sub': profilesUser, 'exp': exp})}.test',
      'refresh_token': 'test-refresh',
      'expires_in': 3600,
      'expires_at': exp,
      'token_type': 'bearer',
      'user': {
        'id': profilesUser,
        'aud': 'authenticated',
        'role': 'authenticated',
        'created_at': '2026-01-01T00:00:00Z',
        'app_metadata': <String, Object>{},
        'user_metadata': <String, Object>{},
      },
    });
  }
}
