import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/theme/app_colors.dart';
import '../../app/theme/app_typography.dart';
import '../../core/config/supabase_config.dart';
import '../../core/formatting/date_display.dart';
import '../../shared/widgets/form_sheet_components.dart';
import '../../shared/widgets/thread_components.dart';
import '../../shared/widgets/top_notice.dart';
import 'platform_review_repository.dart';

const _reasons = <String, (String, IconData)>{
  'fake_debt': ('دين وهمي', Icons.money_off_rounded),
  'harassment': ('إساءة أو تهديد', Icons.sentiment_very_dissatisfied_outlined),
  'impersonation': ('انتحال شخصية', Icons.person_off_outlined),
  'privacy': ('كشف بياناتي', Icons.visibility_outlined),
  'other': ('سبب آخر', Icons.more_horiz_rounded),
};

/// How a report reads in the person's list; also what is not picked by hand.
String _reasonName(String reason) =>
    reason == 'rating' ? 'متوسط غير عادل' : _reasons[reason]?.$1 ?? reason;

/// Shown to a store's members while the platform has suspended it.
class StoreSuspendedBanner extends StatelessWidget {
  const StoreSuspendedBanner({
    super.key,
    required this.message,
    required this.onSupport,
  });
  final String message;
  final VoidCallback onSupport;

  @override
  Widget build(BuildContext context) => ThreadCard(
    margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
    color: AppColors.warningLight,
    borderColor: AppColors.warning.withValues(alpha: .3),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(
              Icons.pause_circle_outline_rounded,
              size: 20,
              color: AppColors.warningStrong,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'المتجر موقوف مؤقتًا',
                style: AppTypography.titleSmall(color: AppColors.textPrimary),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          message,
          style: AppTypography.bodySmall(color: AppColors.textPrimary),
        ),
        const SizedBox(height: 4),
        Text(
          'لا يمكن إضافة ديون جديدة الآن. تسجيل السداد والتصحيح والرد على الاعتراضات مستمر.',
          style: AppTypography.caption(color: AppColors.textSecondary),
        ),
        TextButton(onPressed: onSupport, child: const Text('تواصل مع الدعم')),
      ],
    ),
  );
}

/// «رفع إلى إدارة المنصة» under a dispute, then its state and result. Stays
/// hidden when it isn't possible yet or the server can't be reached.
class DisputeEscalationSection extends StatefulWidget {
  const DisputeEscalationSection({
    super.key,
    required this.disputeId,
    required this.workspace,
    this.repository,
  });
  final String disputeId;

  /// The side looking at the dispute: customer or merchant.
  final String workspace;
  final PlatformReviewRepository? repository;

  @override
  State<DisputeEscalationSection> createState() =>
      _DisputeEscalationSectionState();
}

class _DisputeEscalationSectionState extends State<DisputeEscalationSection> {
  late final _repository = widget.repository ?? PlatformReviewRepository();
  DisputeEscalation? _state;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (widget.repository == null && !SupabaseConfig.cloudReady) return;
    try {
      final state = await _repository.escalation(widget.disputeId);
      if (mounted) setState(() => _state = state);
    } catch (_) {
      // Offline or an older server: the dispute works as before.
    }
  }

  Future<void> _escalate() async {
    final text = await showThreadTextDialog(
      context,
      title: 'رفع إلى إدارة المنصة',
      subtitle:
          'تراجع الإدارة السجل التقني فقط، ولا تصدر حكمًا قانونيًا بشأن الدين.',
      icon: Icons.account_balance_outlined,
      label: 'ما الذي تريد مراجعته؟',
      confirmLabel: 'رفع الاعتراض',
      minLength: 5,
      tooShortMessage: 'اكتب توضيحًا أوضح (5 أحرف على الأقل)',
    );
    if (text == null || !mounted) return;
    setState(() => _sending = true);
    String? error;
    try {
      await _repository.escalate(widget.disputeId, text);
    } catch (e) {
      error = PlatformReviewRepository.errorText(e);
    }
    if (!mounted) return;
    setState(() => _sending = false);
    TopNotice.of(context).showSnackBar(
      SnackBar(
        content: Text(error ?? 'رُفع الاعتراض. ستصلك النتيجة في إشعار.'),
        backgroundColor: error == null ? AppColors.success : AppColors.error,
      ),
    );
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final state = _state;
    if (state == null) return const SizedBox.shrink();
    if (state.status == 'none') {
      final from = state.availableFrom;
      if (from == null || from.isAfter(DateTime.now())) {
        return const SizedBox.shrink();
      }
      return Padding(
        padding: const EdgeInsets.only(top: 10),
        child: OutlinedButton.icon(
          onPressed: _sending ? null : _escalate,
          icon: const Icon(Icons.account_balance_outlined, size: 18),
          label: Text(_sending ? 'جارٍ الرفع…' : 'رفع إلى إدارة المنصة'),
        ),
      );
    }
    final closed = state.status == 'closed';
    final mine = state.openedBy == widget.workspace;
    final opened = state.openedAt;
    return ThreadCard(
      margin: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                closed
                    ? Icons.fact_check_outlined
                    : Icons.hourglass_top_rounded,
                size: 18,
                color: AppColors.primary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  closed
                      ? 'نتيجة مراجعة إدارة المنصة'
                      : 'قيد المراجعة لدى إدارة المنصة',
                  style: AppTypography.titleSmall(color: AppColors.textPrimary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (closed)
            SelectableText(
              state.outcome ?? 'انتهت المراجعة دون نتيجة مكتوبة.',
              style: AppTypography.bodySmall(color: AppColors.textPrimary),
            )
          else
            Text(
              '${mine ? 'رفعته أنت' : 'رفعه الطرف الآخر'}'
              '${opened == null ? '' : ' في ${formatDateTime(opened)}'}. ستصلك النتيجة في إشعار.',
              style: AppTypography.bodySmall(color: AppColors.textSecondary),
            ),
          const SizedBox(height: 4),
          Text(
            'مراجعة للسجل التقني، وليست حكمًا قانونيًا بشأن الدين.',
            style: AppTypography.caption(color: AppColors.textMuted),
          ),
        ],
      ),
    );
  }
}

