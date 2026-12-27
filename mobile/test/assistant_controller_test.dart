import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/services/network_status.dart';
import 'package:muthbat/features/assistant/assistant_controller.dart';
import 'package:muthbat/features/assistant/data/assistant_channel.dart';
import 'package:muthbat/features/assistant/data/assistant_message.dart';
import 'package:muthbat/features/assistant/data/assistant_store.dart';
import 'package:muthbat/features/auth/presentation/controllers/auth_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'assistant_fakes.dart';

const _first = 'a5500000-0000-0000-0000-000000000001';
const _second = 'a5500000-0000-0000-0000-000000000002';

class _Auth extends StateNotifier<AuthState> implements AuthController {
  _Auth(String? userId) : super(AuthState(userId: userId));
  void become(String? userId) => state = AuthState(userId: userId);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SlowStore extends MemoryStore {
  _SlowStore(super.messages, this.failures);
  int failures;
  @override
  Future<List<AssistantMessage>?> load() async =>
      failures-- > 0 ? null : messages;
}

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

Future<void> until(bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(done(), isTrue);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeService service;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    final folder = await Directory.systemTemp.createTemp('assistant-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
  });
  setUp(() => service = FakeService());
  tearDown(() => NetworkStatus.debugOnline = null);
  tearDownAll(() => AppDatabase.instance.lockAccount());

  group('channel', () {
    resolve(String env, {String url = '', String id = 'c', String app = 'a'}) =>
        resolveAssistantChannel(
          appEnv: env,
          baseUrl: url,
          channelId: id,
          appId: app,
        );

    test('needs the three values and a secure address', () {
      expect(resolve('dev'), isNull);
      expect(resolve('prod', url: 'http://chat.example.com'), isNull);
      expect(resolve('prod', url: 'https://chat.example.com', id: ''), isNull);
      expect(resolve('prod', url: 'https://chat.example.com', app: ''), isNull);
      expect(resolve('prod', url: 'https://chat.example.com')?.cId, 'c');
    });

    test('production never talks to the development server', () {
      const url = 'https://devdarai.prideidea.com';
      expect(resolve('prod', url: url), isNull);
      expect(resolve('staging', url: url), isNotNull);
    });
  });

  test('opening the assistant uses the connection made on launch', () async {
    final assistant = testAssistant(service);
    addTearDown(assistant.dispose);
    await assistant.connect();
    expect(service.client.connections, 1);
    expect(service.client.sent, isEmpty);
    expect(assistant.state.link, AssistantLink.connecting);
    service.client.ready();
    expect(assistant.state.link, AssistantLink.online);
    // Not opened yet, so an answer counts as unread.
    service.client.reply('r1', 'جواب');
    expect(assistant.state.unread, 1);
    await assistant.open();
    expect(assistant.state.unread, 0);
    expect(service.clients, hasLength(1));
    expect(service.client.connections, 1);
  });

