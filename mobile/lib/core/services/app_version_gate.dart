import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config/supabase_config.dart';
import 'app_build_info.dart';

/// What the server's policy means for the build installed on this device.
enum AppVersionStatus {
  /// Nothing to do, or nothing known: the build or the policy could not be
  /// read.
  ok,

  /// A newer build exists; this one keeps working in full.
  updateAvailable,

  /// This build is older than the server accepts: it keeps recording on the
  /// device, but does not synchronise until it is updated.
  updateRequired,
}

/// The server's answer to `app_version_policy`.
@immutable
class AppVersionPolicy {
  const AppVersionPolicy({
    required this.minBuild,
    required this.latestBuild,
    this.updateUrl,
    this.message,
  });

  /// Builds below this must update. 0 asks nothing.
  final int minBuild;

  /// Builds below this are told a newer one exists. 0 tells nothing.
  final int latestBuild;

  /// Where the newer build is downloaded; https only.
  final String? updateUrl;

  /// The operator's own words for the update page.
  final String? message;

  static const _maxMessageLength = 300;

  /// Null when the answer is not a policy, so a broken answer changes nothing.
  static AppVersionPolicy? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final minBuild = raw['minBuild'];
    final latestBuild = raw['latestBuild'];
    if (minBuild is! int || latestBuild is! int) return null;
    if (minBuild < 0 || latestBuild < 0) return null;
    final link = raw['updateUrl'];
    final text = raw['message'];
    final message = text is String ? text.trim() : '';
    return AppVersionPolicy(
      minBuild: minBuild,
      latestBuild: latestBuild,
      updateUrl: link is String && _httpsLink(link.trim()) != null
          ? link.trim()
          : null,
      message: message.isEmpty
          ? null
          : message.length > _maxMessageLength
          ? message.substring(0, _maxMessageLength)
          : message,
    );
  }

  static Uri? _httpsLink(String? link) {
    final uri = link == null ? null : Uri.tryParse(link);
    return uri != null && uri.scheme == 'https' && uri.host.isNotEmpty
        ? uri
        : null;
  }

  /// The download link, or null when there is none worth opening.
  Uri? get updateUri => _httpsLink(updateUrl);

  Map<String, Object?> toJson() => {
    'minBuild': minBuild,
    'latestBuild': latestBuild,
    'updateUrl': updateUrl,
    'message': message,
  };

  @override
  bool operator ==(Object other) =>
      other is AppVersionPolicy &&
      other.minBuild == minBuild &&
      other.latestBuild == latestBuild &&
      other.updateUrl == updateUrl &&
      other.message == message;

  @override
  int get hashCode => Object.hash(minBuild, latestBuild, updateUrl, message);
}

/// The whole decision. An unknown build (0) or a missing policy is [ok]:
/// doubt never stops a merchant from working.
AppVersionStatus appVersionStatus(int currentBuild, AppVersionPolicy? policy) {
  if (currentBuild <= 0 || policy == null) return AppVersionStatus.ok;
  if (currentBuild < policy.minBuild) return AppVersionStatus.updateRequired;
  if (currentBuild < policy.latestBuild) {
    return AppVersionStatus.updateAvailable;
  }
  return AppVersionStatus.ok;
}

/// Reads the server's version policy now and then, remembers the last answer
/// on the device so the decision also holds without internet, and says
/// whether this build should update.
///
/// An outdated build is never locked out of what is saved on the device: the
/// update page can be passed, and only synchronisation waits for the update.
class AppVersionGate extends ChangeNotifier {
  AppVersionGate._()
    : _buildOverride = null,
      _fetchOverride = null,
      _hasSessionOverride = null,
      _now = DateTime.now;

  @visibleForTesting
  AppVersionGate.forTesting({
    required int build,
    Future<Object?> Function(String platform)? fetch,
    bool Function()? hasSession,
    DateTime Function()? now,
  }) : _buildOverride = build,
       _fetchOverride = fetch,
       _hasSessionOverride = hasSession ?? (() => true),
       _now = now ?? DateTime.now;

  static final AppVersionGate instance = AppVersionGate._();

  /// What the sync status says while synchronisation waits for the update.
  static const String syncBlockedMessage = 'حدّث التطبيق لتعود المزامنة';

  /// How often the policy is read again after a good answer.
  static const Duration refreshInterval = Duration(hours: 6);

  /// While this build is refused the policy is read sooner, so a build that
  /// was refused by mistake is not held back for hours.
  static const Duration blockedRefreshInterval = Duration(minutes: 15);

  /// A failed read (no internet, a busy server) is not repeated at once.
  static const Duration retryAfterFailure = Duration(minutes: 5);

  static const Duration fetchTimeout = Duration(seconds: 8);

  static const String policyKey = 'app_version_gate.policy';
  static const String checkedAtKey = 'app_version_gate.checked_at';
  static const String dismissedBuildKey =
      'app_version_gate.dismissed_latest_build';

