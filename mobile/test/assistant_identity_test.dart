import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:muthbat/core/security/cloud_session.dart';
import 'package:muthbat/features/assistant/data/assistant_identity.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _owner = 'a5520000-0000-4000-8000-000000000001';

/// The client reads from the token itself when it ends.
String _session(int seconds) {
  String part(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  final ends = DateTime.now().add(Duration(seconds: seconds));
  return '${part({'alg': 'HS256', 'typ': 'JWT'})}'
      '.${part({'sub': _owner, 'exp': ends.millisecondsSinceEpoch ~/ 1000})}'
      '.${part('signature')}';
}

void main() {
  late SupabaseClient client;

  /// What `assistant-identity` was asked, in order.
  late List<Map<String, dynamic>> asked;
  late int sessionSeconds;
  late int tokenSeconds;
  late int renewals;
  late bool failing;

  setUp(() {
    asked = [];
    sessionSeconds = 3600;
    tokenSeconds = 840;
    renewals = 0;
    failing = false;
    client = SupabaseClient(
      'https://example.test',
      'test-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        Object answer;
        if (request.url.path == '/functions/v1/assistant-identity') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          asked.add(body);
          if (failing) return http.Response('{}', 502);
          answer = body['share_profile'] == true
              ? {'shared': true}
              : {'token': 'signed-${asked.length}', 'expires_in': tokenSeconds};
        } else {
          if (request.url.queryParameters['grant_type'] == 'refresh_token') {
            renewals++;
            sessionSeconds = 3600;
          }
          answer = {
            'access_token': _session(sessionSeconds),
            'refresh_token': 'refresh',
            'token_type': 'bearer',
            'expires_in': sessionSeconds,
            'user': {
              'id': _owner,
              'aud': 'authenticated',
              'created_at': '2026-01-01T00:00:00Z',
              'app_metadata': {},
              'user_metadata': {},
            },
          };
        }
        return http.Response(
          jsonEncode(answer),
          200,
          headers: {'content-type': 'application/json'},
          request: request,
        );
      }),
    );
  });
  tearDown(() => client.dispose());

  Future<void> signIn() => client.auth.signInWithPassword(
    phone: '+967777000000',
    password: 'test-password',
  );

  test('only the account signed in to the server is proven', () async {
    final identity = AssistantIdentity(_owner, client: client);
    expect(identity.available, isFalse);
    await expectLater(identity.token(), throwsA(isA<CloudSessionRequired>()));
    await signIn();
    expect(identity.available, isTrue);
    final other = AssistantIdentity('someone-else', client: client);
    expect(other.available, isFalse);
    await expectLater(other.token(), throwsA(isA<CloudSessionRequired>()));
    expect(asked, isEmpty);
  });

  test('one token serves until it is about to end', () async {
    await signIn();
    final identity = AssistantIdentity(_owner, client: client);
    expect(await identity.token(), 'signed-1');
    expect(await identity.token(), 'signed-1');
    expect(asked, [<String, dynamic>{}]);

    tokenSeconds = 60;
    final short = AssistantIdentity(_owner, client: client);
    expect(await short.token(), 'signed-2');
    expect(await short.token(), 'signed-3');
  });

  test('an expired session is renewed first', () async {
    sessionSeconds = -10;
    await signIn();
    final identity = AssistantIdentity(_owner, client: client);
    expect(identity.available, isTrue);
    expect(await identity.token(), 'signed-1');
    expect(renewals, 1);
  });

  test('the profile goes once, then again when it changes or failed', () async {
    await signIn();
    var name = 'سارة';
    final identity = AssistantIdentity(
      _owner,
      profile: () => name,
      client: client,
    );
    failing = true;
    await identity.shareProfile();
    failing = false;
    await identity.shareProfile();
    await identity.shareProfile();
    expect(asked, hasLength(2));
    name = 'سارة أحمد';
    await identity.shareProfile();
    expect(asked, hasLength(3));
    // The server reads the profile itself; the app sends none of it.
    expect(asked.last, {'share_profile': true});
  });

  test('a change the server does not have yet is shared again', () async {
    await signIn();
    var waiting = true;
    final identity = AssistantIdentity(
      _owner,
      profile: () => 'سارة أحمد',
      unsent: () async => waiting,
      client: client,
    );
    await identity.shareProfile();
    waiting = false;
    await identity.shareProfile();
    expect(asked, hasLength(2));
    await identity.shareProfile();
    expect(asked, hasLength(2));
  });
}
