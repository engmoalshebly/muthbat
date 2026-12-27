import 'package:darai_chat/darai_chat.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:muthbat/features/assistant/assistant_controller.dart';
import 'package:muthbat/features/assistant/data/assistant_identity.dart';
import 'package:muthbat/features/assistant/data/assistant_message.dart';
import 'package:muthbat/features/assistant/data/assistant_store.dart';

const testChannel = DaraiChatConfig(
  baseUrl: 'https://assistant.example.com',
  cId: 'channel',
  appId: 'app',
);

/// Stands in for the service: records what the app sends and lets a test
/// answer.
class FakeDarai implements DaraiChatClient {
  FakeDarai(this.storage, this.onEvent, this.getIdentityToken);

  final FlutterSecureStorage storage;
  @override
  final void Function(Map<String, dynamic>) onEvent;
  @override
  final Future<String> Function()? getIdentityToken;

  final List<(String id, String text)> sent = [];
  final List<String> read = [];

  /// What the service was told, in order: names and questions.
  final List<String> told = [];
  int connections = 0;
  bool closed = false;

  @override
  Future<void> connect() async => connections++;
  @override
  Future<void> reconnect() async => connections++;
  @override
  String sendText(String text, {String? id}) {
    final used = id ?? 'question-${identityHashCode(this)}-${sent.length}';
    sent.add((used, text));
    told.add(text);
    return used;
  }

  @override
  void introduce(String name) => told.add('name: $name');
  @override
  void markRead(String id) => read.add(id);
  @override
  Future<void> dispose() async => closed = true;

  void ready() => onEvent({'event': 'connection.ready'});
  void drop() => onEvent({'event': 'connection.disconnected'});
  void fail() => onEvent({
    'event': 'connection.error',
    'stage': 'طلب تذكرة القناة',
    'message': 'SocketException',
  });
  void accept(String id) => onEvent({'event': 'message.ack', 'id': id});
  void refuse(String id) =>
      onEvent({'event': 'system.error', 'id': id, 'retryable': false});
  void reply(String id, String text, {DateTime? queuedAt}) => onEvent({
    'event': 'message.new',
    'payload': {'type': 'text', 'message_id': id, 'text': text},
    if (queuedAt != null) ...{
      '_queued': true,
      'ts': queuedAt.millisecondsSinceEpoch,
    },
  });

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Every client a controller opened, newest last.
class FakeService {
  final List<FakeDarai> clients = [];
  FakeDarai get client => clients.last;

  DaraiChatClient build({
    required DaraiChatConfig config,
    required FlutterSecureStorage storage,
    required void Function(Map<String, dynamic>) onEvent,
    Future<String> Function()? getIdentityToken,
  }) {
    clients.add(FakeDarai(storage, onEvent, getIdentityToken));
    return clients.last;
  }
}

/// Counts how often the person's profile goes to the service.
class FakeIdentity implements AssistantIdentity {
  int shared = 0;
  @override
  bool available = true;
  @override
  Future<String> token() async => 'signed';
  @override
  Future<void> shareProfile() async => shared++;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class MemoryStore extends AssistantStore {
  MemoryStore([this.messages = const []]) : super('memory');

  List<AssistantMessage> messages;
  @override
  Future<List<AssistantMessage>?> load() async => messages;
  @override
  Future<void> save(List<AssistantMessage> messages) async =>
      this.messages = messages;
}

AssistantController testAssistant(
  FakeService service, {
  AssistantStore? store,
  AssistantIdentity? identity,
  String? Function()? visitorName,
  Stream<bool>? networkChanges,
  Duration replyLimit = const Duration(seconds: 90),
  Duration idleLimit = const Duration(seconds: 15),
}) => AssistantController(
  config: testChannel,
  store: store ?? MemoryStore(),
  buildClient: service.build,
  identity: identity,
  visitorName: visitorName,
  networkChanges: networkChanges,
  replyLimit: replyLimit,
  idleLimit: idleLimit,
);
