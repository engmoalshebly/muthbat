import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:darai_chat/darai_chat.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

/// The addition made to the vendored package: a visitor's name must reach the
/// service before the message it belongs to.
void main() {
  late HttpServer server;
  late DaraiChatClient client;
  late List<Map<String, dynamic>> tickets;
  late List<(int ticket, String text)> messages;

  /// Holds a ticket back until completed, to act while a connection is made.
  Completer<void>? hold;

  setUp(() async {
    tickets = [];
    messages = [];
    hold = null;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      if (request.uri.path == '/ws/token') {
        tickets.add(
          jsonDecode(await utf8.decodeStream(request)) as Map<String, dynamic>,
        );
        final ticket = tickets.length;
        await hold?.future;
        request.response.write(
          jsonEncode({
            'app_id': 'app',
            'token': 't',
            'senderId': 's',
            'wsTicket': '$ticket',
            'visitorKey': 'key',
          }),
        );
        await request.response.close();
        return;
      }
      final ticket = int.parse(request.uri.queryParameters['ticket']!);
      final socket = await WebSocketTransformer.upgrade(request);
      socket.listen((frame) {
        final event = jsonDecode(frame as String) as Map<String, dynamic>;
        if (event['event'] != 'message.send') return;
        messages.add((ticket, (event['payload'] as Map)['text'] as String));
        socket.add(jsonEncode({'event': 'message.ack', 'id': event['id']}));
      });
    });
    client = DaraiChatClient(
      config: const DaraiChatConfig(
        baseUrl: 'https://assistant.example.com',
        cId: 'channel',
        appId: 'app',
      ),
      storage: _Storage(),
      onEvent: (_) {},
      httpClient: HttpClient()
        ..connectionFactory = (_, _, _) =>
            Socket.startConnect(InternetAddress.loopbackIPv4, server.port),
      connectWebSocket: (uri) => WebSocket.connect(
        uri
            .replace(scheme: 'ws', host: '127.0.0.1', port: server.port)
            .toString(),
      ),
    );
  });
  tearDown(() async {
    await client.dispose();
    await server.close(force: true);
  });

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(done(), isTrue);
  }

  test('an open connection is made again to carry the name', () async {
    await client.connect();
    expect(tickets.single.containsKey('identity'), isFalse);
    client
      ..introduce('سارة')
      ..sendText('سؤال');
    await until(() => messages.isNotEmpty);
    expect(tickets, hasLength(2));
    expect(tickets.last['identity'], {'name': 'سارة'});
    expect(tickets.last['visitor_key'], 'key');
    expect(messages, [(2, 'سؤال')]);

    // The same name again costs nothing.
    client
      ..introduce('سارة')
      ..sendText('سؤال ثان');
    await until(() => messages.length == 2);
    expect(messages.last, (2, 'سؤال ثان'));
    expect(tickets, hasLength(2));
  });

  test('a name given while connecting still goes before the message', () async {
    hold = Completer<void>();
    unawaited(client.connect());
    await until(() => tickets.isNotEmpty);
    client
      ..introduce('سارة')
      ..sendText('سؤال');
    hold!.complete();
    await until(() => messages.isNotEmpty);
    expect(tickets.last['identity'], {'name': 'سارة'});
    expect(messages, [(2, 'سؤال')]);
  });
}

class _Storage extends FlutterSecureStorage {
  _Storage();
  final _values = <String, String?>{};

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => _values[key];

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => _values[key] = value;
}
