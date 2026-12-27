import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_decorations.dart';
import '../../../app/theme/app_icons.dart';
import '../../../app/theme/app_scale.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/config/supabase_config.dart';
import '../../../core/database/pending_settings.dart';
import '../../../core/security/cloud_session.dart';
import '../../../shared/widgets/account_components.dart';
import '../../auth/presentation/controllers/auth_controller.dart';
import '../../customer/data/models/customer_summary_model.dart';
import '../../merchant/presentation/widgets/business_logo_avatar.dart';
import '../../ratings/rating_widgets.dart';
import '../data/profile_sharing.dart';

/// Reads and saves the choice; replaced in tests.
class ProfileSharingAccess {
  const ProfileSharingAccess();
  Future<ProfileSharing?> saved() => ProfileSharing.saved();
  Future<void> refresh() async {
    if (!SupabaseConfig.cloudReady) return;
    await openCloudSession();
    await ProfileSharing.refresh(Supabase.instance.client);
  }

  Future<String?> set(bool shared) => ProfileSharing.set(shared);
}

final profileSharingAccessProvider = Provider(
  (_) => const ProfileSharingAccess(),
);

/// The choice as this device knows it: null until the server or the person
/// has answered. One value for the card, the settings and the link requests.
final profileSharingProvider =
    StateNotifierProvider.autoDispose<ProfileSharingNotifier, ProfileSharing?>((
      ref,
    ) {
      // Another account starts from nothing.
      ref.watch(authControllerProvider.select((auth) => auth.userId));
      return ProfileSharingNotifier(ref.watch(profileSharingAccessProvider));
    });

class ProfileSharingNotifier extends StateNotifier<ProfileSharing?> {
  ProfileSharingNotifier(this._access) : super(null) {
    PendingSettings.changes.addListener(_show);
    unawaited(refresh());
  }

  final ProfileSharingAccess _access;

  /// Also after each successful sync: the first read may have failed, and
  /// another phone may have changed the choice.
  Future<void> refresh() async {
    await _show();
    try {
      await _access.refresh();
    } catch (e) {
      debugPrint('[ProfileSharing] refresh: ${e.runtimeType}');
    }
    await _show();
  }

  Future<void> _show() async {
    try {
      final saved = await _access.saved();
      if (mounted) state = saved;
    } catch (e) {
      debugPrint('[ProfileSharing] read: ${e.runtimeType}');
    }
  }

  Future<void> set(bool shared) async {
    try {
      await _access.set(shared);
    } catch (e) {
      debugPrint('[ProfileSharing] set: ${e.runtimeType}');
    }
    await _show();
  }

  @override
  void dispose() {
    PendingSettings.changes.removeListener(_show);
    super.dispose();
  }
}

/// Asks a linked customer once whether stores may see their profile.
class ProfileSharingCard extends ConsumerStatefulWidget {
  const ProfileSharingCard({super.key});

  @override
  ConsumerState<ProfileSharingCard> createState() => _ProfileSharingCardState();
}

class _ProfileSharingCardState extends ConsumerState<ProfileSharingCard> {
  bool _saving = false;

  Future<void> _answer(bool shared) async {
    setState(() => _saving = true);
    await ref.read(profileSharingProvider.notifier).set(shared);
    if (mounted) setState(() => _saving = false);
  }

