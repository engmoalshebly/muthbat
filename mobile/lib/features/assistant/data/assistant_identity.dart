import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/config/supabase_config.dart';
import '../../../core/security/cloud_session.dart';

/// Proves to the assistant's service whose account this is, through
/// `assistant-identity` on the server. The server signs, reads the person's
/// own profile and writes it in the service; the app holds no secret.
class AssistantIdentity {
  AssistantIdentity(
    this.accountId, {
    this.profile,
    this.unsent,
    SupabaseClient? client,
  }) : _injected = client;

  final String accountId;

  /// What the profile holds now, to tell a changed one from one already sent.
  final Object? Function()? profile;

  /// Whether a change made to it on this phone still waits for the server.
  final Future<bool> Function()? unsent;

  final SupabaseClient? _injected;
  SupabaseClient get _client => _injected ?? Supabase.instance.client;

  String? _token;
  DateTime _tokenEnds = DateTime(0);
  (Object?,)? _shared;

  /// A notebook used without signing in has nothing to prove and talks to the
  /// assistant as a visitor. An expired session still counts: it is renewed
  /// when the connection is made.
  bool get available =>
      (_injected != null || SupabaseConfig.cloudReady) &&
      _client.auth.currentSession?.user.id == accountId;

  /// One token serves every connection made until shortly before it ends.
  Future<String> token() async {
    final held = _token;
    if (held != null && DateTime.now().isBefore(_tokenEnds)) return held;
    final data = await _call(const {});
    final token = data['token'];
    final seconds = data['expires_in'];
    if (token is! String || seconds is! int) {
      throw const FormatException('Invalid assistant identity');
    }
    _tokenEnds = DateTime.now().add(Duration(seconds: seconds - 60));
    return _token = token;
  }

  /// Sends the profile when it has not been sent since the app was opened or
  /// has changed. A failure, or a change the server does not have yet, never
  /// holds a question back; the next question tries again.
  Future<void> shareProfile() async {
    final now = (profile?.call(),);
    if (now == _shared) return;
    _shared = now;
    var current = false;
    try {
      // The server shares its own copy, which is the old one until then.
      final waiting = await unsent?.call() ?? false;
      await _call(const {'share_profile': true});
      current = !waiting;
    } catch (_) {
      // The next question tries again.
    }
    if (!current && _shared == now) _shared = null;
  }

  Future<Map<dynamic, dynamic>> _call(Map<String, dynamic> body) async {
    if (_client.auth.currentSession?.isExpired == true) {
      await _client.auth.refreshSession().timeout(const Duration(seconds: 8));
    }
    requireCloudSession(_client, accountId);
    final response = await _client.functions
        .invoke('assistant-identity', body: body)
        .timeout(const Duration(seconds: 30));
    final data = response.data;
    if (data is! Map) {
      throw const FormatException('Invalid assistant identity');
    }
    return data;
  }
}
