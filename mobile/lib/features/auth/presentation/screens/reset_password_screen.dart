import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../app/router/app_routes.dart';
import '../controllers/auth_controller.dart';
import '../widgets/auth_message_banner.dart';
import '../widgets/compact_auth_layout.dart';
import '../validators/auth_validators.dart';

/// شاشة تعيين كلمة السر؛ يتحقق الخادم من الرمز ويغير الكلمة في طلب واحد.
class ResetPasswordScreen extends ConsumerStatefulWidget {
  const ResetPasswordScreen({super.key});

  @override
  ConsumerState<ResetPasswordScreen> createState() =>
      _ResetPasswordScreenState();
}

class _ResetPasswordScreenState extends ConsumerState<ResetPasswordScreen> {
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _confirmPasswordController =
      TextEditingController();
  bool _obscurePassword = true;
  bool _obscureConfirmPassword = true;
  bool _isSubmitting = false;
  String? _passwordError;
  String? _confirmPasswordError;

  @override
  void dispose() {
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  void _handleReset() async {
    if (_isSubmitting) return;
    final password = _passwordController.text;
    final confirmPassword = _confirmPasswordController.text;

    bool hasError = false;

    if (password.isEmpty) {
      setState(() => _passwordError = 'يرجى إدخال كلمة المرور الجديدة');
      hasError = true;
    } else if (password.length < 8) {
      setState(
        () => _passwordError = 'كلمة المرور يجب ألا تقل عن 8 أحرف أو أرقام',
      );
      hasError = true;
    }

    if (confirmPassword.isEmpty) {
      setState(() => _confirmPasswordError = 'يرجى تأكيد كلمة المرور');
      hasError = true;
    } else if (confirmPassword != password) {
      setState(() => _confirmPasswordError = 'كلمتا المرور غير متطابقتين');
      hasError = true;
    }

    if (hasError) return;

    final strictPasswordError = AuthValidators.passwordError(password);
    if (strictPasswordError != null) {
      setState(() => _passwordError = strictPasswordError);
      return;
    }

    setState(() {
      _passwordError = null;
      _confirmPasswordError = null;
    });

    setState(() => _isSubmitting = true);
    final success = await ref
        .read(authControllerProvider.notifier)
        .completePasswordReset(newPassword: password);

    if (!mounted) return;
    setState(() => _isSubmitting = false);

    if (!success &&
        ref.read(authControllerProvider).status == AuthStatus.otpSent) {
      Navigator.pop(context);
      return;
    }

    if (success && mounted) {
      final auth = ref.read(authControllerProvider);
      if (auth.userType == 'customer') {
        Navigator.pushNamedAndRemoveUntil(
          context,
          AppRoutes.customerHome,
          (r) => false,
        );
      } else {
        Navigator.pushNamedAndRemoveUntil(
          context,
          auth.requiresBusinessSetup
              ? AppRoutes.businessSetup
              : AppRoutes.merchantHome,
          (r) => false,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authControllerProvider);
    final isLoading = authState.status == AuthStatus.loading;

    return PopScope(
      canPop: !_isSubmitting,
      child: CompactAuthLayout(
        title: 'كلمة مرور جديدة',
        subtitle:
            'اختر كلمة مرور قوية من 8 أحرف على الأقل. يُتحقق من رمز الاسترداد عند الحفظ، فاستخدم أحدث رمز قبل انتهاء صلاحيته.',
        icon: Icons.password_rounded,
        children: [
          TextField(
            controller: _passwordController,
            enabled: !isLoading,
            obscureText: _obscurePassword,
            autofillHints: const [AutofillHints.newPassword],
            textInputAction: TextInputAction.next,
            onChanged: (_) {
              if (_passwordError != null) {
                setState(() => _passwordError = null);
              }
            },
            decoration: compactAuthDecoration(
              'كلمة المرور الجديدة',
              error: _passwordError,
              icon: Icons.lock_outline_rounded,
              suffix: IconButton(
                tooltip: 'إظهار أو إخفاء كلمة المرور',
                icon: Icon(
                  _obscurePassword
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                ),
                onPressed: () =>
                    setState(() => _obscurePassword = !_obscurePassword),
              ),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _confirmPasswordController,
            enabled: !isLoading,
            obscureText: _obscureConfirmPassword,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) {
              if (!isLoading) _handleReset();
            },
            onChanged: (_) {
              if (_confirmPasswordError != null) {
                setState(() => _confirmPasswordError = null);
              }
            },
            decoration: compactAuthDecoration(
              'تأكيد كلمة المرور',
              error: _confirmPasswordError,
              icon: Icons.lock_reset_rounded,
              suffix: IconButton(
                tooltip: 'إظهار أو إخفاء تأكيد كلمة المرور',
                icon: Icon(
                  _obscureConfirmPassword
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                ),
                onPressed: () => setState(
                  () => _obscureConfirmPassword = !_obscureConfirmPassword,
                ),
              ),
            ),
          ),
          if (authState.errorMessage != null) ...[
            const SizedBox(height: 12),
            AuthMessageBanner(
              message: authState.errorMessage!,
              errorCode: authState.errorCode,
              actions: authState.errorCode == AuthErrorCode.recoveryUnavailable
                  ? [
                      AuthBannerAction(
                        label: 'إنشاء حساب جديد',
                        icon: Icons.person_add_alt_1_rounded,
                        onPressed: () {
                          ref
                              .read(authControllerProvider.notifier)
                              .clearError();
                          Navigator.pushNamedAndRemoveUntil(
                            context,
                            AppRoutes.register,
                            (r) => false,
                          );
                        },
                      ),
                    ]
                  : const [],
              onDismiss: () =>
                  ref.read(authControllerProvider.notifier).clearError(),
            ),
          ],
          const SizedBox(height: 18),
          FilledButton(
            onPressed: isLoading ? null : _handleReset,
            child: isLoading
                ? const AuthButtonProgress(label: 'جارٍ الحفظ…')
                : const Text('حفظ كلمة المرور والدخول'),
          ),
        ],
      ),
    );
  }
}
