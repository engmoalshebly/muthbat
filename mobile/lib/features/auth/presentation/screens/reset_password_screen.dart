import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../app/router/app_routes.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_typography.dart';
import '../../../../shared/widgets/custom_button.dart';
import '../controllers/auth_controller.dart';
import '../widgets/auth_header.dart';
import '../widgets/auth_message_banner.dart';
import '../widgets/auth_text_field.dart';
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
      final userType = ref.read(authControllerProvider).userType;
      if (userType == 'customer') {
        Navigator.pushNamedAndRemoveUntil(
          context,
          AppRoutes.customerHome,
          (r) => false,
        );
      } else {
        Navigator.pushNamedAndRemoveUntil(
          context,
          AppRoutes.merchantHome,
          (r) => false,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authControllerProvider);
    final isLoading = authState.status == AuthStatus.loading;

    return Scaffold(
      backgroundColor: AppColors.backgroundLight,
      appBar: AppBar(
        backgroundColor: AppColors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(
            Icons.arrow_forward_rounded,
            color: AppColors.textPrimary,
          ),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 1. الترويسة والشعار
              const AuthHeader(
                title: 'كلمة سر جديدة',
                subtitle:
                    'سيُتحقق من رمز الاسترداد عند حفظ كلمة السر الجديدة. استخدم الرمز الأحدث قبل انتهاء صلاحيته.',
                showLogo: true,
              ),

              const SizedBox(height: 20),

              // 2. بطاقة كلمة السر الجديدة
              Container(
                    padding: const EdgeInsets.all(22),
                    decoration: BoxDecoration(
                      color: AppColors.white,
                      borderRadius: BorderRadius.circular(
                        AppDecorations.radiusLarge,
                      ),
                      border: Border.all(
                        color: AppColors.borderLight,
                        width: 1.2,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: AppColors.primary.withValues(alpha: 0.05),
                          blurRadius: 18,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'كلمة السر الجديدة',
                          style: AppTypography.titleSmall(
                            color: AppColors.textPrimary,
                          ).copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 10),
                        AuthTextField(
                          controller: _passwordController,
                          hintText: '••••••••',
                          obscureText: _obscurePassword,
                          errorText: _passwordError,
                          prefixWidget: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            child: Icon(
                              Icons.lock_outline_rounded,
                              color: AppColors.accentGold.withValues(
                                alpha: 0.7,
                              ),
                              size: 20,
                            ),
                          ),
                          suffixIcon: IconButton(
                            icon: Icon(
                              _obscurePassword
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                              color: AppColors.textMuted,
                              size: 20,
                            ),
                            onPressed: () => setState(
                              () => _obscurePassword = !_obscurePassword,
                            ),
                          ),
                          onChanged: (_) {
                            if (_passwordError != null) {
                              setState(() => _passwordError = null);
                            }
                          },
                        ),

                        const SizedBox(height: 18),

                        Text(
                          'تأكيد كلمة المرور',
                          style: AppTypography.titleSmall(
                            color: AppColors.textPrimary,
                          ).copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 10),
                        AuthTextField(
                          controller: _confirmPasswordController,
                          hintText: '••••••••',
                          obscureText: _obscureConfirmPassword,
                          errorText: _confirmPasswordError,
                          prefixWidget: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            child: Icon(
                              Icons.lock_outline_rounded,
                              color: AppColors.accentGold.withValues(
                                alpha: 0.7,
                              ),
                              size: 20,
                            ),
                          ),
                          suffixIcon: IconButton(
                            icon: Icon(
                              _obscureConfirmPassword
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                              color: AppColors.textMuted,
                              size: 20,
                            ),
                            onPressed: () => setState(
                              () => _obscureConfirmPassword =
                                  !_obscureConfirmPassword,
                            ),
                          ),
                          onChanged: (_) {
                            if (_confirmPasswordError != null) {
                              setState(() => _confirmPasswordError = null);
                            }
                          },
                        ),

                        if (authState.errorMessage != null) ...[
                          const SizedBox(height: 12),
                          AuthMessageBanner(
                            message: authState.errorMessage!,
                            errorCode: authState.errorCode,
                            actions:
                                authState.errorCode ==
                                    AuthErrorCode.recoveryUnavailable
                                ? [
                                    AuthBannerAction(
                                      label: 'إنشاء حساب جديد',
                                      icon: Icons.person_add_alt_1_rounded,
                                      onPressed: () {
                                        ref
                                            .read(
                                              authControllerProvider.notifier,
                                            )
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
                            onDismiss: () => ref
                                .read(authControllerProvider.notifier)
                                .clearError(),
                          ),
                        ],

                        const SizedBox(height: 22),

                        CustomButton(
                          text: 'حفظ كلمة المرور والدخول',
                          icon: Icons.check_circle_outline_rounded,
                          isLoading: isLoading,
                          onPressed: _handleReset,
                        ),
                      ],
                    ),
                  )
                  .animate()
                  .fadeIn(delay: 200.ms, duration: 500.ms)
                  .slideY(begin: 0.15, end: 0),
            ],
          ),
        ),
      ),
    );
  }
}