  @override
  Widget build(BuildContext context) {
    final sharing = ref.watch(profileSharingProvider);
    if (sharing == null || sharing.answered) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Container(
        padding: const EdgeInsets.all(AppSpace.lg),
        decoration: BoxDecoration(
          color: AppColors.surfaceLight,
          borderRadius: AppDecorations.roundedMedium,
          border: Border.all(color: AppColors.borderLight),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('هل تريد أن تعرفك متاجرك؟', style: AppTypography.titleSmall()),
            const SizedBox(height: 4),
            Text(
              'عند الموافقة ترى المتاجر المربوطة بك اسمك وصورتك ومدينتك. '
              'يمكنك إيقاف ذلك في أي وقت من الإعدادات.',
              style: AppTypography.bodySmall(color: AppColors.textSecondary),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                FilledButton(
                  onPressed: _saving ? null : () => _answer(true),
                  child: const Text('موافق'),
                ),
                TextButton(
                  onPressed: _saving ? null : () => _answer(false),
                  child: const Text('ليس الآن'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The same choice in the settings, where it can be changed at any time.
class ProfileSharingOption extends ConsumerWidget {
  const ProfileSharingOption({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sharing = ref.watch(profileSharingProvider);
    final shared = sharing?.shared ?? false;
    final refusal = sharing?.refusal;
    return AccountOption(
      icon: Icons.badge_outlined,
      title: 'إظهار بياناتي للمتاجر المربوطة',
      subtitle: 'اسمك وصورتك ومدينتك. لا يؤثر في حساباتك',
      note: sharing == null
          ? 'لم نقرأ اختيارك بعد. يحتاج إنترنت'
          : refusal != null
          ? 'لم يُحفظ آخر تغيير: $refusal'
          : sharing.waiting
          ? 'يُرسل اختيارك عند توفر الإنترنت. حتى ذلك الحين يسري الاختيار السابق'
          : null,
      switched: shared,
      // Unknown is not "off": nothing to turn over before the first read.
      onTap: sharing == null
          ? null
          : () => ref.read(profileSharingProvider.notifier).set(!shared),
    );
  }
}

/// A store asking to be linked: who it is, and what it will see.
class LinkRequestCard extends ConsumerStatefulWidget {
  const LinkRequestCard({
    super.key,
    required this.request,
    required this.busy,
    required this.onAnswer,
  });

  final CustomerLinkRequestModel request;
  final bool busy;
  final void Function(bool accept) onAnswer;

  @override
  ConsumerState<LinkRequestCard> createState() => _LinkRequestCardState();
}

class _LinkRequestCardState extends ConsumerState<LinkRequestCard> {
  /// What the person ticked here; null while they have not touched the box.
  bool? _ticked;

  /// Ticked for someone never asked, otherwise their own earlier answer.
  bool _choice(ProfileSharing sharing) =>
      _ticked ?? (!sharing.answered || sharing.shared);

  void _accept() {
    final sharing = ref.read(profileSharingProvider);
    // Sent even when it looks unchanged: another phone may have changed it.
    // Neither waits for the server, so leaving the page loses neither.
    if (sharing != null) {
      unawaited(
        ref.read(profileSharingProvider.notifier).set(_choice(sharing)),
      );
    }
    widget.onAnswer(true);
  }

  @override
  Widget build(BuildContext context) {
    final request = widget.request;
    final sharing = ref.watch(profileSharingProvider);
    final busy = widget.busy;
    final about = [
      request.businessType,
      request.businessCity,
    ].map((v) => v?.trim() ?? '').where((v) => v.isNotEmpty).join(' • ');
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
    );
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(AppSpace.lg),
      decoration: BoxDecoration(
        color: AppColors.accentGold.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(AppDecorations.radiusSheet),
        border: Border.all(color: AppColors.accentGold.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              BusinessLogoAvatar(
                name: request.businessName,
                path: request.businessLogoPath ?? '',
                size: 48,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      request.businessName,
                      style: AppTypography.titleSmall(
                        color: AppColors.primaryDark,
                      ),
                    ),
                    if (about.isNotEmpty)
                      Text(
                        about,
                        style: AppTypography.caption(
                          color: AppColors.textSecondary,
                        ),
                      ),
                    if (request.businessRating case final rating?)
                      StoreAverage(rating),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            'يرغب هذا المتجر بربط حسابك لعرض الحركات والديون. الربط لا يعني الإقرار بصحة العمليات.',
            style: AppTypography.caption(color: AppColors.textSecondary),
          ),
          // Not known yet whether they were asked before: nothing is guessed,
          // and the card on the home page asks later.
          if (sharing != null)
            CheckboxListTile(
              value: _choice(sharing),
              onChanged: busy
                  ? null
                  : (value) => setState(() => _ticked = value ?? false),
              controlAffinity: ListTileControlAffinity.leading,
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(
                'سيرى المتجر اسمك وصورتك ومدينتك',
                style: AppTypography.bodySmall(color: AppColors.textPrimary),
              ),
              subtitle: Text(
                'يسري هذا الاختيار على كل متاجرك المربوطة',
                style: AppTypography.caption(color: AppColors.textMuted),
              ),
            ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: busy ? null : _accept,
                  icon: const Icon(AppIcons.check, size: 16),
                  label: const Text('قبول الربط'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.paymentGreen,
                    foregroundColor: AppColors.white,
                    shape: shape,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: busy ? null : () => widget.onAnswer(false),
                  icon: const Icon(AppIcons.close, size: 16),
                  label: const Text('رفض'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.debtRed,
                    side: const BorderSide(color: AppColors.debtRed),
                    shape: shape,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