  final int? _buildOverride;
  final Future<Object?> Function(String platform)? _fetchOverride;
  final bool Function()? _hasSessionOverride;
  final DateTime Function() _now;

  AppVersionPolicy? _policy;
  DateTime? _checkedAt;
  DateTime? _lastAttemptAt;
  int? _dismissedLatestBuild;
  bool _continuedWithoutSync = false;
  Future<void>? _loading;
  Future<void>? _refreshing;

  /// The installed build; 0 when unknown.
  int get currentBuild => _buildOverride ?? AppBuildInfo.current.buildNumber;

  /// The last policy the server gave, from this run or an earlier one.
  AppVersionPolicy? get policy => _policy;

  AppVersionStatus get status => appVersionStatus(currentBuild, _policy);

  /// True while this build must update: synchronisation waits, and what is
  /// recorded meanwhile stays queued on the device.
  bool get syncBlocked => status == AppVersionStatus.updateRequired;

  /// Whether the full-screen update page is due. Passing it holds until the
  /// app is closed.
  bool get showRequiredPage => syncBlocked && !_continuedWithoutSync;

  /// Whether to mention the newer build: once for each newest build.
  bool get showUpdateNotice =>
      status == AppVersionStatus.updateAvailable &&
      _dismissedLatestBuild != _policy?.latestBuild;

  /// Reads the remembered policy. Safe to call more than once; never throws.
  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _dismissedLatestBuild = prefs.getInt(dismissedBuildKey);
      final checkedAt = prefs.getInt(checkedAtKey);
      final saved = prefs.getString(policyKey);
      final policy = saved == null
          ? null
          : AppVersionPolicy.tryParse(jsonDecode(saved));
      if (policy != null) {
        _policy = policy;
        _checkedAt = checkedAt == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(checkedAt);
      }
    } catch (error) {
      debugPrint('[AppVersionGate] saved policy unreadable: $error');
    }
    notifyListeners();
  }

  /// Asks the server when a read is due. Silent on every failure: without
  /// internet the remembered policy keeps deciding.
  Future<void> refresh({bool force = false}) =>
      _refreshing ??= _refresh(force).whenComplete(() => _refreshing = null);

  Future<void> _refresh(bool force) async {
    try {
      // An unknown build is never judged, so there is nothing to ask.
      if (currentBuild <= 0) return;
      await load();
      if (!_hasSession()) return;
      final now = _now();
      if (!force && !_isDue(now)) return;
      _lastAttemptAt = now;
      final policy = AppVersionPolicy.tryParse(
        await _fetch(_platform).timeout(fetchTimeout),
      );
      // Not a policy: keep the one we have.
      if (policy == null) return;
      _checkedAt = now;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(policyKey, jsonEncode(policy.toJson()));
      await prefs.setInt(checkedAtKey, now.millisecondsSinceEpoch);
      if (policy == _policy) return;
      _policy = policy;
      // A build refused again later gets its page again.
      if (!syncBlocked) _continuedWithoutSync = false;
      notifyListeners();
    } catch (error) {
      debugPrint('[AppVersionGate] check deferred: ${error.runtimeType}');
    }
  }

  bool _isDue(DateTime now) {
    final tried = _lastAttemptAt;
    if (tried != null) {
      final sinceTry = now.difference(tried);
      if (!sinceTry.isNegative && sinceTry < retryAfterFailure) return false;
    }
    final checked = _checkedAt;
    if (checked == null) return true;
    final age = now.difference(checked);
    // A clock moved backwards must not postpone the check indefinitely.
    if (age.isNegative) return true;
    return age >= (syncBlocked ? blockedRefreshInterval : refreshInterval);
  }

  /// «متابعة بدون مزامنة»: the page stays away until the app is closed.
  void continueWithoutSync() {
    if (_continuedWithoutSync) return;
    _continuedWithoutSync = true;
    notifyListeners();
  }

  /// The notice about the current newest build is not shown again.
  Future<void> dismissUpdateNotice() async {
    final latest = _policy?.latestBuild;
    if (latest == null || _dismissedLatestBuild == latest) return;
    _dismissedLatestBuild = latest;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(dismissedBuildKey, latest);
    } catch (error) {
      debugPrint('[AppVersionGate] dismissal not saved: $error');
    }
  }

  static String get _platform =>
      defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android';

  bool _hasSession() {
    final override = _hasSessionOverride;
    if (override != null) return override();
    if (!SupabaseConfig.cloudReady) return false;
    return Supabase.instance.client.auth.currentSession != null;
  }

  Future<Object?> _fetch(String platform) {
    final override = _fetchOverride;
    if (override != null) return override(platform);
    return Supabase.instance.client.rpc(
      'app_version_policy',
      params: {'p_platform': platform},
    );
  }

  /// Puts the gate in a known state without the device or the server.
  @visibleForTesting
  void debugSetPolicy(AppVersionPolicy? policy) {
    _policy = policy;
    _continuedWithoutSync = false;
    notifyListeners();
  }
}
