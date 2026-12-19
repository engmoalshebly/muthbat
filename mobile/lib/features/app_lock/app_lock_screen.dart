import 'package:muthbat/app/theme/app_scale.dart';
import 'package:flutter/material.dart';

import '../../app/theme/app_colors.dart';
import '../../core/security/app_lock_service.dart';
import '../../core/security/biometric_auth.dart';
import '../../core/config/supabase_config.dart';
import '../auth/data/account_password_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../auth/presentation/widgets/compact_auth_layout.dart';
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
  static const _pinLength = 6;
  String _pin = '';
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
      _pin = '';
    });
  }

  void _press(String digit) {
    if (_checking || _pin.length >= _pinLength) return;
    HapticFeedback.selectionClick();
    setState(() {
      _pin += digit;
      _error = null;
    });
    if (_pin.length == _pinLength) _submitPin(_pin);
  }

  void _backspace() {
    if (_checking || _pin.isEmpty) return;
    HapticFeedback.selectionClick();
    setState(() => _pin = _pin.substring(0, _pin.length - 1));
  }

  /// A hardware keyboard (or the emulator's) types into the pad too.
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final character = event.character;
    if (character != null && RegExp(r'^[0-9]$').hasMatch(character)) {
      _press(character);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.backspace) {
      _backspace();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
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
            child: _LockBackdrop(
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
          child: Focus(
            autofocus: true,
            onKeyEvent: _onKey,
            child: _LockBackdrop(
              child: LayoutBuilder(
                builder: (context, box) {
                  // Short screens get a smaller pad so everything, down to
                  // "forgot PIN", fits without scrolling.
                  final compact = box.maxHeight < 700;
                  return SingleChildScrollView(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(minHeight: box.maxHeight),
                      child: IntrinsicHeight(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpace.xxl,
                          ),
                          child: Column(
                            children: [
                              SizedBox(height: compact ? 16 : 36),
                              AuthBadge(size: compact ? 48 : 64),
                              SizedBox(height: compact ? 14 : 22),
                              const Text(
                                'أدخل رمز القفل',
                                style: TextStyle(
                                  color: AppColors.white,
                                  fontSize: AppTypeSize.amount,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                'التطبيق مقفل لحماية حساباتك',
                                style: TextStyle(
                                  color: AppColors.white.withValues(alpha: .78),
                                  fontSize: AppTypeSize.detail,
                                ),
                              ),
                              SizedBox(height: compact ? 20 : 30),
                              _PinDots(
                                length: _pinLength,
                                filled: _pin.length,
                                error: _error != null,
                              ),
                              SizedBox(
                                height: compact ? 52 : 64,
                                child: Center(
                                  child: _checking
                                      ? const SizedBox(
                                          width: 22,
                                          height: 22,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2.4,
                                            color: AppColors.white,
                                          ),
                                        )
                                      : _error == null
                                      ? null
                                      : Text(
                                          _error!,
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(
                                            color: AppColors.errorOnDark,
                                            fontSize: AppTypeSize.detail,
                                            fontWeight: FontWeight.w500,
                                            height: 1.45,
                                          ),
                                        ),
                                ),
                              ),
                              const Spacer(),
                              _PinPad(
                                keySize: compact ? 58 : 72,
                                enabled: !_checking,
                                onDigit: _press,
                                onBackspace: _backspace,
                                onBiometric: _showBiometricButton
                                    ? () => _tryBiometric()
                                    : null,
                              ),
                              const SizedBox(height: AppSpace.sm),
                              TextButton(
                                onPressed: _checking ? null : _forgotPin,
                                style: TextButton.styleFrom(
                                  foregroundColor: AppColors.white,
                                ),
                                child: const Text(
                                  'نسيت الرمز؟',
                                  style: TextStyle(fontWeight: FontWeight.w700),
                                ),
                              ),
                              const SizedBox(height: AppSpace.md),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The deep green of the home balance card, with the same faint rings.
class _LockBackdrop extends StatelessWidget {
  const _LockBackdrop({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: const BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [AppColors.primary, AppColors.primaryDark],
      ),
    ),
    child: Stack(
      children: [
        const PositionedDirectional(
          end: -90,
          top: -90,
          child: AuthHeroRing(size: 270, alpha: .06),
        ),
        const PositionedDirectional(
          start: -100,
          bottom: 140,
          child: AuthHeroRing(size: 230, alpha: .04),
        ),
        Positioned.fill(child: SafeArea(child: child)),
      ],
    ),
  );
}

/// How many digits are in, without showing them.
class _PinDots extends StatelessWidget {
  const _PinDots({
    required this.length,
    required this.filled,
    required this.error,
  });

  final int length;
  final int filled;
  final bool error;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'أُدخل $filled من $length أرقام',
    child: Row(
      mainAxisSize: MainAxisSize.min,
      textDirection: TextDirection.ltr,
      children: List.generate(length, (i) {
        final on = i < filled;
        return AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOut,
          margin: const EdgeInsets.symmetric(horizontal: 8),
          width: on ? 16 : 14,
          height: on ? 16 : 14,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: on
                ? AppColors.white
                : AppColors.white.withValues(alpha: .08),
            border: Border.all(
              color: error
                  ? AppColors.errorOnDark
                  : AppColors.white.withValues(alpha: on ? 1 : .55),
              width: 1.6,
            ),
          ),
        );
      }),
    ),
  );
}

/// A phone-style number pad, so the system keyboard never covers the lock.
class _PinPad extends StatelessWidget {
  const _PinPad({
    required this.keySize,
    required this.enabled,
    required this.onDigit,
    required this.onBackspace,
    required this.onBiometric,
  });

  final double keySize;
  final bool enabled;
  final ValueChanged<String> onDigit;
  final VoidCallback onBackspace;
  final VoidCallback? onBiometric;

  @override
  Widget build(BuildContext context) {
    Widget digit(String d) => _PadKey(
      size: keySize,
      onTap: enabled ? () => onDigit(d) : null,
      semanticLabel: d,
      child: Text(
        d,
        style: const TextStyle(
          color: AppColors.white,
          fontSize: 28,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
    Widget row(List<Widget> keys) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: keys,
      ),
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 320),
      // Keypads read 1-2-3 from the left in every language.
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            row([digit('1'), digit('2'), digit('3')]),
            row([digit('4'), digit('5'), digit('6')]),
            row([digit('7'), digit('8'), digit('9')]),
            row([
              onBiometric == null
                  ? SizedBox(width: keySize, height: keySize)
                  : _PadKey(
                      size: keySize,
                      onTap: enabled ? onBiometric : null,
                      semanticLabel: 'استخدام البصمة',
                      plain: true,
                      child: const Icon(
                        Icons.fingerprint_rounded,
                        color: AppColors.white,
                        size: 34,
                      ),
                    ),
              digit('0'),
              _PadKey(
                size: keySize,
                onTap: enabled ? onBackspace : null,
                semanticLabel: 'حذف رقم',
                plain: true,
                child: const Icon(
                  Icons.backspace_outlined,
                  color: AppColors.white,
                  size: 26,
                ),
              ),
            ]),
          ],
        ),
      ),
    );
  }
}

class _PadKey extends StatelessWidget {
  const _PadKey({
    required this.size,
    required this.onTap,
    required this.semanticLabel,
    required this.child,
    this.plain = false,
  });

  final double size;

  final VoidCallback? onTap;
  final String semanticLabel;
  final Widget child;

  /// Action keys sit on the backdrop without a disc.
  final bool plain;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: semanticLabel,
    excludeSemantics: true,
    child: Material(
      color: plain
          ? AppColors.transparent
          : AppColors.white.withValues(alpha: .10),
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        splashColor: AppColors.white.withValues(alpha: .18),
        highlightColor: AppColors.white.withValues(alpha: .10),
        child: SizedBox(
          width: size,
          height: size,
          child: Center(child: child),
        ),
      ),
    ),
  );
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
