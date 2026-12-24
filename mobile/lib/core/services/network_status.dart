import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

import '../config/supabase_config.dart';

/// Shown before a step that only works online, instead of letting it run
/// into a sign-in form or a long wait.
const needsInternetText =
    'هذه الخطوة تحتاج إلى إنترنت. تحقق من اتصالك ثم أعد المحاولة.';

/// Whether the server can be reached at all. Only a clear "no" counts as
/// offline: a slow or unknown network lets the request itself decide.
class NetworkStatus {
  NetworkStatus._();

  @visibleForTesting
  static Future<bool> Function()? debugOnline;

  /// Ends a page's refresh at once when the server cannot be reached; the
  /// request itself would be repeated for several seconds first.
  static Future<void> check() async {
    if (!await isOnline()) throw const SocketException('offline');
  }

  static Future<bool> isOnline() async {
    final override = debugOnline;
    if (override != null) return override();
    try {
      final networks = await Connectivity().checkConnectivity().timeout(
        const Duration(seconds: 2),
      );
      if (networks.every((n) => n == ConnectivityResult.none)) return false;
      // Connected to Wi-Fi that leads nowhere, or mobile data used up.
      final host = Uri.parse(SupabaseConfig.effectiveUrl).host;
      if (host.isEmpty) return true;
      await InternetAddress.lookup(host).timeout(const Duration(seconds: 4));
      return true;
    } on SocketException {
      return false;
    } catch (_) {
      return true;
    }
  }
}
