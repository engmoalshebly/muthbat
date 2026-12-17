import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:muthbat/app/theme/app_colors.dart';
import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/app/theme/app_typography.dart';
import 'package:muthbat/core/config/supabase_config.dart';
import 'package:muthbat/core/database/app_database.dart';

class _DisputeEventItem {
  const _DisputeEventItem({
    required this.type,
    required this.createdAt,
    this.note,
  });

  final String type;
  final DateTime createdAt;
  final String? note;

  String get label => switch (type) {
    'opened' => 'فُتح الاعتراض',
    'merchant_replied' => 'رد التاجر',
    'customer_replied' => 'رد العميل',
    'accepted' => 'قُبل الاعتراض وأُلغي القيد',
    'partially_accepted' => 'قُبل جزئيًا وصُحِّح المبلغ',
    'rejected' => 'رُفض الاعتراض',
    'escalated' => 'تأخر الرد وتصعّد التنبيه',
    'closed' => 'أُغلق الاعتراض',
    _ => type,
  };

  IconData get icon => switch (type) {
    'opened' => Icons.flag_outlined,
    'merchant_replied' => Icons.storefront_outlined,
    'customer_replied' => Icons.person_outline_rounded,
    'accepted' => Icons.check_circle_outline_rounded,
    'partially_accepted' => Icons.edit_note_rounded,
    'rejected' => Icons.cancel_outlined,
    'escalated' => Icons.warning_amber_rounded,
    'closed' => Icons.lock_outline_rounded,
    _ => Icons.circle_outlined,
  };

  Color get color => switch (type) {
    'accepted' => AppColors.success,
    'partially_accepted' => AppColors.accentGoldDark,
    'rejected' => AppColors.error,
    'escalated' => AppColors.warning,
    _ => AppColors.primary,
  };
}

/// سجل أحداث الاعتراض من جدول `dispute_events` (قابل للطي).
class DisputeTimelineSection extends StatefulWidget {
  const DisputeTimelineSection({super.key, required this.disputeId});

  final String disputeId;

  @override
  State<DisputeTimelineSection> createState() => _DisputeTimelineSectionState();
}

class _DisputeTimelineSectionState extends State<DisputeTimelineSection> {
  List<_DisputeEventItem>? _events;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant DisputeTimelineSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.disputeId != widget.disputeId) _load();
  }

  Future<void> _load() async {
    if (!SupabaseConfig.cloudReady) return;
    try {
      final client = Supabase.instance.client;
      if (client.auth.currentUser == null) return;
      final serverId = AppDatabase.instance.accountId != null
          ? (await AppDatabase.instance.getServerId(widget.disputeId) ??
                widget.disputeId)
          : widget.disputeId;
      final rows = await client
          .from('dispute_events')
          .select('event_type, note, created_at')
          .eq('dispute_id', serverId)
          .order('created_at')
          .timeout(const Duration(seconds: 12));
      if (!mounted) return;
      setState(() {
        _failed = false;
        _events = [
          for (final r in rows)
            _DisputeEventItem(
              type: r['event_type'] as String? ?? '',
              note: r['note'] as String?,
              createdAt: DateTime.parse(r['created_at'] as String).toLocal(),
            ),
        ];
      });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_failed || _events == null || _events!.isEmpty) {
      return const SizedBox.shrink();
    }
    final date = DateFormat('yyyy/MM/dd - hh:mm a', 'ar');
    return Container(
      margin: const EdgeInsets.only(top: 10),
      decoration: BoxDecoration(
        color: AppColors.backgroundLight,
        borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
        border: Border.all(color: AppColors.borderLight),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: AppColors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 12),
          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
          leading: const Icon(
            Icons.timeline_rounded,
            size: 18,
            color: AppColors.primary,
          ),
          title: Text(
            'سجل أحداث الاعتراض (${_events!.length})',
            style: AppTypography.caption(
              color: AppColors.textPrimary,
            ).copyWith(fontWeight: FontWeight.w700),
          ),
          children: [
            for (final ev in _events!)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(ev.icon, size: 16, color: ev.color),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            ev.label,
                            style: AppTypography.caption(
                              color: AppColors.textPrimary,
                            ).copyWith(fontWeight: FontWeight.w700),
                          ),
                          if (ev.note?.trim().isNotEmpty == true)
                            Text(
                              ev.note!.trim(),
                              style: AppTypography.caption(
                                color: AppColors.textSecondary,
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      date.format(ev.createdAt),
                      style: AppTypography.caption(color: AppColors.textMuted),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
