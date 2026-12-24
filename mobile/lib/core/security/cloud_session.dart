import 'package:supabase_flutter/supabase_flutter.dart';

/// The server cannot be used now: signed out, or the session could not be
/// renewed without a connection. Saved data stays usable.
class CloudSessionUnavailable extends StateError {
  CloudSessionUnavailable([
    super.message = 'العمل المحلي متاح. سجّل الدخول لاستكمال المزامنة.',
  ]);
}

/// A cached notebook identity is never sufficient for a cloud operation.
bool canUseCloudSession(Session? session, String? accountId) =>
    session != null &&
    !session.isExpired &&
    accountId != null &&
    session.user.id == accountId;

void requireCloudSession(SupabaseClient client, String? accountId) {
  if (!canUseCloudSession(client.auth.currentSession, accountId)) {
    throw CloudSessionUnavailable();
  }
}
