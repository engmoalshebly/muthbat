import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../app/router/app_routes.dart';
import '../controllers/auth_controller.dart';
import '../widgets/auth_message_banner.dart';
import '../widgets/compact_auth_layout.dart';
import '../widgets/country_code_picker.dart';
import '../validators/auth_validators.dart';

/// واجهة استعادة الحساب وإعادة تعيين كلمة السر
class AccountRecoveryScreen extends ConsumerStatefulWidget {
  const AccountRecoveryScreen({super.key});

  @override
  ConsumerState<AccountRecoveryScreen> createState() =>
      _AccountRecoveryScreenState();
}

class _AccountRecoveryScreenState extends ConsumerState<AccountRecoveryScreen> {
  final TextEditingController _phoneController = TextEditingController();
  CountryInfo _selectedCountry = supportedCountries[0];
  String? _phoneError;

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
    super.dispose();
  }

  void _handleRecovery() async {
    final rawPhone = _phoneController.text.trim();
    if (rawPhone.isEmpty || rawPhone.length < 7) {
      setState(() => _phoneError = 'يرجى إدخال رقم الهاتف المسجل بشكل صحيح');
      return;
    }

    final strictPhoneError = AuthValidators.phoneError(
      raw: rawPhone,
      dialCode: _selectedCountry.dialCode,
    );
    if (strictPhoneError != null) {
      setState(() => _phoneError = strictPhoneError);
      return;
    }

    setState(() => _phoneError = null);

    final fullPhone = AuthValidators.normalizePhone(
      raw: rawPhone,
      dialCode: _selectedCountry.dialCode,
    );
    final success = await ref
        .read(authControllerProvider.notifier)
        .sendRecoveryOtp(phone: fullPhone);

    if (success && mounted) {
      Navigator.pushNamed(context, AppRoutes.otp);
    }
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authControllerProvider);
    final isLoading = authState.status == AuthStatus.loading;

    return CompactAuthLayout(
      title: 'استعادة الحساب',
      subtitle:
          'أدخل رقم هاتفك المسجّل وسنرسل لك رمز تحقق عبر واتساب لتعيين كلمة مرور جديدة.',
      icon: Icons.lock_reset_rounded,
      footer: [
        AuthSwitchLink(
          question: 'تذكّرت كلمة المرور؟',
          action: 'العودة إلى تسجيل الدخول',
          onPressed: isLoading ? null : () => Navigator.pop(context),
        ),
      ],
      children: [
        const AuthCardNote(
          icon: Icons.chat_bubble_outline_rounded,
          text:
              'يصلك رمز من 6 أرقام على واتساب في الرقم نفسه المسجّل في حسابك.',
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _phoneController,
          enabled: !isLoading,
          keyboardType: TextInputType.phone,
          textDirection: TextDirection.ltr,
          autofillHints: const [AutofillHints.telephoneNumberNational],
          textInputAction: TextInputAction.done,
          onSubmitted: (_) {
            if (!isLoading) _handleRecovery();
          },
          onChanged: (_) {
            if (_phoneError != null) {
              setState(() => _phoneError = null);
            }
            if (ref.read(authControllerProvider).errorMessage != null) {
              ref.read(authControllerProvider.notifier).clearError();
            }
          },
          decoration: compactAuthDecoration(
            'رقم الهاتف المسجّل',
            error: _phoneError,
            prefix: CountryCodePickerButton(
              selectedCountry: _selectedCountry,
              onSelected: (country) =>
                  setState(() => _selectedCountry = country),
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
                        ref.read(authControllerProvider.notifier).clearError();
                        Navigator.pushReplacementNamed(
                          context,
                          AppRoutes.register,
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
        FilledButton.icon(
          onPressed: isLoading ? null : _handleRecovery,
          icon: isLoading ? null : const Icon(Icons.send_rounded, size: 20),
          label: isLoading
              ? const AuthButtonProgress(label: 'جارٍ إرسال الرمز…')
              : const Text('إرسال رمز التحقق'),
        ),
      ],
    );
  }
}
