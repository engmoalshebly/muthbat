import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../presentation/validators/auth_validators.dart';

/// Outcome of a password check or change made through `change-password`.
enum AccountPasswordResult {
  success,

  /// The password was changed, but this device could not open a session with
  /// it; the person signs in again with the new password.
  signInAgain,
  wrongPassword,
  weakPassword,
  samePassword,
  rateLimited,
  sessionRequired,
  offline,
  failed,
}

/// The signed-in holder proves the current password on the server; the
/// server alone changes it.
///
/// The server ends every session of the account when its password changes,
/// this device's included, so a change is followed by signing in here with
/// the new password. Without that the device looks signed in until its token
/// runs out, then stops syncing and asks for a sign-in for no visible reason.
class AccountPasswordService {
  AccountPasswordService({SupabaseClient? client}) : _injected = client;

  static final instance = AccountPasswordService();
  final SupabaseClient? _injected;
  SupabaseClient get _client => _injected ?? Supabase.instance.client;

  /// Time between attempts to sign in again after a change.
  @visibleForTesting
  static Duration signInRetryDelay = const Duration(seconds: 2);

  /// The new password is saved with 0-9 digits, like every new password.
  Future<AccountPasswordResult> change({
    required String currentPassword,
    required String newPassword,
  }) async {
    final next = AuthValidators.normalizePasswordDigits(newPassword);
    final result = await _withCurrent(
      currentPassword,
      (current) => send({'current_password': current, 'new_password': next}),
    );
    if (result == AccountPasswordResult.success) {
      return await _signInWith(next, attempts: 3)
          ? AccountPasswordResult.success
          : AccountPasswordResult.signInAgain;
    }
    // On a weak connection the server may have made the change and its answer
    // been lost. The new password signs in only if it did.
    if (result == AccountPasswordResult.offline &&
        await _signInWith(next, attempts: 1)) {
      return AccountPasswordResult.success;
    }
    return result;
  }

  Future<bool> _signInWith(String password, {required int attempts}) async {
    for (var attempt = 1; ; attempt++) {
      try {
        await signIn(password);
        return true;
      } on AuthRetryableFetchException {
        // The network again: worth another attempt.
      } on AuthException {
        return false;
      } catch (e) {
        debugPrint('[AccountPassword] sign-in ${e.runtimeType}');
      }
      if (attempt >= attempts) return false;
      await Future<void>.delayed(signInRetryDelay);
    }
  }

  /// Opens a new session for the signed-in account with [password].
  @visibleForTesting
  Future<void> signIn(String password) async {
    final user = _client.auth.currentUser;
    final phone = user?.phone;
    final email = user?.email;
    if (phone != null && phone.isNotEmpty) {
      await _client.auth
          .signInWithPassword(
            phone: phone.startsWith('+') ? phone : '+$phone',
            password: password,
          )
          .timeout(const Duration(seconds: 20));
    } else if (email != null && email.isNotEmpty) {
      await _client.auth
          .signInWithPassword(email: email, password: password)
          .timeout(const Duration(seconds: 20));
    } else {
      throw const AuthException('No password sign-in for this account.');
    }
  }

  /// Proves the current password without changing anything.
  Future<AccountPasswordResult> verify(String currentPassword) => _withCurrent(
    currentPassword,
    (current) => send({'current_password': current, 'verify_only': true}),
  );

  /// An older password may have been saved with Arabic digits: when the 0-9
  /// form is refused, the password as typed is tried once.
  Future<AccountPasswordResult> _withCurrent(
    String currentPassword,
    Future<AccountPasswordResult> Function(String current) attempt,
  ) async {
    final forms = AuthValidators.passwordCandidates(currentPassword);
    var result = await attempt(forms.first);
    if (result == AccountPasswordResult.wrongPassword && forms.length > 1) {
      result = await attempt(forms.last);
    }
    return result;
  }

  /// One request to `change-password`.
  @visibleForTesting
  Future<AccountPasswordResult> send(Map<String, dynamic> body) async {
    if (_client.auth.currentSession == null) {
      return AccountPasswordResult.sessionRequired;
    }
    try {
      final response = await _client.functions
          .invoke('change-password', body: body)
          .timeout(const Duration(seconds: 30));
      return response.data is Map && response.data['success'] == true
          ? AccountPasswordResult.success
          : AccountPasswordResult.failed;
    } on FunctionException catch (e) {
      final details = e.details;
      final code = details is Map && details['error'] is Map
          ? details['error']['code']
          : null;
      return switch (code) {
        'wrong_password' => AccountPasswordResult.wrongPassword,
        'weak_password' => AccountPasswordResult.weakPassword,
        'same_password' => AccountPasswordResult.samePassword,
        _ when e is FunctionsFetchException => AccountPasswordResult.offline,
        _ when e.status == 429 => AccountPasswordResult.rateLimited,
        _ when e.status == 401 => AccountPasswordResult.sessionRequired,
        _ => AccountPasswordResult.failed,
      };
    } on TimeoutException {
      return AccountPasswordResult.offline;
    } on SocketException {
      return AccountPasswordResult.offline;
    } catch (e) {
      debugPrint('[AccountPassword] ${e.runtimeType}');
      return AccountPasswordResult.offline;
    }
  }

  static String message(AccountPasswordResult result) => switch (result) {
    AccountPasswordResult.success => 'تم بنجاح',
    AccountPasswordResult.signInAgain =>
      'تم تغيير كلمة المرور. سجّل الدخول بالكلمة الجديدة لتستمر المزامنة',
    AccountPasswordResult.wrongPassword => 'كلمة المرور الحالية غير صحيحة',
    AccountPasswordResult.weakPassword =>
      'كلمة المرور الجديدة ضعيفة. استخدم 8 أحرف أو أرقام على الأقل',
    AccountPasswordResult.samePassword =>
      'كلمة المرور الجديدة يجب أن تختلف عن الحالية',
    AccountPasswordResult.rateLimited =>
      'محاولات كثيرة. حاول مرة أخرى بعد ساعة',
    AccountPasswordResult.sessionRequired =>
      'انتهت جلسة الدخول. سجّل الدخول ثم أعد المحاولة',
    AccountPasswordResult.offline =>
      'تعذر الاتصال بالخادم — تحقق من اتصالك بالإنترنت',
    AccountPasswordResult.failed => 'تعذر إكمال الطلب الآن. حاول بعد قليل',
  };
}
