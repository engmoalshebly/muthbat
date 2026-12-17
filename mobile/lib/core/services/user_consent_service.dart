import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:muthbat/core/config/legal_support_config.dart';
import 'package:muthbat/core/config/supabase_config.dart';
import 'package:muthbat/features/merchant/data/merchant_api_exception.dart';

/// يسجّل موافقة المستخدم على الشروط وسياسة الخصوصية في `public.user_consents`.
class UserConsentService {
  UserConsentService._();

  /// Device-wide flag used by an earlier build. It was not tied to an
  /// account, so it is only ever deleted, never trusted.
  static const _legacyPendingSignupKey =
      'muthbat_pending_signup_consent_version';
  static const _requiredTypes = ['terms', 'privacy'];

  /// Serializes recording per user so the sign-up call and the home-screen
  /// gate cannot both insert the same consent rows.
  static final Map<String, Future<void>> _inFlight = {};

  static String _acceptedKey(String userId, String version) =>
      'muthbat_consent_${userId}_$version';

  static String _pendingKey(String userId) =>
      'muthbat_pending_signup_consent_$userId';

  /// Network failures (offline, DNS, timeouts) must not lock the user out of
  /// their local data. Every other failure is treated as "not accepted".
  @visibleForTesting
  static bool isTransientError(Object error) =>
      error is TimeoutException || MerchantApiException.isNetworkError(error);

  /// Called right after a new account signs in. The user ticked the terms box
  /// on the registration screen, so remember that for this account first,
  /// then try to record it. Never throws: if recording fails now, the
  /// home-screen gate records it on the next check.
  static Future<void> recordSignupConsent(
    String userId, {
    String version = LegalSupportConfig.legalDocumentVersion,
    SupabaseClient? client,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_pendingKey(userId), version);
      await prefs.remove(_legacyPendingSignupKey);
      await recordConsents(
        userId: userId,
        source: 'signup',
        version: version,
        client: client,
      );
    } catch (error) {
      debugPrint('[UserConsentService] signup consent not recorded yet: $error');
    }
  }

  static Future<void> recordConsents({
    required String userId,
    required String source,
    String version = LegalSupportConfig.legalDocumentVersion,
    SupabaseClient? client,
  }) {
    final key = '$userId:$version';
    final previous = _inFlight[key] ?? Future<void>.value();
    final next = previous
        .catchError((_) {})
        .then(
          (_) => _recordConsents(
            userId: userId,
            source: source,
            version: version,
            client: client,
          ),
        );
    _inFlight[key] = next;
    return next.whenComplete(() {
      if (identical(_inFlight[key], next)) _inFlight.remove(key);
    });
  }

  static Future<void> _recordConsents({
    required String userId,
    required String source,
    required String version,
    SupabaseClient? client,
  }) async {
    final supa =
        client ?? (SupabaseConfig.cloudReady ? Supabase.instance.client : null);
    if (supa == null || supa.auth.currentUser?.id != userId) {
      throw StateError('Consent can only be recorded for the signed-in user');
    }

    final existingRows = await supa
        .from('user_consents')
        .select('type')
        .eq('user_id', userId)
        .eq('document_version', version)
        .eq('granted', true)
        .timeout(const Duration(seconds: 12));
    final existing = {for (final row in existingRows) row['type']?.toString()};
    final missing = _requiredTypes
        .where((type) => !existing.contains(type))
        .toList();
    if (missing.isNotEmpty) {
      await supa
          .from('user_consents')
          .insert([
            for (final type in missing)
              {
                'user_id': userId,
                'type': type,
                'document_version': version,
                'granted': true,
                'metadata': {'source': source},
              },
          ])
          .timeout(const Duration(seconds: 12));
    }

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_acceptedKey(userId, version), true);
    await prefs.remove(_pendingKey(userId));
  }

  /// Whether [userId] has accepted [version].
  ///
  /// Returns `true` when consent is recorded (or was given at sign-up on this
  /// device and is now recorded), and also when the check cannot reach the
  /// server, so offline work is never interrupted. Any other failure returns
  /// `false`, so the consent prompt is shown.
  static Future<bool> hasAcceptedCurrentVersion(
    String userId, {
    String version = LegalSupportConfig.legalDocumentVersion,
    SupabaseClient? client,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_acceptedKey(userId, version)) == true) return true;

    final supa =
        client ?? (SupabaseConfig.cloudReady ? Supabase.instance.client : null);
    // Local-only mode has no account to attach consent to.
    if (supa == null) return true;
    // Another account is signed in; the next check for that account decides.
    if (supa.auth.currentUser?.id != userId) return true;

    try {
      if (prefs.getString(_pendingKey(userId)) == version) {
        await recordConsents(
          userId: userId,
          source: 'signup',
          version: version,
          client: supa,
        );
        return true;
      }

      final rows = await supa
          .from('user_consents')
          .select('type')
          .eq('user_id', userId)
          .eq('document_version', version)
          .eq('granted', true)
          .timeout(const Duration(seconds: 10));
      final types = {for (final r in rows) r['type']?.toString()};
      final accepted = _requiredTypes.every(types.contains);
      if (accepted) {
        await prefs.setBool(_acceptedKey(userId, version), true);
      }
      return accepted;
    } catch (error) {
      if (isTransientError(error)) return true;
      debugPrint('[UserConsentService] consent check failed: $error');
      return false;
    }
  }
}
