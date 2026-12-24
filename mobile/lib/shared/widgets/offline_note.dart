import 'package:flutter/material.dart';

import '../../app/router/app_routes.dart';
import '../../app/theme/app_colors.dart';
import '../../app/theme/app_scale.dart';
import '../../app/theme/app_typography.dart';
import '../../core/security/cloud_session.dart';
import '../../core/services/network_status.dart';
import 'top_notice.dart';

/// A quiet line about internet: what a page shows without it, or that a step
/// needs it. Never styled as an error.
class OfflineNote extends StatelessWidget {
  const OfflineNote(
    this.text, {
    super.key,
    this.padding = const EdgeInsets.only(bottom: AppSpace.md),
  });

  static const savedCopy = 'نعرض آخر نسخة محفوظة، وتتحدث عند توفر الإنترنت.';
  static const willSync = 'محفوظ على جهازك، ويُرفع تلقائيًا عند توفر الإنترنت.';

  static const signIn =
      'بياناتك محفوظة على جهازك. سجّل الدخول لاستكمال المزامنة.';

  final String text;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => Padding(
    padding: padding,
    child: Row(
      children: [
        const Icon(Icons.wifi_rounded, size: 14, color: AppColors.textMuted),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            style: AppTypography.caption(color: AppColors.textMuted),
          ),
        ),
      ],
    ),
  );
}

/// Stands in for a page that has nothing saved on this device yet.
class OfflinePlaceholder extends StatelessWidget {
  const OfflinePlaceholder({
    super.key,
    this.title = 'تظهر هذه الصفحة بعد أول اتصال',
    this.message =
        'اتصل بالإنترنت مرة واحدة لتُحفظ على جهازك، ثم تفتح بعدها دون إنترنت.',
    this.onRefresh,
    this.signIn = false,
  });

  /// Signing in again is what is missing, not internet.
  final bool signIn;

  final String title, message;
  final VoidCallback? onRefresh;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(AppSpace.section),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.wifi_rounded, size: 40, color: AppColors.textMuted),
          const SizedBox(height: AppSpace.md),
          Text(
            signIn ? 'سجّل الدخول لعرض هذه الصفحة' : title,
            textAlign: TextAlign.center,
            style: AppTypography.titleMedium(color: AppColors.textPrimary),
          ),
          const SizedBox(height: AppSpace.xs),
          Text(
            signIn ? OfflineNote.signIn : message,
            textAlign: TextAlign.center,
            style: AppTypography.bodySmall(color: AppColors.textSecondary),
          ),
          if (signIn) ...[
            const SizedBox(height: AppSpace.md),
            TextButton(
              onPressed: () => Navigator.pushNamed(context, AppRoutes.login),
              child: const Text('تسجيل الدخول'),
            ),
          ] else if (onRefresh != null) ...[
            const SizedBox(height: AppSpace.md),
            TextButton(onPressed: onRefresh, child: const Text('تحديث')),
          ],
        ],
      ),
    ),
  );
}

void showNeedsInternet(BuildContext context) => TopNotice.of(
  context,
).showSnackBar(const SnackBar(content: Text(needsInternetText)));

/// After a step that found the server reachable and still could not finish.
void showConnectionWait(BuildContext context, Object error) =>
    error is CloudSessionRequired
    ? TopNotice.of(
        context,
      ).showSnackBar(const SnackBar(content: Text(OfflineNote.signIn)))
    : showNeedsInternet(context);

/// For a step that only works online: true to go on, otherwise a quiet notice.
Future<bool> requireInternet(BuildContext context) async {
  final online = await NetworkStatus.isOnline();
  if (!context.mounted) return false;
  if (!online) showNeedsInternet(context);
  return online;
}