  test('connects for the signed-in account as soon as it is shown', () async {
    const network = EventChannel(
      'dev.fluttercommunity.plus/connectivity_status',
    );
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockStreamHandler(
      network,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    addTearDown(() => messenger.setMockStreamHandler(network, null));
    final auth = _Auth(null);
    final container = ProviderContainer(
      overrides: [
        assistantChannelProvider.overrideWithValue(testChannel),
        assistantClientProvider.overrideWithValue(service.build),
        authControllerProvider.overrideWith((_) => auth),
      ],
    );
    addTearDown(container.dispose);
    // What a home page does to show the count of unread replies.
    container.listen(assistantProvider, (_, _) {});
    await settle();
    expect(service.clients, isEmpty, reason: 'nobody is signed in');

    await AppDatabase.instance.bindAccount(_first);
    auth.become(_first);
    container.read(assistantProvider);
    await until(() => service.clients.length == 1);
    final first = service.client;
    expect(first.connections, 1);
    await first.storage.write(key: 'visitor', value: 'first');

    await AppDatabase.instance.bindAccount(_second);
    auth.become(_second);
    container.read(assistantProvider);
    await until(() => service.clients.length == 2);
    expect(first.closed, isTrue);
    expect(await service.client.storage.read(key: 'visitor'), isNull);
  });

  test('the name goes with the first question, not with the launch', () async {
    final store = MemoryStore();
    var assistant = testAssistant(
      service,
      store: store,
      visitorName: () => 'سارة',
    );
    await assistant.connect();
    service.client.ready();
    expect(service.client.told, isEmpty);
    await assistant.send('سؤال');
    expect(service.client.told, ['name: سارة', 'سؤال']);
    assistant.dispose();

    // Known already, so the next visit starts with it.
    assistant = testAssistant(service, store: store, visitorName: () => 'سارة');
    await assistant.connect();
    expect(service.client.told.first, 'name: سارة');
    assistant.dispose();

    assistant = testAssistant(service, visitorName: () => null);
    addTearDown(assistant.dispose);
    await assistant.send('سؤال');
    await assistant.connect();
    await assistant.send('سؤال');
    expect(service.client.told, ['سؤال']);
  });

  test('a signed-in person connects as themselves', () async {
    final identity = FakeIdentity();
    final store = MemoryStore();
    AssistantController open() => testAssistant(
      service,
      store: store,
      identity: identity,
      visitorName: () => 'سارة',
    );
    var assistant = open();
    await assistant.connect();
    expect(await service.client.getIdentityToken!(), 'signed');
    service.client.ready();
    expect(identity.shared, 0, reason: 'nothing was asked');
    await assistant.send('سؤال');
    expect(identity.shared, 1);
    // The server names them; the app does not say who they are.
    expect(service.client.told, ['سؤال']);
    service.client.accept(service.client.sent.single.$1);
    await settle();
    assistant.dispose();

    // The service kept the profile, so opening the app sends nothing.
    assistant = open();
    await assistant.connect();
    expect(identity.shared, 1);
    await assistant.send('سؤال دون إنترنت');
    expect(identity.shared, 2);
    await settle();
    assistant.dispose();

    // A question that waited brings the profile along.
    assistant = open();
    await assistant.connect();
    expect(identity.shared, 3);
    expect(service.client.told, ['سؤال دون إنترنت']);
    assistant.dispose();

    // Signed out of the server, the notebook goes on as a visitor.
    identity.available = false;
    assistant = open();
    addTearDown(assistant.dispose);
    await assistant.connect();
    expect(service.client.getIdentityToken, isNull);
    expect(service.client.told.first, 'name: سارة');
    expect(identity.shared, 3);
  });

  test('names the person as their workspace does, never a stand-in', () {
    AuthState auth(String type, {String? name, String? asCustomer}) =>
        AuthState(
          userType: type,
          displayName: name,
          customerDisplayName: asCustomer,
        );
    String? named(AuthState auth) => assistantVisitorName(auth);
    expect(
      named(auth('merchant', name: ' سارة ', asCustomer: 'أم علي')),
      'سارة',
    );
    expect(
      named(auth('customer', name: 'سارة', asCustomer: 'أم علي')),
      'أم علي',
    );
    expect(named(auth('customer', name: 'سارة')), 'سارة');
    expect(named(auth('customer')), isNull);
    expect(named(auth('merchant')), isNull);
    for (final standIn in ['حسابي', 'مستخدم', 'حساب العميل', ' ']) {
      expect(named(auth('merchant', name: standIn)), isNull);
    }
  });

  test('waits for the saved conversation instead of replacing it', () async {
    final store = _SlowStore([
      AssistantMessage(
        id: '1',
        text: 'سؤال قديم',
        fromUser: true,
        at: DateTime.now(),
      ),
    ], 1);
    final assistant = testAssistant(service, store: store);
    addTearDown(assistant.dispose);
    final ready = assistant.connect();
    await settle();
    expect(service.clients, isEmpty);
    await ready;
    await assistant.send('سؤال جديد');
    expect(store.messages.map((m) => m.text), ['سؤال قديم', 'سؤال جديد']);
  });

  test('a conversation that cannot be read is never written over', () async {
    AssistantMessage old(String id, String text, AssistantDelivery delivery) =>
        AssistantMessage(
          id: id,
          text: text,
          fromUser: true,
          at: DateTime.now(),
          delivery: delivery,
        );
    // Fails through the launch and once more when the question is saved.
    final store = _SlowStore([
      old('1', 'سؤال قديم', AssistantDelivery.accepted),
      old('2', 'سؤال ينتظر', AssistantDelivery.waiting),
    ], 5);
    final assistant = testAssistant(service, store: store);
    addTearDown(assistant.dispose);
    await assistant.connect();
    expect(assistant.state.loaded, isTrue);
    await assistant.send('سؤال جديد');
    await settle();
    expect(store.messages.map((m) => m.text), ['سؤال قديم', 'سؤال ينتظر']);

    service.client.reply('r1', 'الرد');
    await settle();
    final whole = ['سؤال قديم', 'سؤال ينتظر', 'سؤال جديد', 'الرد'];
    expect(store.messages.map((m) => m.text), whole);
    expect(assistant.state.messages.map((m) => m.text), whole);
    // What waited from an earlier visit goes out too, once.
    expect(service.client.sent.map((m) => m.$2), ['سؤال جديد', 'سؤال ينتظر']);
  });

  test('a reply already saved is not shown twice', () async {
    final store = _SlowStore([
      AssistantMessage(
        id: '1',
        text: 'سؤال ينتظر',
        fromUser: true,
        at: DateTime.now(),
        delivery: AssistantDelivery.waiting,
      ),
      AssistantMessage(
        id: 'r1',
        text: 'الرد',
        fromUser: false,
        at: DateTime.now(),
      ),
    ], 4);
    final assistant = testAssistant(
      service,
      store: store,
      visitorName: () => 'متجر النور',
    );
    addTearDown(assistant.dispose);
    await assistant.connect();
    service.client.reply('r1', 'الرد');
    await settle();
    expect(assistant.state.messages.map((m) => m.id), ['1', 'r1']);
    expect(store.messages.map((m) => m.id), ['1', 'r1']);
    // The name goes ahead of the question, as on any other visit.
    expect(service.client.told, ['name: متجر النور', 'سؤال ينتظر']);
  });

  test('opening the page looks again for a conversation not read', () async {
    final store = _SlowStore([
      AssistantMessage(
        id: '1',
        text: 'سؤال قديم',
        fromUser: true,
        at: DateTime.now(),
      ),
    ], 4);
    final assistant = testAssistant(service, store: store);
    addTearDown(assistant.dispose);
    await assistant.connect();
    expect(assistant.state.messages, isEmpty);
    await assistant.open();
    expect(assistant.state.messages.single.text, 'سؤال قديم');
  });

  test('rests in the background and comes back with the app', () async {
    final assistant = testAssistant(
      service,
      idleLimit: const Duration(milliseconds: 60),
    );
    addTearDown(assistant.dispose);
    final binding = TestWidgetsFlutterBinding.instance;
    addTearDown(
      () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
    );
    await assistant.connect();
    service.client.ready();
    await assistant.send('سؤال');
    final (id, _) = service.client.sent.single;

    // A short look at another app changes nothing.
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(service.client.closed, isFalse);

    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(service.client.closed, isTrue);
    expect(service.clients, hasLength(1));
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(service.clients, hasLength(2));
    expect(assistant.state.link, AssistantLink.connecting);
    // The question never accepted goes again as the same message.
    expect(service.client.sent, [(id, 'سؤال')]);
    service.client
      ..ready()
      ..accept(id)
      ..reply('r1', 'جواب');
    expect(assistant.state.messages.last.text, 'جواب');
  });

  test('a question waits, is accepted, then answered', () async {
    final assistant = testAssistant(service);
    addTearDown(assistant.dispose);
    await assistant.open();
    await assistant.send('  كيف أسجل دينًا؟ ');
    final (id, text) = service.client.sent.single;
    expect(text, 'كيف أسجل دينًا؟');
    expect(assistant.state.messages.single.delivery, AssistantDelivery.waiting);
    expect(assistant.state.awaitingReply, isFalse);
    service.client
      ..ready()
      ..accept(id);
    expect(assistant.state.awaitingReply, isTrue);
    service.client.reply('r1', 'اضغط «تسجيل دين».');
    expect(assistant.state.awaitingReply, isFalse);
    expect(assistant.state.messages.last.text, 'اضغط «تسجيل دين».');
    expect(service.client.read, ['r1']);
  });

  test('empty and overlong text is never sent', () async {
    final assistant = testAssistant(service);
    addTearDown(assistant.dispose);
    await assistant.open();
    await assistant.send('   ');
    await assistant.send('ا' * (AssistantController.maxLength + 1));
    await assistant.send('😀' * (AssistantController.maxLength + 1));
    expect(service.client.sent, isEmpty);
    expect(assistant.state.messages, isEmpty);
  });

  test(
    'the conversation survives a restart without repeating a reply',
    () async {
      await AppDatabase.instance.bindAccount(_first);
      var assistant = testAssistant(service, store: AssistantStore(_first));
      await assistant.open();
      await assistant.send('سؤال أول');
      service.client
        ..ready()
        ..accept(service.client.sent.single.$1)
        ..reply('r1', 'جواب');
      await assistant.send('سؤال دون إنترنت');
      final waiting = service.client.sent.last.$1;
      await settle();
      assistant.dispose();
      expect(service.client.closed, isTrue);

      assistant = testAssistant(service, store: AssistantStore(_first));
      addTearDown(assistant.dispose);
      await assistant.open();
      expect(assistant.state.messages.map((m) => m.text), [
        'سؤال أول',
        'جواب',
        'سؤال دون إنترنت',
      ]);
      // Only what was never accepted goes again, under the same identifier.
      expect(service.client.sent, [(waiting, 'سؤال دون إنترنت')]);
      final written = DateTime(2026, 12, 24, 9);
      service.client
        ..ready()
        ..reply('r1', 'جواب', queuedAt: written)
        ..reply('r2', 'جواب متأخر', queuedAt: written);
      expect(assistant.state.messages.where((m) => m.id == 'r1'), hasLength(1));
      expect(assistant.state.messages.last.at, written);
    },
  );

  test('two accounts on one phone never share a conversation', () async {
    await AppDatabase.instance.bindAccount(_first);
    final first = AssistantStore(_first);
    await first.session.write(key: 'visitor', value: 'key-of-first');
    await first.save([
      AssistantMessage(
        id: '1',
        text: 'سر الأول',
        fromUser: true,
        at: DateTime.now(),
      ),
    ]);
    await AppDatabase.instance.bindAccount(_second);
    final second = AssistantStore(_second);
    expect(await second.load(), isEmpty);
    expect(await second.session.read(key: 'visitor'), isNull);
    // A leftover store of the first account must not write into the second.
    await first.session.write(key: 'visitor', value: 'leak');
    expect(await second.session.read(key: 'visitor'), isNull);
    expect(await first.load(), isNull);
    await AppDatabase.instance.bindAccount(_first);
    expect((await first.load())!.single.text, 'سر الأول');
    expect(await first.session.read(key: 'visitor'), 'key-of-first');
  });

  test('deleting empties this phone and the conversation goes on', () async {
    await AppDatabase.instance.bindAccount(_first);
    final store = AssistantStore(_first);
    await store.session.write(key: 'visitor', value: 'same');
    final assistant = testAssistant(service, store: store);
    addTearDown(assistant.dispose);
    await assistant.open();
    service.client.ready();
    await assistant.send('سؤال');
    service.client.accept(service.client.sent.single.$1);
    service.client.reply('r1', 'الرد');
    await assistant.deleteFromDevice();
    expect(assistant.state.messages, isEmpty);
    expect(await store.load(), isEmpty);
    // The service still knows the visitor, on the connection already open.
    expect(await store.session.read(key: 'visitor'), 'same');
    expect(service.clients, hasLength(1));
    expect(service.client.closed, isFalse);
    expect(assistant.state.link, AssistantLink.online);
    // Delivered once more after a reconnection, it stays deleted.
    service.client.reply('r1', 'الرد');
    expect(assistant.state.messages, isEmpty);
    await assistant.send('سؤال آخر');
    service.client.reply('r2', 'رد آخر');
    expect(assistant.state.messages.map((m) => m.text), ['سؤال آخر', 'رد آخر']);
  });

  test('a question that has not gone out is deleted, not sent later', () async {
    await AppDatabase.instance.bindAccount(_first);
    final store = AssistantStore(_first);
    await store.session.write(key: 'visitor', value: 'same');
    final assistant = testAssistant(service, store: store);
    addTearDown(assistant.dispose);
    await assistant.open();
    await assistant.send('سؤال لم يخرج');
    final old = service.client;
    await assistant.deleteFromDevice();
    // The client keeps what waits, so another takes its place.
    expect(old.closed, isTrue);
    expect(service.client, isNot(same(old)));
    expect(service.client.sent, isEmpty);
    expect(assistant.state.messages, isEmpty);
    expect(await store.load(), isEmpty);
    expect(await store.session.read(key: 'visitor'), 'same');
  });

  test('a refused question can be sent again as the same message', () async {
    final assistant = testAssistant(service);
    addTearDown(assistant.dispose);
    await assistant.open();
    await assistant.send('سؤال');
    final id = service.client.sent.single.$1;
    service.client
      ..ready()
      ..refuse(id);
    expect(assistant.state.messages.single.delivery, AssistantDelivery.refused);
    assistant.resend(id);
    expect(service.client.sent, [(id, 'سؤال'), (id, 'سؤال')]);
    service.client.accept(id);
    expect(assistant.state.awaitingReply, isTrue);
  });

  test('a late reply is announced and the question can be repeated', () async {
    final assistant = testAssistant(
      service,
      replyLimit: const Duration(milliseconds: 40),
    );
    addTearDown(assistant.dispose);
    await assistant.open();
    await assistant.send('سؤال');
    service.client
      ..ready()
      ..accept(service.client.sent.single.$1);
    expect(assistant.state.late, isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(assistant.state.late, isTrue);
    await assistant.askAgain();
    expect(assistant.state.late, isFalse);
    expect(assistant.state.messages.single.text, 'سؤال');
    expect(service.client.sent, hasLength(2));
  });

  test('a reply that arrives behind another tab is counted', () async {
    final assistant = testAssistant(service);
    addTearDown(assistant.dispose);
    await assistant.open();
    service.client.ready();
    assistant.hide();
    service.client.reply('r1', 'جواب');
    expect(assistant.state.unread, 1);
    expect(service.client.read, isEmpty);
    await assistant.open();
    expect(assistant.state.unread, 0);
    expect(service.client.read, ['r1']);
  });

  test('tells no internet from a service that does not answer', () async {
    final network = StreamController<bool>();
    addTearDown(network.close);
    final assistant = testAssistant(service, networkChanges: network.stream);
    addTearDown(assistant.dispose);
    await assistant.open();
    NetworkStatus.debugOnline = () async => true;
    service.client.fail();
    await settle();
    expect(assistant.state.link, AssistantLink.unavailable);
    NetworkStatus.debugOnline = () async => false;
    service.client.fail();
    await settle();
    expect(assistant.state.link, AssistantLink.offline);

    final before = service.client.connections;
    network.add(true);
    await settle();
    expect(service.client.connections, before + 1);
    expect(assistant.state.link, AssistantLink.connecting);
    service.client.ready();
    network.add(false);
    await settle();
    expect(assistant.state.link, AssistantLink.offline);
  });
}
