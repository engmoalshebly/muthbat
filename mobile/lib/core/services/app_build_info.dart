import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The version of the installed app, as the device's package manager reports
/// it: never a number kept by hand in the code.
///
/// Build 0 means "unknown" (another platform, a test, or a failed read). An
/// unknown build is never treated as too old.
@immutable
class AppBuildInfo {
  const AppBuildInfo({required this.versionName, required this.buildNumber});

  static const unknown = AppBuildInfo(versionName: '', buildNumber: 0);

  /// The name people see, such as `0.2.25`.
  final String versionName;

  /// Android's versionCode, such as `6109`.
  final int buildNumber;

  bool get isKnown => buildNumber > 0;

  static const _channel = MethodChannel('muthbat/app_info');
  static AppBuildInfo _current = unknown;

  /// What [load] last read; [unknown] before that.
  static AppBuildInfo get current => _current;

  /// Asks MainActivity once at start-up. Never throws.
  static Future<AppBuildInfo> load() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return _current = unknown;
    }
    try {
      final answer = await _channel
          .invokeMapMethod<String, Object?>('getBuildInfo')
          .timeout(const Duration(seconds: 2));
      final code = answer?['versionCode'];
      final name = answer?['versionName'];
      _current = AppBuildInfo(
        versionName: name is String ? name.trim() : '',
        buildNumber: code is int && code > 0 ? code : 0,
      );
    } catch (error) {
      debugPrint('[AppBuildInfo] unavailable: ${error.runtimeType}');
      _current = unknown;
    }
    return _current;
  }

  /// Headers that tell the server which build is calling. Empty when the
  /// build is unknown, and on the web, where an extra header would need the
  /// server's permission for every request.
  Map<String, String> get requestHeaders {
    if (kIsWeb || !isKnown) return const {};
    return {
      'X-App-Build': '$buildNumber',
      // Anything else would make every request fail as a malformed header.
      if (RegExp(r'^[0-9A-Za-z.+_-]{1,40}$').hasMatch(versionName))
        'X-App-Version': versionName,
    };
  }

  @visibleForTesting
  static void debugSetCurrent(AppBuildInfo value) => _current = value;
}
