import 'package:muthbat/app/theme/app_scale.dart';
import 'package:flutter/material.dart';

import '../../app/theme/app_colors.dart';
import '../../core/security/app_lock_service.dart';
import '../../core/security/biometric_auth.dart';
import '../../core/config/supabase_config.dart';
import '../auth/data/account_password_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../auth/presentation/widgets/pin_code_fields.dart';
import '../../core/security/device_wipe.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Full-screen PIN/biometric gate. Rendered by [AppLockOverlay] on top of
/// whatever the app was showing — never pushed as a route, so there is no
/// back-navigation path around it.
class AppLockScreen extends StatefulWidget {
  const AppLockScreen({
    super.key,
    required this.onUnlocked,
    this.hasAccountSession,
    this.verifyPassword,
    this.wipeDevice,
  });

  final VoidCallback onUnlocked;

  /// Test seams; default to the signed-in Supabase session and the
  /// server-side password check.
  final bool Function()? hasAccountSession;
  final Future<AccountPasswordResult> Function(String password)? verifyPassword;
  final Future<void> Function()? wipeDevice;

  @override
  State<AppLockScreen> createState() => _AppLockScreenState();
}

class _AppLockScreenState extends State<AppLockScreen> {
  final _pinKey = GlobalKey<PinCodeFieldsState>();
  String? _error;
  bool _checking = false;
  bool _showBiometricButton = false;
  bool _autoPromptDone = false;
  bool _wiped = false;

  @override
  void initState() {
    super.initState();
    AppLockService.instance.biometricEnabled.then((enabled) {
      if (!mounted) return;
      setState(() => _showBiometricButton = enabled);
      if (enabled) _tryBiometric(auto: true);
    });
  }

  Future<void> _tryBiometric({bool auto = false}) async {
    if (auto && _autoPromptDone) return;
    if (auto) _autoPromptDone = true;
    if (!await BiometricAuth.instance.isAvailable) {
      if (!auto && mounted) {
        setState(
          () =>
              _error = 'لا توجد بصمة أو وجه مسجّل في الهاتف الآن. افتح بالرمز.',
        );
      }
      return;
    }
    final result = await BiometricAuth.instance.attempt(
      reason: 'افتح قفل التطبيق',
    );
    if (!mounted) return;
    if (result.succeeded) {
      widget.onUnlocked();
    } else if (!auto && result.message != null) {
      setState(() => _error = result.message);
    }
  }

  Future<void> _submitPin(String pin) async {
    if (_checking) return;
    setState(() {
      _checking = true;
      _error = null;
    });
    final ok = await AppLockService.instance.verifyPin(pin);
    if (!mounted) return;
    if (ok) {
      widget.onUnlocked();
      return;
    }
    // Covers the attempt that started the wait, not only later ones.
    final message = await AppLockService.instance.pinRefusalMessage();
    if (!mounted) return;
    setState(() {
      _checking = false;
      _error = message;
    });
    _pinKey.currentState?.clear();
  }

  bool _accountSession() {
    final override = widget.hasAccountSession;
    if (override != null) return override();
    if (!SupabaseConfig.cloudReady) return false;
    try {
      return Supabase.instance.client.auth.currentSession != null;
    } catch (_) {
      return false;
    }
  }

