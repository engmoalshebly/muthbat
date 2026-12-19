import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Outcome of a password check or change made through `change-password`.
enum AccountPasswordResult {
  success,
  wrongPassword,
  weakPassword,
  samePassword,
  rateLimited,
  sessionRequired,
  offline,
  failed,
}

/// The signed-in holder proves the current password on the server; the
/// server alone changes it. Nothing here touches the local session.
class AccountPasswordService {
  AccountPasswordService({SupabaseClient? client}) : _injected = client;

  static final instance = AccountPasswordService();
  final SupabaseClient? _injected;
  SupabaseClient get _client => _injected ?? Supabase.instance.client;

  Future<AccountPasswordResult> change({
    required String currentPassword,
    required String newPassword,
  }) =>
      _call({'current_password': currentPassword, 'new_password': newPassword});

  /// Proves the current password without changing anything.
  Future<AccountPasswordResult> verify(String currentPassword) =>
      _call({'current_password': currentPassword, 'verify_only': true});

  Future<AccountPasswordResult> _call(Map<String, dynamic> body) async {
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
