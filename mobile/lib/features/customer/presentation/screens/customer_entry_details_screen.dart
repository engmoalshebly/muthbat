import '../../../../core/formatting/entry_description.dart';
import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/core/finance/currency_info.dart';
import 'package:muthbat/core/formatting/date_display.dart';
import 'package:muthbat/app/theme/app_scale.dart';
import 'package:flutter/material.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../auth/presentation/controllers/auth_controller.dart';
import '../widgets/customer_dispute_button.dart';
import '../../../../shared/widgets/ledger_entry_items_section.dart';
import '../../../merchant/data/entry_attachment_repository.dart';
import '../../../merchant/presentation/widgets/amend_entry_sheet.dart';
import '../../../merchant/presentation/widgets/entry_attachment_section.dart';

/// Read-only customer receipt. No merchant mutation controls are exposed.
class CustomerEntryDetailsScreen extends ConsumerWidget {
  const CustomerEntryDetailsScreen({
    super.key,
    required this.businessName,
    required this.entry,
    this.ownerId,
    this.loadAttachment,
  });
  final String businessName;
  final Map<String, dynamic> entry;
  final String? ownerId;

  /// Replaces [EntryAttachmentRepository.remoteUrl] in tests.
  final Future<String?> Function(String entryId)? loadAttachment;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ownerId != null &&
        ref.watch(authControllerProvider.select((s) => s.userId)) != ownerId) {
      return const Scaffold(
        body: Center(child: Text('تغير الحساب. افتح العملية من حسابك الحالي.')),
      );
    }
    final date = DateTime.tryParse(entry['occurred_at']?.toString() ?? '');
    final entryType = entry['entry_type']?.toString() ?? '';
    final type =
        const {
          'debt': 'دين',
          'payment': 'دفعة',
          'discount': 'خصم',
          'reversal': 'قيد تصحيحي',
          'opening_balance': 'رصيد افتتاحي',
        }[entryType] ??
        'عملية';
    final currency = '${entry['currency_code'] ?? 'YER'}';
    final amount = formatMoneyAmount(
      num.tryParse('${entry['amount'] ?? 0}') ?? 0,
      currency,
    );
    final description = readableEntryDescription(entry['description']).trim();
    final reversed = entry['is_reversed'] == true;
    final dispute = entry['dispute_status']?.toString();
    final note = entry['dispute_resolution_note']?.toString() ?? '';
    final resolvedAt = DateTime.tryParse(
      entry['dispute_resolved_at']?.toString() ?? '',
    );
    final accent = AppColors.transactionColor(entryType);
    final reference = entry['id']?.toString() ?? '';
    final dueDate = formatDueDate(entry['due_date']) ?? '';
    return Scaffold(
      backgroundColor: AppColors.backgroundLight,
      appBar: AppBar(
        backgroundColor: AppColors.backgroundLight,
        elevation: 0,
        title: const Text(
          'تفاصيل الحركة',
          style: TextStyle(
            fontSize: AppTypeSize.action,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        children: [
          _card(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 16),
            child: Column(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: .10),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    AppIcons.transaction(entryType),
                    color: accent,
                    size: 24,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  type,
                  style: const TextStyle(
                    fontSize: AppTypeSize.detail,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 4),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    amount,
                    style: TextStyle(
                      fontSize: AppTypeSize.pageTitle + 4,
                      fontWeight: FontWeight.w700,
                      color: accent,
                      decoration: reversed ? TextDecoration.lineThrough : null,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  businessName,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: AppTypeSize.label,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textPrimary,
                  ),
                ),
                if (date != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    formatDateTime(date),
                    style: const TextStyle(
                      fontSize: AppTypeSize.caption,
                      color: AppColors.textMuted,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _chip(
                      reversed ? 'تم عكسها بقيد تصحيحي' : 'مسجلة في الحساب',
                      reversed ? AppColors.textMuted : AppColors.paymentGreen,
                      reversed
                          ? Icons.undo_rounded
                          : Icons.check_circle_outline_rounded,
                    ),
                    if (dispute == 'open')
                      _chip(
                        'اعتراض مفتوح',
                        AppColors.warningStrong,
                        Icons.flag_outlined,
                      ),
                    if (dispute == 'resolved')
                      _chip(
                        'تمت معالجة الاعتراض',
                        AppColors.primary,
                        Icons.task_alt_rounded,
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          _sectionLabel('الوصف'),
          _card(
            child: SelectableText(
              description.isEmpty ? 'لم يُضف وصف لهذه الحركة' : description,
              style: TextStyle(
                fontSize: AppTypeSize.label,
                height: 1.6,
                color: description.isEmpty
                    ? AppColors.textMuted
                    : AppColors.textPrimary,
              ),
            ),
          ),
          if (dueDate.isNotEmpty) ...[
            const SizedBox(height: 12),
            _card(
              child: Row(
                children: [
                  const Icon(
                    Icons.event_outlined,
                    size: 18,
                    color: AppColors.textSecondary,
                  ),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'تاريخ الاستحقاق',
                      style: TextStyle(
                        fontSize: AppTypeSize.label,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                  Text(
                    dueDate,
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(
                      fontSize: AppTypeSize.label,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (reference.isNotEmpty)
            EntryAttachmentSection.whenPresent(
              key: ValueKey('attachment-$reference'),
              find: () =>
                  (loadAttachment ?? EntryAttachmentRepository().remoteUrl)(
                    reference,
                  ),
              header: Padding(
                padding: const EdgeInsets.only(top: 12),
                child: _sectionLabel('المرفق'),
              ),
            ),
          if (note.isNotEmpty || resolvedAt != null) ...[
            const SizedBox(height: 12),
            _sectionLabel('رد المتجر على الاعتراض'),
            _card(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (note.isNotEmpty)
                    SelectableText(
                      note,
                      style: const TextStyle(
                        fontSize: AppTypeSize.label,
                        height: 1.6,
                      ),
                    ),
                  if (resolvedAt != null) ...[
                    if (note.isNotEmpty) const SizedBox(height: 6),
                    Text(
                      'عولج في ${formatDateTime(resolvedAt)}',
                      style: const TextStyle(
                        fontSize: AppTypeSize.caption,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
          LedgerEntryItemsSection(
            entryId: reference,
            entryType: entryType,
            currencyCode: currency,
          ),
          EntryHistorySection(entryId: reference),
          const SizedBox(height: 4),
          CustomerDisputeButton(
            entry: entry,
            ownerId: ownerId,
            businessName: businessName,
          ),
          if (reference.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 14),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Text(
                    'مرجع الحركة: ',
                    style: TextStyle(
                      fontSize: AppTypeSize.caption,
                      color: AppColors.textMuted,
                    ),
                  ),
                  Flexible(
                    child: SelectableText(
                      reference,
                      maxLines: 1,
                      style: const TextStyle(
                        fontSize: AppTypeSize.caption - 1,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          const Padding(
            padding: EdgeInsets.fromLTRB(8, 8, 8, 0),
            child: Text(
              'الاعتراض لا يغيّر رصيدك حتى يعالجه المتجر.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: AppTypeSize.caption,
                color: AppColors.textMuted,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _card({required Widget child, EdgeInsets? padding}) => Container(
    padding: padding ?? const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: AppColors.white,
      borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
      border: Border.all(color: AppColors.borderLight),
    ),
    child: child,
  );

  Widget _sectionLabel(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
    child: Text(
      text,
      style: const TextStyle(
        fontSize: AppTypeSize.caption,
        fontWeight: FontWeight.w600,
        color: AppColors.textSecondary,
      ),
    ),
  );

  Widget _chip(String label, Color color, IconData icon) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(
      color: color.withValues(alpha: .10),
      borderRadius: BorderRadius.circular(AppDecorations.radiusPill),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 4),
        Text(
          label,
          style: TextStyle(
            fontSize: AppTypeSize.caption,
            fontWeight: FontWeight.w500,
            color: color,
          ),
        ),
      ],
    ),
  );
}
