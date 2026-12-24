import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/app/theme/app_scale.dart';
import 'package:flutter/material.dart';
import '../../../../app/theme/app_colors.dart';

/// تصنيف منظم لأخطاء المصادقة لتمكين رسائل عربية دقيقة وإجراءات سريعة.
enum AuthErrorCode {
  invalidCredentials,
  accountExists,
  invalidOtp,
  rateLimited,
  otpDeliveryFailed,
  otpDeliveryUnavailable,
  networkError,
  recoveryUnavailable,

  /// The account was created, but this device could not open it.
  signInNeeded,
  generic,
}

/// إجراء مباشر يظهر داخل بطاقة رسالة المصادقة لتسهيل الخطوة التالية على المستخدم.
class AuthBannerAction {
  final String label;
  final IconData? icon;
  final VoidCallback onPressed;

  const AuthBannerAction({
    required this.label,
    required this.onPressed,
    this.icon,
  });
}

/// بطاقة موحدة لعرض رسائل أخطاء وتنبيهات المصادقة بوضوح مع إجراءات سريعة.
class AuthMessageBanner extends StatelessWidget {
  final String message;
  final AuthErrorCode? errorCode;
  final List<AuthBannerAction> actions;
  final VoidCallback? onDismiss;

  const AuthMessageBanner({
    super.key,
    required this.message,
    this.errorCode,
    this.actions = const [],
    this.onDismiss,
  });

  String _titleFor(AuthErrorCode? code) {
    switch (code) {
      case AuthErrorCode.accountExists:
        return 'هذا الرقم مسجّل مسبقاً';
      case AuthErrorCode.invalidCredentials:
        return 'بيانات الدخول غير صحيحة';
      case AuthErrorCode.invalidOtp:
        return 'رمز التحقق غير صحيح أو منتهٍ';
      case AuthErrorCode.rateLimited:
        return 'تم تجاوز عدد المحاولات';
      case AuthErrorCode.otpDeliveryFailed:
      case AuthErrorCode.otpDeliveryUnavailable:
        return 'تعذر إرسال رمز واتساب';
      case AuthErrorCode.networkError:
        return 'لا يوجد اتصال بالإنترنت';
      case AuthErrorCode.recoveryUnavailable:
        return 'لم يُعثر على حساب بهذا الرقم';
      case AuthErrorCode.signInNeeded:
        return 'تم إنشاء حسابك';
      case AuthErrorCode.generic:
      case null:
        return 'تعذر إتمام الطلب';
    }
  }

  IconData _iconFor(AuthErrorCode? code) {
    switch (code) {
      case AuthErrorCode.accountExists:
        return Icons.person_outline_rounded;
      case AuthErrorCode.invalidCredentials:
        return Icons.lock_outline_rounded;
      case AuthErrorCode.invalidOtp:
        return Icons.pin_outlined;
      case AuthErrorCode.rateLimited:
        return Icons.hourglass_top_rounded;
      case AuthErrorCode.otpDeliveryFailed:
      case AuthErrorCode.otpDeliveryUnavailable:
        return Icons.chat_bubble_outline_rounded;
      case AuthErrorCode.networkError:
        return Icons.wifi_off_rounded;
      case AuthErrorCode.recoveryUnavailable:
        return Icons.search_off_rounded;
      case AuthErrorCode.signInNeeded:
        return Icons.login_rounded;
      case AuthErrorCode.generic:
      case null:
        return Icons.error_outline_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final isWarning =
        errorCode == AuthErrorCode.rateLimited ||
        errorCode == AuthErrorCode.signInNeeded ||
        errorCode == AuthErrorCode.accountExists;
    final accent = isWarning ? AppColors.warning : AppColors.error;
    final background = isWarning
        ? AppColors.warningLight
        : AppColors.errorLight;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        border: Border.all(color: accent.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(_iconFor(errorCode), size: 19, color: accent),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _titleFor(errorCode),
                      style: TextStyle(
                        fontSize: AppTypeSize.detail,
                        fontWeight: FontWeight.w700,
                        color: accent,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      message,
                      style: TextStyle(
                        fontSize: AppTypeSize.caption,
                        height: 1.45,
                        color: AppColors.textPrimary.withValues(alpha: 0.9),
                      ),
                    ),
                  ],
                ),
              ),
              if (onDismiss != null)
                InkWell(
                  onTap: onDismiss,
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusControl,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: Icon(
                      Icons.close_rounded,
                      size: 16,
                      color: accent.withValues(alpha: 0.8),
                    ),
                  ),
                ),
            ],
          ),
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: actions.map((action) {
                return OutlinedButton.icon(
                  onPressed: action.onPressed,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: accent,
                    backgroundColor: AppColors.white,
                    side: BorderSide(color: accent.withValues(alpha: 0.45)),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(
                        AppDecorations.radiusControl,
                      ),
                    ),
                  ),
                  icon: action.icon != null
                      ? Icon(action.icon, size: 15)
                      : const SizedBox.shrink(),
                  label: Text(
                    action.label,
                    style: const TextStyle(
                      fontSize: AppTypeSize.caption,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                );
              }).toList(),
            ),
          ],
        ],
      ),
    );
  }
}
