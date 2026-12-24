import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../../app/router/app_routes.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/security/cloud_session.dart';
import '../../../core/services/cloud_error_text.dart';
import '../../../shared/widgets/empty_state.dart';
import '../../../shared/widgets/form_sheet_components.dart';
import '../../../shared/widgets/offline_note.dart';
import '../../../shared/widgets/top_notice.dart';
import '../../auth/presentation/controllers/auth_controller.dart';
import '../../auth/presentation/workspace_navigation.dart';
import '../data/store_team_repository.dart';

/// Invitations to work in a store, for the person who was invited.
class StoreInvitesScreen extends ConsumerStatefulWidget {
  const StoreInvitesScreen({super.key, this.repository});
  final StoreTeamRepository? repository;

  static Future<void> open(BuildContext context) => Navigator.of(
    context,
  ).push(AppRoutes.accountPage(builder: (_) => const StoreInvitesScreen()));

  @override
  ConsumerState<StoreInvitesScreen> createState() => _StoreInvitesScreenState();
}

class _StoreInvitesScreenState extends ConsumerState<StoreInvitesScreen> {
  late final _repository = widget.repository ?? StoreTeamRepository();
  List<StoreInvite>? _invites;
  Object? _error;
  bool _signIn = false;
  String? _answering;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final invites = await _repository.myInvites();
      if (mounted) {
        setState(() {
          _invites = invites;
          _error = null;
        });
      }
    } catch (e) {
      final signIn = await needsSignIn(e);
      if (mounted) {
        setState(() {
          _error = e;
          _signIn = signIn;
        });
      }
    }
  }

  void _say(String text, {bool error = false}) =>
      TopNotice.of(context).showSnackBar(
        SnackBar(
          content: Text(text),
          backgroundColor: error ? AppColors.error : null,
        ),
      );

  Future<void> _answer(StoreInvite invite, bool accept) async {
    if (_answering != null || !await requireInternet(context) || !mounted) {
      return;
    }
    setState(() => _answering = invite.id);
    try {
      await _repository.respond(invite.id, accept: accept);
      if (!mounted) return;
      if (!accept) {
        _say('رُفضت دعوة ${invite.name}.');
        await _load();
        return;
      }
      await _enter(invite);
    } catch (e) {
      if (!mounted) return;
      if (isWaitingForConnection(e)) {
        showConnectionWait(context, e);
      } else {
        _say(teamErrorText(e), error: true);
      }
      await _load();
    } finally {
      if (mounted) setState(() => _answering = null);
    }
  }

  /// The answer is saved; what is left is opening the store on this device.
  Future<void> _enter(StoreInvite invite) async {
    final auth = ref.read(authControllerProvider.notifier);
    try {
      final failure = await auth.refreshCloudBusinessAccess();
      if (failure != null) throw StateError(failure);
      final route = await prepareWorkspaceNavigation(
        auth: auth,
        kind: 'merchant',
      );
      if (!mounted) return;
      _say('انضممت إلى ${invite.name}.');
      Navigator.pushNamedAndRemoveUntil(context, route, (_) => false);
    } catch (e) {
      debugPrint('[StoreInvites] open store: ${e.runtimeType}');
      if (!mounted) return;
      _say(
        'قُبلت الدعوة. لفتح المتجر اضغط «تحديث الحسابات» في «مساحاتي» عند توفر الإنترنت.',
      );
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final invites = _invites;
    return Scaffold(
      backgroundColor: AppColors.backgroundLight,
      appBar: AppBar(
        backgroundColor: AppColors.backgroundLight,
        foregroundColor: AppColors.textPrimary,
        title: const Text('دعوات العمل'),
      ),
      body: _error != null
          ? isWaitingForConnection(_error!)
                ? OfflinePlaceholder(
                    title: 'الدعوات تحتاج إنترنت',
                    message: 'اتصل بالإنترنت لتظهر دعوات المتاجر لك.',
                    onRefresh: _load,
                    signIn: _signIn,
                  )
                : EmptyState(
                    icon: Icons.mail_outline_rounded,
                    title: 'تعذر فتح الدعوات',
                    subtitle: teamErrorText(_error!),
                    action: TextButton(
                      onPressed: _load,
                      child: const Text('إعادة المحاولة'),
                    ),
                  )
          : invites == null
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(16),
                children: [
                  if (invites.isEmpty)
                    const EmptyState(
                      icon: Icons.mail_outline_rounded,
                      title: 'لا توجد دعوات',
                      subtitle:
                          'عندما يدعوك صاحب متجر للعمل معه برقم هاتفك تظهر دعوته هنا.',
                    ),
                  for (final invite in invites) _card(invite),
                ],
              ),
            ),
    );
  }

  Widget _card(StoreInvite invite) {
    final role = StoreRole.values
        .where((r) => r.name == invite.role)
        .firstOrNull;
    final busy = _answering != null;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      color: AppColors.white,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              invite.name,
              style: AppTypography.titleMedium(color: AppColors.textPrimary),
            ),
            const SizedBox(height: 4),
            Text(
              'يدعوك للعمل بدور ${StoreRole.labelOf(invite.role)}',
              style: AppTypography.bodyMedium(color: AppColors.textPrimary),
            ),
            if (role != null)
              Text(
                role.about,
                style: AppTypography.bodySmall(color: AppColors.textMuted),
              ),
            if (invite.expiresAt != null)
              Text(
                'تنتهي الدعوة في \u2066${DateFormat('yyyy/MM/dd').format(invite.expiresAt!)}\u2069',
                style: AppTypography.caption(color: AppColors.textMuted),
              ),
            const SizedBox(height: 12),
            const FormNote(
              text:
                  'يرى صاحب المتجر العمليات التي تسجّلها، ولا يرى دفترك '
                  'المحلي ولا حساباتك لدى المتاجر الأخرى.',
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: FilledButton(
                    onPressed: busy ? null : () => _answer(invite, true),
                    child: Text(
                      _answering == invite.id ? 'جارٍ الإرسال…' : 'قبول',
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton(
                    onPressed: busy ? null : () => _answer(invite, false),
                    child: const Text('رفض'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
