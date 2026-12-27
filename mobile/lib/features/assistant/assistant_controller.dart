import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:darai_chat/darai_chat.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../core/database/pending_settings.dart';
import '../../core/services/network_status.dart';
import '../../core/sync/settings_sync.dart';
import '../auth/presentation/controllers/auth_controller.dart';
import 'data/assistant_channel.dart';
import 'data/assistant_identity.dart';
import 'data/assistant_message.dart';
import 'data/assistant_store.dart';

enum AssistantLink {
  /// Nothing is connected yet.
  idle,
  connecting,
  online,

  /// The phone has no internet.
  offline,

  /// There is internet, but the service does not answer.
  unavailable,
}

class AssistantState {
  const AssistantState({
    this.messages = const [],
    this.link = AssistantLink.idle,
    this.loaded = false,
    this.unread = 0,
    this.late = false,
  });

  final List<AssistantMessage> messages;
  final AssistantLink link;

  /// The saved conversation has been read from the device.
  final bool loaded;
  final int unread;

  /// The reply is taking longer than usual.
  final bool late;

  /// The last question was accepted and has no answer yet.
  bool get awaitingReply =>
      messages.isNotEmpty &&
      messages.last.fromUser &&
      messages.last.delivery == AssistantDelivery.accepted;

  AssistantState copyWith({
    List<AssistantMessage>? messages,
    AssistantLink? link,
    bool? loaded,
    int? unread,
    bool? late,
  }) => AssistantState(
    messages: messages ?? this.messages,
    link: link ?? this.link,
    loaded: loaded ?? this.loaded,
    unread: unread ?? this.unread,
    late: late ?? this.late,
  );
}

typedef AssistantClientBuilder =
    DaraiChatClient Function({
      required DaraiChatConfig config,
      required FlutterSecureStorage storage,
      required void Function(Map<String, dynamic>) onEvent,
      Future<String> Function()? getIdentityToken,
    });

DaraiChatClient _daraiClient({
  required DaraiChatConfig config,
  required FlutterSecureStorage storage,
  required void Function(Map<String, dynamic>) onEvent,
  Future<String> Function()? getIdentityToken,
}) => DaraiChatClient(
  config: config,
  storage: storage,
  onEvent: onEvent,
  getIdentityToken: getIdentityToken,
);

/// Builds the connection to the service; tests put their own in its place.
final assistantClientProvider = Provider<AssistantClientBuilder>(
  (_) => _daraiClient,
);