/// Asks what happened and sends the report to the platform.
Future<void> showAbuseReportSheet(
  BuildContext context, {
  required String businessCustomerId,
  required String workspace,
  required String name,
  PlatformReviewRepository? repository,
}) async {
  final sent = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: AppColors.transparent,
    builder: (_) => _AbuseReportSheet(
      businessCustomerId: businessCustomerId,
      workspace: workspace,
      name: name,
      repository: repository ?? PlatformReviewRepository(),
    ),
  );
  if (sent == true && context.mounted) {
    TopNotice.of(context).showSnackBar(
      const SnackBar(
        content: Text('وصل بلاغك. تجد الرد في «الدعم وطلبات الحساب».'),
        backgroundColor: AppColors.success,
      ),
    );
  }
}

class _AbuseReportSheet extends StatefulWidget {
  const _AbuseReportSheet({
    required this.businessCustomerId,
    required this.workspace,
    required this.name,
    required this.repository,
  });
  final String businessCustomerId, workspace, name;
  final PlatformReviewRepository repository;

  @override
  State<_AbuseReportSheet> createState() => _AbuseReportSheetState();
}

class _AbuseReportSheetState extends State<_AbuseReportSheet> {
  final _message = TextEditingController();
  late final _options = [
    for (final r in _reasons.entries)
      // Only a store records debts.
      if (r.key != 'fake_debt' || widget.workspace == 'customer')
        (r.key, r.value.$1, r.value.$2),
  ];
  late String _reason = _options.first.$1;
  bool _sending = false;
  String? _error;

  @override
  void dispose() {
    _message.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_message.text.trim().length < 5) {
      setState(() => _error = 'اكتب ما حدث (5 أحرف على الأقل).');
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await widget.repository.report(
        businessCustomerId: widget.businessCustomerId,
        workspace: widget.workspace,
        reason: _reason,
        message: _message.text,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _sending = false;
          _error = PlatformReviewRepository.errorText(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => FormSheet(
    icon: Icons.flag_outlined,
    accent: AppColors.warningStrong,
    title: 'الإبلاغ عن ${widget.name}',
    subtitle: 'يصل البلاغ إلى فريق مُثبَت، ولا يصل إلى الطرف الآخر',
    actions: [
      sheetPrimaryButton(
        label: _sending ? 'جارٍ الإرسال…' : 'إرسال البلاغ',
        icon: Icons.send_rounded,
        onPressed: _sending ? null : _send,
      ),
      sheetSecondaryButton(
        label: 'إلغاء',
        onPressed: () => Navigator.pop(context),
      ),
    ],
    children: [
      const SheetSectionLabel('السبب'),
      ChoicePills<String>(
        color: AppColors.warningStrong,
        options: _options,
        selected: _reason,
        onSelected: (value) => setState(() => _reason = value),
      ),
      const SizedBox(height: 16),
      const SheetSectionLabel('ماذا حدث؟'),
      TextField(
        controller: _message,
        enabled: !_sending,
        minLines: 3,
        maxLines: 6,
        maxLength: 2000,
        decoration: formFieldDecoration(hint: 'اكتب ما حدث ومتى'),
      ),
      if (_error != null)
        Text(_error!, style: AppTypography.bodySmall(color: AppColors.error)),
      if (widget.workspace == 'customer') ...[
        const SizedBox(height: 8),
        const FormNote(
          icon: Icons.info_outline_rounded,
          text:
              'إن كان الخطأ في عملية بعينها، فافتحها واضغط «اعتراض» ليراجعها التاجر.',
        ),
      ],
    ],
  );
}

/// «بلاغاتي» on the support page. Hidden while there are none.
class MyReportsSection extends StatefulWidget {
  const MyReportsSection({super.key, this.repository});
  final PlatformReviewRepository? repository;

  @override
  State<MyReportsSection> createState() => _MyReportsSectionState();
}

class _MyReportsSectionState extends State<MyReportsSection> {
  List<AbuseReport> _reports = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (widget.repository == null && !SupabaseConfig.cloudReady) return;
    try {
      final reports = await (widget.repository ?? PlatformReviewRepository())
          .myReports();
      if (mounted) setState(() => _reports = reports);
    } catch (_) {
      // Offline or an older server: the page works without it.
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_reports.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 14),
        Text(
          'بلاغاتي',
          style: AppTypography.titleMedium(color: AppColors.textPrimary),
        ),
        const SizedBox(height: 10),
        for (final report in _reports)
          ThreadCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'بلاغ عن ${report.about}',
                  style: AppTypography.titleSmall(color: AppColors.textPrimary),
                ),
                Text(
                  '${_reasonName(report.reason)}، ${formatDateTime(report.createdAt)}',
                  style: AppTypography.caption(color: AppColors.textMuted),
                ),
                const SizedBox(height: 6),
                Text(
                  report.message,
                  style: AppTypography.bodySmall(
                    color: AppColors.textSecondary,
                  ),
                ),
                const Divider(height: 20),
                Text(
                  report.outcome ?? 'قيد المراجعة. سيظهر الرد هنا.',
                  style: AppTypography.bodySmall(
                    color: report.outcome == null
                        ? AppColors.textMuted
                        : AppColors.textPrimary,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