  /// A forgotten PIN is reset only by the account holder: the account
  /// password is checked on the server. Signing out instead would leave the
  /// device notebook, which opens without an account, unprotected.
  Future<void> _forgotPin() async {
    if (!_accountSession()) {
      // No account can vouch for the person, so the only way past the lock
      // is erasing what it protects. iOS has no "clear app data" of its own.
      final wipe = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('نسيت رمز القفل؟'),
          content: const Text(
            'لا يوجد حساب مسجّل الدخول على هذا الجهاز، فلا يمكن التحقق منك. '
            'الطريقة الوحيدة لإزالة القفل هي مسح كل بيانات التطبيق من هذا '
            'الجهاز: دفاتر الجهاز، والنسخ المحلية للحسابات، وكل ما لم يُرفع '
            'إلى الخادم. ما وصل إلى حسابك يبقى، ويمكنك بعدها استعادة دفترك من '
            'نسخة احتياطية محفوظة خارج التطبيق.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('رجوع'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text(
                'مسح بيانات التطبيق',
                style: TextStyle(color: AppColors.error),
              ),
            ),
          ],
        ),
      );
      if (wipe != true || !mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const _ConfirmWipeDialog(),
      );
      if (confirmed != true || !mounted) return;
      setState(() => _checking = true);
      await (widget.wipeDevice ?? wipeThisDevice)();
      if (mounted) {
        setState(() {
          _checking = false;
          _wiped = true;
        });
      }
      return;
    }
    final verified = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ForgotPinDialog(
        verify: widget.verifyPassword ?? AccountPasswordService.instance.verify,
      ),
    );
    if (verified != true || !mounted) return;
    await AppLockService.instance.disable();
    if (mounted) widget.onUnlocked();
  }

  Widget _wipedNotice() => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      const Icon(
        Icons.check_circle_outline_rounded,
        color: AppColors.white,
        size: 44,
      ),
      const SizedBox(height: 16),
      const Text(
        'مُسحت بيانات التطبيق من هذا الجهاز',
        textAlign: TextAlign.center,
        style: TextStyle(
          color: AppColors.white,
          fontSize: AppTypeSize.section,
          fontWeight: FontWeight.bold,
        ),
      ),
      const SizedBox(height: 12),
      const Text(
        'أُزيل القفل. أغلق التطبيق تمامًا ثم افتحه من جديد لتبدأ.',
        textAlign: TextAlign.center,
        style: TextStyle(color: AppColors.white),
      ),
      if (defaultTargetPlatform == TargetPlatform.android) ...[
        const SizedBox(height: 20),
        FilledButton(
          onPressed: () => SystemNavigator.pop(),
          child: const Text('إغلاق التطبيق'),
        ),
      ],
    ],
  );

  @override
  Widget build(BuildContext context) {
    if (_wiped) {
      return PopScope(
        canPop: false,
        child: Directionality(
          textDirection: TextDirection.rtl,
          child: Material(
            color: AppColors.primaryDark,
            child: SafeArea(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(AppSpace.xxl),
                  child: _wipedNotice(),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return PopScope(
      canPop: false,
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Material(
          color: AppColors.primaryDark,
          child: SafeArea(
            child: Center(
              child: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.all(AppSpace.xxl),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.lock_outline_rounded,
                        color: AppColors.white,
                        size: 44,
                      ),
                      const SizedBox(height: 16),
                      const Text(
                        'أدخل رمز القفل',
                        style: TextStyle(
                          color: AppColors.white,
                          fontSize: AppTypeSize.section,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 24),
                      Opacity(
                        opacity: _checking ? 0.5 : 1,
                        child: IgnorePointer(
                          ignoring: _checking,
                          child: PinCodeFields(
                            key: _pinKey,
                            obscureText: true,
                            length: 6,
                            onCompleted: _submitPin,
                          ),
                        ),
                      ),
                      if (_error != null) ...[
                        const SizedBox(height: 16),
                        Text(
                          _error!,
                          style: const TextStyle(color: AppColors.redAccent),
                        ),
                      ],
                      const SizedBox(height: 16),
                      TextButton(
                        onPressed: _checking ? null : _forgotPin,
                        child: const Text(
                          'نسيت الرمز؟',
                          style: TextStyle(color: AppColors.white),
                        ),
                      ),
                      if (_showBiometricButton) ...[
                        const SizedBox(height: 8),
                        TextButton.icon(
                          onPressed: () => _tryBiometric(),
                          icon: const Icon(
                            Icons.fingerprint,
                            color: AppColors.white,
                          ),
                          label: const Text(
                            'استخدام البصمة',
                            style: TextStyle(color: AppColors.white),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ForgotPinDialog extends StatefulWidget {
  const _ForgotPinDialog({required this.verify});

  final Future<AccountPasswordResult> Function(String password) verify;

  @override
  State<_ForgotPinDialog> createState() => _ForgotPinDialogState();
}

class _ForgotPinDialogState extends State<_ForgotPinDialog> {
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    if (_password.text.isEmpty) {
      setState(() => _error = 'أدخل كلمة مرور حسابك');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final result = await widget.verify(_password.text);
    if (!mounted) return;
    if (result == AccountPasswordResult.success) {
      Navigator.pop(context, true);
      return;
    }
    setState(() {
      _busy = false;
      _error = result == AccountPasswordResult.wrongPassword
          ? 'كلمة المرور غير صحيحة'
          : AccountPasswordService.message(result);
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('نسيت رمز القفل؟'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'أدخل كلمة مرور حسابك لإلغاء القفل. يتطلب ذلك اتصالًا بالإنترنت. '
          'بعدها يمكنك تعيين رمز جديد من إعدادات قفل التطبيق.',
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _password,
          obscureText: true,
          autofocus: true,
          enabled: !_busy,
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(
            labelText: 'كلمة مرور الحساب',
            errorText: _error,
            errorMaxLines: 3,
          ),
          onSubmitted: (_) => _submit(),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: _busy ? null : () => Navigator.pop(context, false),
        child: const Text('إلغاء'),
      ),
      FilledButton(
        onPressed: _busy ? null : _submit,
        child: _busy
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Text('إلغاء القفل'),
      ),
    ],
  );
}

/// Second confirmation: the word must be typed, so erasing the device is
/// never one mistaken tap.
class _ConfirmWipeDialog extends StatefulWidget {
  const _ConfirmWipeDialog();

  @override
  State<_ConfirmWipeDialog> createState() => _ConfirmWipeDialogState();
}

class _ConfirmWipeDialogState extends State<_ConfirmWipeDialog> {
  final _word = TextEditingController();

  @override
  void dispose() {
    _word.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ready = _word.text.trim() == 'مسح';
    return AlertDialog(
      title: const Text('تأكيد المسح'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('لا يمكن التراجع عن هذا. اكتب كلمة «مسح» للتأكيد.'),
          const SizedBox(height: 12),
          TextField(
            controller: _word,
            autofocus: true,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(hintText: 'مسح'),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('رجوع'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: AppColors.error),
          onPressed: ready ? () => Navigator.pop(context, true) : null,
          child: const Text('مسح كل البيانات'),
        ),
      ],
    );
  }
}
