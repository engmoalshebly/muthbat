import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/theme/app_colors.dart';
import '../../app/theme/app_scale.dart';
import '../../app/theme/app_typography.dart';
import '../../shared/widgets/custom_button.dart';
import '../auth/presentation/widgets/compact_auth_layout.dart';

/// Opens the download link outside the app. False when nothing could open it.
Future<bool> openUpdateLink(Uri link) async {
  try {
    return await launchUrl(link, mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}

/// Shown over the app when the server no longer accepts this build.
///
/// It never locks the merchant out: «متابعة بدون مزامنة» goes on to what is
/// saved on the device, and only synchronisation waits for the update.
class RequiredUpdatePage extends StatefulWidget {
  const RequiredUpdatePage({
    super.key,
    required this.message,
    required this.updateLink,
    required this.onContinue,
    this.installedVersion,
    this.openLink = openUpdateLink,
  });

  /// The operator's words; the app's own text when null.
  final String? message;

  /// Where the newer build is downloaded. Without it there is no update
  /// button, only the way on.
  final Uri? updateLink;

  final VoidCallback onContinue;

  /// Such as `0.2.25 (6109)`, for a support conversation.
  final String? installedVersion;

  final Future<bool> Function(Uri link) openLink;

  static const String defaultMessage =
      'صدر إصدار أحدث من مُثبَت. ثبّته لتعود مزامنة بياناتك مع حسابك.';

  @override
  State<RequiredUpdatePage> createState() => _RequiredUpdatePageState();
}

class _RequiredUpdatePageState extends State<RequiredUpdatePage> {
  bool _opening = false;
  String? _error;

  Future<void> _update() async {
    final link = widget.updateLink;
    if (link == null || _opening) return;
    setState(() {
      _opening = true;
      _error = null;
    });
    final opened = await widget.openLink(link);
    if (!mounted) return;
    setState(() {
      _opening = false;
      _error = opened ? null : 'تعذر فتح رابط التحديث. أعد المحاولة.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final link = widget.updateLink;
    final version = widget.installedVersion;
    return PopScope(
      canPop: false,
      child: CompactAuthLayout(
        icon: Icons.system_update_rounded,
        title: 'حدّث التطبيق',
        subtitle: 'هذا الإصدار قديم، والمزامنة متوقفة حتى تحدّثه.',
        children: [
          Text(
            widget.message ?? RequiredUpdatePage.defaultMessage,
            style: AppTypography.bodyLarge(),
          ),
          const SizedBox(height: AppSpace.md),
          const AuthCardNote(
            icon: Icons.verified_user_outlined,
            text:
                'بياناتك محفوظة على هذا الجهاز. يمكنك متابعة التسجيل الآن، '
                'وتُرفع عملياتك تلقائيًا بعد التحديث.',
          ),
          if (link == null) ...[
            const SizedBox(height: AppSpace.md),
            Text(
              'للحصول على الإصدار الجديد تواصل مع الدعم.',
              style: AppTypography.bodySmall(color: AppColors.textSecondary),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: AppSpace.md),
            Text(_error!, style: AppTypography.caption(color: AppColors.error)),
          ],
          const SizedBox(height: AppSpace.lg),
          if (link != null) ...[
            CustomButton(
              text: 'تحديث الآن',
              icon: Icons.download_rounded,
              isLoading: _opening,
              onPressed: _update,
            ),
            const SizedBox(height: AppSpace.sm),
          ],
          CustomButton(
            text: 'متابعة بدون مزامنة',
            // The only way on is the main action when nothing can be opened.
            variant: link == null
                ? ButtonVariant.primary
                : ButtonVariant.outline,
            onPressed: widget.onContinue,
          ),
          if (version != null) ...[
            const SizedBox(height: AppSpace.md),
            Text(
              'الإصدار المثبّت: $version',
              textAlign: TextAlign.center,
              style: AppTypography.caption(color: AppColors.textMuted),
            ),
          ],
        ],
      ),
    );
  }
}
