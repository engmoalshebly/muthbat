import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../../core/database/app_database.dart';
import '../../../core/database/saved_pages.dart';
import 'assistant_message.dart';

/// The conversation on this device. It lives in the account's own encrypted
/// database, so another account on the same phone never sees it and deleting
/// the account removes it.
class AssistantStore {
  AssistantStore(this.owner);

  final String owner;
  static const _conversation = 'assistant:conversation';

  /// Enough to scroll back through; the service keeps no history to fetch.
  static const keptMessages = 200;

  /// The service recognises a returning visitor by this key. The package
  /// would keep one per phone; here each account has its own.
  late final FlutterSecureStorage session = _AccountSession(owner);

  /// One write at a time, so an older copy never replaces a newer one, and
  /// reading waits for them: a screen that opens right after another closes
  /// must find what was just written.
  static Future<void> _writes = Future.value();

  Future<void> _write(String page, Map<String, dynamic> content) =>
      _writes = _writes
          .then((_) => SavedPages.write(owner, page, content))
          .catchError((_) {});

  /// Null when the account's database cannot be read now, which must not pass
  /// for an empty conversation: the next message would be saved over it.
  Future<List<AssistantMessage>?> load() async {
    await _writes;
    if (AppDatabase.instance.accountId != owner) return null;
    try {
      final page = await SavedPages.read(
        _conversation,
        owner: owner,
        strict: true,
      );
      return [
        for (final row in SavedPages.rows(page?['messages']))
          ?AssistantMessage.fromMap(row),
      ];
    } catch (_) {
      return null;
    }
  }

  Future<void> save(List<AssistantMessage> messages) {
    final extra = messages.length - keptMessages;
    return _write(_conversation, {
      'messages': [
        for (final message in extra > 0 ? messages.skip(extra) : messages)
          message.toMap(),
      ],
    });
  }

  /// Forgets the messages and the visitor, so the service starts afresh too.
  Future<void> clear() async {
    await save(const []);
    await _write(_AccountSession.page, const {});
  }
}

/// Hands the package the account's database in place of the phone-wide secure
/// storage, which also holds the database keys.
class _AccountSession extends FlutterSecureStorage {
  const _AccountSession(this.owner);

  final String owner;
  static const page = 'assistant:session';

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => (await SavedPages.read(page, owner: owner))?[key] as String?;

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
  }) => SavedPages.write(owner, page, {key: ?value});

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) => SavedPages.write(owner, page, const {});
}
