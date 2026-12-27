import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../app/router/app_routes.dart';
import '../../../../app/router/back_to_notebook.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../core/config/env.dart';
import '../../../../shared/widgets/top_notice.dart';
import '../controllers/auth_controller.dart';
import '../customer_entry_mode.dart';
import '../validators/auth_validators.dart';
import '../widgets/auth_message_banner.dart';
import '../widgets/auth_role_tabs.dart';
import '../widgets/compact_auth_layout.dart';
import '../widgets/country_code_picker.dart';
import '../workspace_preference.dart';

/// واجهة تسجيل الدخول الاحترافية لمنصة «مُثبَت | MUTHBAT»
class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final TextEditingController _phoneController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  CountryInfo _selectedCountry = supportedCountries[0];
  bool _obscurePassword = true;
  bool _customerMode = true;
  String? _phoneError;
  String? _passwordError;

  @override
  void initState() {
    super.initState();
    final savedPhone = ref.read(authControllerProvider).phoneNumber;
    if (savedPhone != null && savedPhone.trim().isNotEmpty) {
      final split = splitPhoneBySupportedCountry(savedPhone);
      _selectedCountry = split.country;
      _phoneController.text = split.localNumber;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(authControllerProvider.notifier).clearError();
    });
  }

  @override
  void dispose() {
    _phoneController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  void _clearAuthError() {
    if (ref.read(authControllerProvider).errorMessage != null) {
      ref.read(authControllerProvider.notifier).clearError();
    }
  }

  void _handleLogin() async {
    final rawPhone = _phoneController.text.trim();
    final password = _passwordController.text;

    final phoneError = AuthValidators.phoneError(
      raw: rawPhone,
      dialCode: _selectedCountry.dialCode,
    );
    final passwordError = AuthValidators.passwordError(password);
    if (phoneError != null || passwordError != null) {
      setState(() {
        _phoneError = phoneError;
        _passwordError = passwordError;
      });
      return;
    }

    setState(() {
      _phoneError = null;
      _passwordError = null;
    });

    final fullPhone = AuthValidators.normalizePhone(
      raw: rawPhone,
      dialCode: _selectedCountry.dialCode,
    );

    final success = await ref
        .read(authControllerProvider.notifier)
        .loginWithPassword(
          phone: fullPhone,
          password: password,
          merchantMode: !_customerMode,
        );

    if (success && mounted) {
      final authState = ref.read(authControllerProvider);
      final employee =
          authState.businessRole != null && authState.businessRole != 'owner';
      final customerMode = _customerMode && !employee;
      if (authState.userId != null) {
        await CustomerEntryMode.remember(authState.userId!, customerMode);
        await WorkspacePreference.save(
          authState.userId!,
          customerMode ? 'customer' : 'merchant',
        );
      }
      if (!mounted) return;
      TopNotice.of(context).showSnackBar(
        const SnackBar(
          content: Text('تم تسجيل الدخول بنجاح'),
          backgroundColor: AppColors.primary,
          duration: Duration(seconds: 2),
        ),
      );
      if (!customerMode && authState.userType == 'merchant') {
        Navigator.pushNamedAndRemoveUntil(
          context,
          authState.requiresBusinessSetup
              ? AppRoutes.businessSetup
              : AppRoutes.merchantHome,
          (r) => false,
        );
      } else {
        Navigator.pushNamedAndRemoveUntil(
          context,
          AppRoutes.customerHome,
          (r) => false,
        );
      }
    }
  }

  List<AuthBannerAction> _bannerActions(AuthState auth) {
    final actions = <AuthBannerAction>[];
    if (auth.errorCode == AuthErrorCode.invalidCredentials &&
        EnvConfig.phoneVerificationEnabled) {
      actions.add(
        AuthBannerAction(
          label: 'استعادة كلمة المرور',
          icon: Icons.lock_reset_rounded,
          onPressed: () {
            _clearAuthError();
            Navigator.pushNamed(context, AppRoutes.recovery);
          },
        ),
      );
    }
    if (auth.errorCode == AuthErrorCode.networkError) {
      actions.add(
        AuthBannerAction(
          label: 'فتح الدفتر المحلي',
          icon: Icons.menu_book_rounded,
          onPressed: () {
            _clearAuthError();
            Navigator.pushNamed(context, AppRoutes.localLedger);
          },
        ),
      );
    }
    return actions;
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authControllerProvider);
    final loading = auth.status == AuthStatus.loading;
    return BackToNotebook(
      busy: loading,
      child: CompactAuthLayout(
        title: 'أهلًا بعودتك',
        subtitle: 'سجّل الدخول برقم هاتفك وكلمة المرور لمتابعة حساباتك.',
        footer: [
          AuthSwitchLink(
            question: 'ليس لديك حساب؟',
            action: 'إنشاء حساب',
            onPressed: loading
                ? null
                : () {
                    _clearAuthError();
                    Navigator.pushNamed(
                      context,
                      AppRoutes.register,
                      arguments: _customerMode ? 'customer' : 'merchant',
                    );
                  },
          ),
        ],
        children: [
          AuthRoleTabs(
            customerSelected: _customerMode,
            onChanged: loading
                ? null
                : (customer) => setState(() => _customerMode = customer),
          ),
          const SizedBox(height: 20),
          TextField(
            controller: _phoneController,
            enabled: !loading,
            keyboardType: TextInputType.phone,
            textDirection: TextDirection.ltr,
            autofillHints: const [AutofillHints.telephoneNumberNational],
            textInputAction: TextInputAction.next,
            onChanged: (_) {
              if (_phoneError != null) setState(() => _phoneError = null);
              _clearAuthError();
            },
            decoration: compactAuthDecoration(
              'رقم الهاتف',
              error: _phoneError,
              prefix: CountryCodePickerButton(
                selectedCountry: _selectedCountry,
                onSelected: (v) {
                  setState(() {
                    _selectedCountry = v;
                    _phoneError = null;
                  });
                  _clearAuthError();
                },
              ),
            ),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _passwordController,
            enabled: !loading,
            obscureText: _obscurePassword,
            autofillHints: const [AutofillHints.password],
            textInputAction: TextInputAction.done,
            onChanged: (_) {
              if (_passwordError != null) setState(() => _passwordError = null);
              _clearAuthError();
            },
            onSubmitted: (_) {
              if (!loading) _handleLogin();
            },
            decoration: compactAuthDecoration(
              'كلمة المرور',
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
          if (EnvConfig.phoneVerificationEnabled)
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton(
                onPressed: loading
                    ? null
                    : () {
                        _clearAuthError();
                        Navigator.pushNamed(context, AppRoutes.recovery);
                      },
                child: const Text('نسيت كلمة المرور؟'),
              ),
            ),
          if (auth.errorMessage != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: AuthMessageBanner(
                message: auth.errorMessage!,
                errorCode: auth.errorCode,
                actions: _bannerActions(auth),
                onDismiss: _clearAuthError,
              ),
            ),
          const SizedBox(height: 18),
          FilledButton(
            onPressed: loading ? null : _handleLogin,
            child: loading
                ? const AuthButtonProgress(label: 'جارٍ الدخول…')
                : const Text('تسجيل الدخول'),
          ),
        ],
      ),
    );
  }
}
