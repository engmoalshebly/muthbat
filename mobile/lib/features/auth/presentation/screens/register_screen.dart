import 'package:muthbat/app/theme/app_scale.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../app/router/app_routes.dart';
import '../../../../core/config/env.dart';
import '../controllers/auth_controller.dart';
import '../customer_entry_mode.dart';
import '../validators/auth_validators.dart';
import '../widgets/auth_message_banner.dart';
import '../widgets/auth_role_tabs.dart';
import '../widgets/compact_auth_layout.dart';
import '../widgets/country_code_picker.dart';
import '../widgets/user_type_selector.dart';
import '../../../../shared/widgets/legal_support_sheets.dart';

/// واجهة إنشاء حساب جديد لمنصة «مُثبَت | MUTHBAT»
class RegisterScreen extends ConsumerStatefulWidget {
  const RegisterScreen({super.key, this.customerMode = false});
  final bool customerMode;

  @override
  ConsumerState<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends ConsumerState<RegisterScreen> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _phoneController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _confirmPasswordController =
      TextEditingController();

  late UserAccountType _selectedType;
  CountryInfo _selectedCountry = supportedCountries[0];
  bool _agreedToTerms = false;
  bool _obscurePassword = true;
  bool _obscureConfirmPassword = true;

  String? _nameError;
  String? _phoneError;
  String? _passwordError;
  String? _confirmPasswordError;
  String? _termsError;

