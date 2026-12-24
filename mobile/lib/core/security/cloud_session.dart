import 'package:supabase_flutter/supabase_flutter.dart';

import '../config/supabase_config.dart';
import '../database/app_database.dart';
import '../services/network_status.dart';

/// A cached notebook identity is never sufficient for a cloud operation.
bool canUseCloudSession(Session? session, String? accountId) =>
    session != null &&
    !session.isExpired &&
    accountId != null &&
    session.user.id == accountId;

/// The account's data on this device stays usable; only the server step waits
/// for a renewed session.
class CloudSessionRequired extends StateError {
  CloudSessionRequired([
    super.message = 'العمل المحلي متاح. سجّل الدخول لاستكمال المزامنة.',
  ]);
}

void requireCloudSession(SupabaseClient client, String? accountId) {
  if (!canUseCloudSession(client.auth.currentSession, accountId)) {
    throw CloudSessionRequired();
  }
}

/// Before a page reads the server: ends at once when it cannot be reached and
/// renews an expired session. [injected] is a test's own repository.
Future<void> openCloudSession({bool injected = false}) async {
  await NetworkStatus.check();
  if (injected) return;
  if (!SupabaseConfig.cloudReady) throw CloudSessionRequired();
  final auth = Supabase.instance.client.auth;
  if (auth.currentSession?.isExpired == true) {
    await auth.refreshSession().timeout(const Duration(seconds: 8));
  }
  requireCloudSession(Supabase.instance.client, AppDatabase.instance.accountId);
}

/// [error] waits for the person to sign in again, not for internet: the
/// server is reachable and no session is left to renew.
Future<bool> needsSignIn(Object error) async {
  if (error is! CloudSessionRequired || !SupabaseConfig.cloudReady) {
    return false;
  }
  try {
    if (Supabase.instance.client.auth.currentSession != null) return false;
  } catch (_) {
    return false;
  }
  return NetworkStatus.isOnline();
}
