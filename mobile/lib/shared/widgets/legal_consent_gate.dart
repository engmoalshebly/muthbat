import 'package:flutter/material.dart';

import 'package:muthbat/app/theme/app_colors.dart';
import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/app/theme/app_typography.dart';
import 'package:muthbat/core/config/legal_support_config.dart';
import 'package:muthbat/core/services/user_consent_service.dart';
import 'package:muthbat/shared/widgets/legal_support_sheets.dart';

final Set<String> _promptedConsentUsers = {};

/// يتحقق من وجود سجل موافقة للمستخدم في `user_consents` للإصدار الحالي.
/// إذا لم توجد موافقة مسجلة، يعرض نافذة موافقة واضحة ولا يعطل العمل دون إنترنت.
Future<void> checkAndPromptLegalConsent(
  BuildContext context, {
  required String userId,
}) async {
  final key = '$userId:${LegalSupportConfig.legalDocumentVersion}';
  if (_promptedConsentUsers.contains(key)) return;
  final accepted = await UserConsentService.hasAcceptedCurrentVersion(userId);
  if (accepted || !context.mounted) {
    _promptedConsentUsers.add(key);
    return;
  }
  // Marked while the sheet is open so a second home-screen build does not
  // stack another copy; cleared again unless the user actually accepted.
  _promptedConsentUsers.add(key);
  final acceptedNow = await showModalBottomSheet<bool>(
    context: context,
    isDismissible: false,
    enableDrag: false,
    isScrollControlled: true,
    backgroundColor: AppColors.surfaceLight,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(AppDecorations.radiusSheet),
      ),
    ),
    // isDismissible/enableDrag do not cover the Android back button.
    builder: (sheetCtx) => PopScope(
      canPop: false,
      child: _LegalConsentPromptSheet(userId: userId),
    ),
  );
  if (acceptedNow != true) _promptedConsentUsers.remove(key);
}

class _LegalConsentPromptSheet extends StatefulWidget {
  const _LegalConsentPromptSheet({required this.userId});
  final String userId;

  @override
  State<_LegalConsentPromptSheet> createState() =>
      _LegalConsentPromptSheetState();
}

class _LegalConsentPromptSheetState extends State<_LegalConsentPromptSheet> {
  bool _saving = false;
  String? _error;

  Future<void> _accept() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await UserConsentService.recordConsents(
        userId: widget.userId,
        source: 'terms_update_prompt',
      );
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'تعذر حفظ الموافقة الآن. تحقق من الاتصال وأعد المحاولة.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.rtl,
    child: SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.verified_user_outlined,
                  color: AppColors.primary,
                  size: 24,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'موافقة شروط الاستخدام والخصوصية',
                    style: AppTypography.titleMedium(
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'نحتاج إلى توثيق موافقتك على شروط الاستخدام وسياسة الخصوصية '
              '(إصدار ${LegalSupportConfig.legalDocumentVersion}) لحماية حسابك وتوثيق سجلاتك.',
              style: AppTypography.bodySmall(color: AppColors.textSecondary),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => openTermsOfUse(context),
                    child: const Text('شروط الاستخدام'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => openPrivacyPolicy(context),
                    child: const Text('سياسة الخصوصية'),
                  ),
                ),
              ],
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: AppTypography.caption(color: AppColors.error),
              ),
            ],
            const SizedBox(height: 14),
            FilledButton(
              onPressed: _saving ? null : _accept,
              child: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: AppColors.white,
                      ),
                    )
                  : const Text('أوافق وأكمل'),
            ),
          ],
        ),
      ),
    ),
  );
}