  @override
  void initState() {
    super.initState();
    _selectedType = widget.customerMode
        ? UserAccountType.customer
        : UserAccountType.merchant;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(authControllerProvider.notifier).clearError();
    });
  }

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  void _clearAuthError() {
    if (ref.read(authControllerProvider).errorMessage != null) {
      ref.read(authControllerProvider.notifier).clearError();
    }
  }

  void _handleRegister() async {
    final name = _nameController.text.trim();
    final rawPhone = _phoneController.text.trim();
    final password = _passwordController.text;
    final confirmPassword = _confirmPasswordController.text;

    final nameError = name.isEmpty
        ? (_selectedType == UserAccountType.merchant
              ? 'يرجى إدخال اسم المنشأة أو المحل'
              : 'يرجى إدخال اسمك الكامل')
        : AuthValidators.nameError(name);
    final phoneError = AuthValidators.phoneError(
      raw: rawPhone,
      dialCode: _selectedCountry.dialCode,
    );
    final passwordError = AuthValidators.passwordError(password);
    final confirmError = confirmPassword.isEmpty
        ? 'يرجى تأكيد كلمة المرور'
        : (confirmPassword != password ? 'كلمتا المرور غير متطابقتين' : null);
    final termsError = _agreedToTerms
        ? null
        : 'يرجى الموافقة على شروط الاستخدام للمتابعة';

    if (nameError != null ||
        phoneError != null ||
        passwordError != null ||
        confirmError != null ||
        termsError != null) {
      setState(() {
        _nameError = nameError;
        _phoneError = phoneError;
        _passwordError = passwordError;
        _confirmPasswordError = confirmError;
        _termsError = termsError;
      });
      return;
    }

    setState(() {
      _nameError = null;
      _phoneError = null;
      _passwordError = null;
      _confirmPasswordError = null;
      _termsError = null;
    });

    final fullPhone = AuthValidators.normalizePhone(
      raw: rawPhone,
      dialCode: _selectedCountry.dialCode,
    );
    final userType = _selectedType == UserAccountType.merchant
        ? 'merchant'
        : 'customer';

    final success = await ref
        .read(authControllerProvider.notifier)
        .registerStart(
          name: name,
          phone: fullPhone,
          password: password,
          userType: userType,
        );

    if (success && mounted) {
      final authState = ref.read(authControllerProvider);
      if (authState.status == AuthStatus.otpSent) {
        // الإبقاء على شاشة التسجيل في المكدس يتيح العودة لتعديل الرقم أو البيانات.
        Navigator.pushNamed(context, AppRoutes.otp);
        return;
      }
      if (authState.status == AuthStatus.authenticated &&
          authState.userId != null) {
        await CustomerEntryMode.remember(
          authState.userId!,
          _selectedType == UserAccountType.customer,
        );
        if (!mounted) return;
      }
      Navigator.pushNamedAndRemoveUntil(
        context,
        authState.userType == 'customer'
            ? AppRoutes.customerHome
            : authState.requiresBusinessSetup
            ? AppRoutes.businessSetup
            : AppRoutes.merchantHome,
        (route) => false,
      );
    }
  }

  List<AuthBannerAction> _bannerActions(AuthState auth) {
    final actions = <AuthBannerAction>[];
    if (auth.errorCode == AuthErrorCode.accountExists) {
      actions.add(
        AuthBannerAction(
          label: 'تسجيل الدخول',
          icon: Icons.login_rounded,
          onPressed: () {
            _clearAuthError();
            Navigator.pushReplacementNamed(context, AppRoutes.login);
          },
        ),
      );
      if (EnvConfig.phoneVerificationEnabled) {
        actions.add(
          AuthBannerAction(
            label: 'نسيت كلمة المرور؟',
            icon: Icons.lock_reset_rounded,
            onPressed: () {
              _clearAuthError();
              Navigator.pushNamed(context, AppRoutes.recovery);
            },
          ),
        );
      }
    } else if (auth.errorCode == AuthErrorCode.networkError) {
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
    return CompactAuthLayout(
      title: 'إنشاء حساب جديد',
      subtitle: 'دقيقة واحدة وتبدأ: اختر نوع الحساب وأدخل بياناتك.',
      footer: [
        AuthSwitchLink(
          question: 'لديك حساب؟',
          action: 'تسجيل الدخول',
          onPressed: loading
              ? null
              : () {
                  _clearAuthError();
                  Navigator.pushReplacementNamed(context, AppRoutes.login);
                },
        ),
      ],
      children: [
        AuthRoleTabs(
          customerSelected: _selectedType == UserAccountType.customer,
          onChanged: loading
              ? null
              : (customer) => setState(() {
                  _selectedType = customer
                      ? UserAccountType.customer
                      : UserAccountType.merchant;
                  _nameError = null;
                }),
        ),
        const SizedBox(height: 20),
        TextField(
          controller: _nameController,
          enabled: !loading,
          textInputAction: TextInputAction.next,
          autofillHints: const [AutofillHints.name],
          onChanged: (_) {
            if (_nameError != null) setState(() => _nameError = null);
            _clearAuthError();
          },
          decoration: compactAuthDecoration(
            _selectedType == UserAccountType.merchant ? 'اسم المنشأة' : 'اسمك',
            error: _nameError,
            icon: _selectedType == UserAccountType.merchant
                ? Icons.storefront_outlined
                : Icons.badge_outlined,
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _phoneController,
          enabled: !loading,
          keyboardType: TextInputType.phone,
          textDirection: TextDirection.ltr,
          textInputAction: TextInputAction.next,
          autofillHints: const [AutofillHints.telephoneNumberNational],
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
        const SizedBox(height: 12),
        TextField(
          controller: _passwordController,
          enabled: !loading,
          obscureText: _obscurePassword,
          autofillHints: const [AutofillHints.newPassword],
          textInputAction: TextInputAction.next,
          onChanged: (_) {
            if (_passwordError != null || _confirmPasswordError != null) {
              setState(() {
                _passwordError = null;
                _confirmPasswordError = null;
              });
            }
            _clearAuthError();
          },
          decoration: compactAuthDecoration(
            'كلمة المرور · 8 أحرف على الأقل',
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
          enabled: !loading,
          obscureText: _obscureConfirmPassword,
          textInputAction: TextInputAction.done,
          onChanged: (_) {
            if (_confirmPasswordError != null) {
              setState(() => _confirmPasswordError = null);
            }
            _clearAuthError();
          },
          onSubmitted: (_) {
            if (!loading) _handleRegister();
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
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: TermsConsentCheckbox(
            value: _agreedToTerms,
            onChanged: loading
                ? null
                : (v) => setState(() {
                    _agreedToTerms = v ?? false;
                    if (_agreedToTerms) _termsError = null;
                  }),
            errorText: _termsError,
          ),
        ),
        if (!EnvConfig.phoneVerificationEnabled)
          const Text(
            'التحقق من الهاتف مؤجل. احفظ كلمة المرور؛ الاسترداد غير متاح حاليًا.',
            style: TextStyle(fontSize: AppTypeSize.caption),
          ),
        if (auth.errorMessage != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: AuthMessageBanner(
              message: auth.errorMessage!,
              errorCode: auth.errorCode,
              actions: _bannerActions(auth),
              onDismiss: _clearAuthError,
            ),
          ),
        const SizedBox(height: 12),
        FilledButton(
          onPressed: loading ? null : _handleRegister,
          child: loading
              ? const AuthButtonProgress(label: 'جارٍ إرسال رمز التحقق…')
              : const Text('إنشاء الحساب'),
        ),
      ],
    );
  }
}