/// One account's conversation with the assistant. It connects as soon as the
/// home page shows, so the assistant is ready when opened, and outlives the
/// conversation's page, since people move on while a reply is prepared.
class AssistantController extends StateNotifier<AssistantState>
    with WidgetsBindingObserver {
  AssistantController({
    required this.config,
    required this.store,
    this.buildClient = _daraiClient,
    this.identity,
    this.visitorName,
    this.networkChanges,
    this.replyLimit = const Duration(seconds: 90),
    this.idleLimit = const Duration(seconds: 15),
  }) : super(const AssistantState());

  static const maxLength = 1000;

  /// Whether [text] can be sent. Counts what a person sees as one character,
  /// as the field does; an emoji is two or more in [String.length].
  static bool accepts(String text) {
    final question = text.trim();
    return question.isNotEmpty && question.characters.length <= maxLength;
  }

  final DaraiChatConfig config;
  final AssistantStore store;
  final AssistantClientBuilder buildClient;

  /// Connects a signed-in person as themselves.
  final AssistantIdentity? identity;

  /// The name anyone else is shown under in the service's inbox.
  final String? Function()? visitorName;

  /// Whether the phone has any network, each time that changes.
  final Stream<bool>? networkChanges;

  /// How long a reply may take before the person is told it is late.
  final Duration replyLimit;

  /// How long the app may be in the background before the connection closes.
  final Duration idleLimit;

  /// What is typed and not sent, kept while another tab is open.
  String draft = '';

  DaraiChatClient? _client;

  /// [_client] connects through [identity], not as a visitor.
  bool _signed = false;
  StreamSubscription<bool>? _network;
  Future<void>? _ready;
  Timer? _replyTimer;
  Timer? _idleTimer;
  DateTime? _acceptedAt;
  DateTime? _leftAt;
  bool _visible = false;

  /// Whether [state] holds the saved conversation. Until it does, saving would
  /// replace that conversation with only what was written since.
  bool _restored = false;

  /// The connection was closed because the app is in the background.
  bool _idle = false;
  final List<String> _unreadIds = [];

  /// Messages deleted from this phone, in case the service delivers one again.
  final Set<String> _deletedIds = {};

  /// Connects ahead of the first question. Sends nothing the person wrote,
  /// except questions still waiting from an earlier visit.
  Future<void> connect() {
    if (_ready == null) {
      WidgetsBinding.instance.addObserver(this);
      _network = networkChanges?.listen(_networkChanged, onError: (_) {});
      _ready = _start();
    }
    return _ready!;
  }

  /// The conversation is on screen.
  Future<void> open() async {
    _visible = true;
    if (_ready == null) {
      unawaited(connect());
    } else if (state.link == AssistantLink.offline ||
        state.link == AssistantLink.unavailable) {
      retryConnection();
    }
    await _ready;
    if (!_restored) await _restore();
    _markRead();
  }

  /// Another tab or page covers the conversation.
  void hide() => _visible = false;

  Future<void> send(String text) async {
    if (!accepts(text)) return;
    final question = text.trim();
    await _ready;
    final client = _client;
    if (!mounted || client == null) return;
    _introduce(client);
    final id = client.sendText(question);
    _update([
      ...state.messages,
      AssistantMessage(
        id: id,
        text: question,
        fromUser: true,
        at: DateTime.now(),
        delivery: AssistantDelivery.waiting,
      ),
    ]);
  }

  /// Only someone who asks something is described to the service, not everyone
  /// who opens the app.
  void _introduce(DaraiChatClient client) {
    if (_signed) {
      unawaited(identity!.shareProfile());
      return;
    }
    final name = visitorName?.call();
    if (name != null) client.introduce(name);
  }

  /// Sends a refused message again under its own identifier.
  void resend(String id) {
    final message = state.messages.where((m) => m.id == id).firstOrNull;
    if (message == null || _client == null) return;
    _deliver(id, AssistantDelivery.waiting);
    _client!.sendText(message.text, id: id);
  }

  /// Puts the unanswered question again, in place of the old one.
  Future<void> askAgain() async {
    if (!state.awaitingReply) return;
    final question = state.messages.last.text;
    _update(state.messages.sublist(0, state.messages.length - 1));
    await send(question);
  }

  void retryConnection() {
    final client = _client;
    if (client == null) return;
    state = state.copyWith(link: AssistantLink.connecting);
    unawaited(client.reconnect());
  }

  /// Empties the conversation on this phone only. The service keeps knowing
  /// the visitor, so the same conversation goes on with the next question.
  Future<void> deleteFromDevice() async {
    await _ready;
    if (!mounted) return;
    final unsent = state.messages.any(
      (m) => m.fromUser && m.delivery == AssistantDelivery.waiting,
    );
    _deletedIds.addAll(state.messages.map((message) => message.id));
    _unreadIds.clear();
    _acceptedAt = null;
    _replyTimer?.cancel();
    // Emptied on purpose, so there is nothing left to look for.
    _restored = true;
    state = AssistantState(loaded: true, link: state.link);
    if (unsent && _client != null) {
      // The client holds what waits and would still send it.
      unawaited(_client!.dispose());
      state = state.copyWith(link: AssistantLink.connecting);
      _connect();
    }
    await store.save(const []);
  }

  Future<void> _start() async {
    state = state.copyWith(link: AssistantLink.connecting);
    // Right after launch the account's database may be reopening.
    for (var retry = 0; !await _restore() && retry < 3 && mounted; retry++) {
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    if (!mounted) return;
    // Without its past the conversation still works; saving waits for it.
    state = state.copyWith(loaded: true);
    _connect();
    _watchReply();
  }

  /// Puts the saved conversation before what was written since. False while it
  /// cannot be read.
  Future<bool> _restore() async {
    final saved = await store.load();
    if (saved == null || !mounted) return false;
    if (_restored) return true;
    _restored = true;
    // The service may have delivered a saved reply again meanwhile.
    final known = {for (final message in saved) message.id};
    state = state.copyWith(
      messages: [
        ...saved,
        ...state.messages.where((message) => !known.contains(message.id)),
      ],
    );
    final client = _client;
    if (client != null) {
      _resume(client, saved);
      _watchReply();
    }
    return true;
  }

  void _connect() {
    _signed = identity?.available ?? false;
    late final DaraiChatClient client;
    client = buildClient(
      config: config,
      storage: store.session,
      onEvent: (event) {
        if (mounted && identical(client, _client)) _handle(event);
      },
      getIdentityToken: _signed ? identity!.token : null,
    );
    _client = client;
    _resume(client, state.messages);
    unawaited(client.connect());
  }

  /// Sends the questions that were still waiting when the app was closed. A
  /// visitor who asked before is named again; the profile of a signed-in person
  /// is kept by the service and goes only with a question.
  void _resume(DaraiChatClient client, List<AssistantMessage> messages) {
    final waiting = messages.where(
      (message) =>
          message.fromUser && message.delivery == AssistantDelivery.waiting,
    );
    if (waiting.isNotEmpty ||
        (!_signed && messages.any((message) => message.fromUser))) {
      _introduce(client);
    }
    for (final message in waiting) {
      client.sendText(message.text, id: message.id);
    }
  }

  void _handle(Map<String, dynamic> event) {
    final id = event['id'];
    switch (event['event']) {
      case 'connection.ready':
        state = state.copyWith(link: AssistantLink.online);
        _markRead();
      case 'connection.disconnected':
        if (state.link == AssistantLink.online) {
          state = state.copyWith(link: AssistantLink.connecting);
        }
      // Without a stage it is one unreadable frame; the connection holds.
      case 'connection.error' when event['stage'] != null:
        unawaited(_connectionFailed());
      case 'message.ack' when id is String:
        _acceptedAt = DateTime.now();
        _deliver(id, AssistantDelivery.accepted);
      case 'system.error' when id is String:
        _deliver(id, AssistantDelivery.refused);
      case 'message.new':
        _receive(event);
    }
  }

  Future<void> _connectionFailed() async {
    final online = await NetworkStatus.isOnline();
    if (!mounted || state.link == AssistantLink.online) return;
    state = state.copyWith(
      link: online ? AssistantLink.unavailable : AssistantLink.offline,
    );
  }

  void _receive(Map<String, dynamic> event) {
    final payload = event['payload'];
    if (payload is! Map<String, dynamic>) return;
    final id = payload['message_id'];
    // The service may deliver a reply again after a reconnection.
    if (id is! String ||
        _deletedIds.contains(id) ||
        state.messages.any((m) => m.id == id)) {
      return;
    }
    final text = payload['text'];
    final sentAt = event['ts'];
    // A reply that waited on the server keeps the time it was written.
    final at = event['_queued'] == true && sentAt is int
        ? DateTime.fromMillisecondsSinceEpoch(sentAt)
        : DateTime.now();
    if (!_onScreen) {
      _unreadIds.add(id);
      state = state.copyWith(unread: _unreadIds.length);
    }
    _update([
      ...state.messages,
      AssistantMessage(
        id: id,
        text: text is String && text.trim().isNotEmpty
            ? text.trim()
            : 'أرسل المساعد مرفقًا لا يمكن عرضه في هذه الشاشة.',
        fromUser: false,
        at: at,
      ),
    ]);
    if (_onScreen) _client?.markRead(id);
  }

  bool get _onScreen => _visible && _leftAt == null;

  void _markRead() {
    if (!mounted ||
        !_onScreen ||
        _unreadIds.isEmpty ||
        state.link != AssistantLink.online) {
      if (mounted && _onScreen && state.unread > 0) {
        state = state.copyWith(unread: 0);
      }
      return;
    }
    for (final id in _unreadIds) {
      _client?.markRead(id);
    }
    _unreadIds.clear();
    state = state.copyWith(unread: 0);
  }

  void _deliver(String id, AssistantDelivery delivery) => _update([
    for (final message in state.messages)
      message.id == id && message.fromUser
          ? message.delivered(delivery)
          : message,
  ]);

  void _update(List<AssistantMessage> messages) {
    state = state.copyWith(messages: messages);
    unawaited(_save());
    _watchReply();
  }

  Future<void> _save() async {
    if (!_restored && !await _restore()) return;
    if (mounted) await store.save(state.messages);
  }

  void _watchReply() {
    _replyTimer?.cancel();
    var late = false;
    if (state.awaitingReply) {
      final since = _acceptedAt ?? state.messages.last.at;
      final waited = DateTime.now().difference(since);
      late = waited >= replyLimit;
      if (!late) {
        // A wrong phone clock must not stretch the wait.
        final left = waited.isNegative ? replyLimit : replyLimit - waited;
        _replyTimer = Timer(left, () {
          if (mounted) state = state.copyWith(late: true);
        });
      }
    }
    if (state.late != late) state = state.copyWith(late: late);
  }

  void _networkChanged(bool connected) {
    if (!mounted || _client == null) return;
    if (!connected) {
      state = state.copyWith(link: AssistantLink.offline);
    } else if (state.link != AssistantLink.online) {
      retryConnection();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      final away = _leftAt;
      _leftAt = null;
      _idleTimer?.cancel();
      if (!mounted || away == null) return;
      _markRead();
      if (_idle) {
        _idle = false;
        this.state = this.state.copyWith(link: AssistantLink.connecting);
        _connect();
      } else if (DateTime.now().difference(away) > idleLimit) {
        // Android froze the app before the timer and dropped the connection
        // without telling it.
        unawaited(_client?.reconnect());
      }
    } else if (state == AppLifecycleState.paused) {
      _leftAt = DateTime.now();
      _idleTimer?.cancel();
      _idleTimer = Timer(idleLimit, _rest);
    }
  }

  /// Closes the connection of an app nobody is looking at, to spare the
  /// battery. The service keeps what it answers meanwhile until the return.
  void _rest() {
    if (!mounted || _client == null || _leftAt == null) return;
    unawaited(_client!.dispose());
    _client = null;
    _idle = true;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _replyTimer?.cancel();
    _idleTimer?.cancel();
    unawaited(_network?.cancel());
    unawaited(_client?.dispose());
    _client = null;
    super.dispose();
  }
}

/// The person's own name, never their customers' or their store's. Null while
/// the account only has one of the app's stand-in names.
String? assistantVisitorName(AuthState auth) {
  final name =
      (auth.userType == 'merchant'
              ? auth.displayName
              : auth.effectiveCustomerName)
          ?.trim() ??
      '';
  const standIns = {'', 'حسابي', 'حساب العميل', 'مستخدم', 'التاجر'};
  return standIns.contains(name) ? null : name;
}

/// Lives as long as a home screen or the assistant's page shows it, and starts
/// over for another account. Only read it when [assistantChannelProvider] has
/// a channel.
final assistantProvider =
    StateNotifierProvider.autoDispose<AssistantController, AssistantState>((
      ref,
    ) {
      final config = ref.watch(assistantChannelProvider);
      if (config == null) throw StateError('No assistant channel');
      final owner = ref.watch(
        authControllerProvider.select((auth) => auth.userId),
      );
      final controller = AssistantController(
        config: config,
        store: AssistantStore(owner ?? ''),
        buildClient: ref.watch(assistantClientProvider),
        identity: owner == null
            ? null
            : AssistantIdentity(
                owner,
                profile: () {
                  final auth = ref.read(authControllerProvider);
                  return (
                    assistantVisitorName(auth),
                    auth.phoneNumber,
                    auth.avatarPath,
                  );
                },
                unsent: () async =>
                    (await const PendingSettings().list(owner)).any(
                      (change) =>
                          !change.refused &&
                          (change.key == SettingsSync.profileKey ||
                              change.key == SettingsSync.avatarKey),
                    ),
              ),
        visitorName: () =>
            assistantVisitorName(ref.read(authControllerProvider)),
        networkChanges: Connectivity().onConnectivityChanged.map(
          (networks) => networks.any((n) => n != ConnectivityResult.none),
        ),
      );
      // Signing out empties the account for a moment before the page closes.
      if (owner != null) unawaited(controller.connect());
      return controller;
    });
