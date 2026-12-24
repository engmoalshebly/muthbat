import '../../../../core/formatting/entry_description.dart';
import 'package:muthbat/shared/widgets/top_notice.dart';
import 'package:muthbat/core/finance/currency_info.dart';
import 'package:muthbat/core/formatting/date_display.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../shared/widgets/form_sheet_components.dart';
import '../../../../core/services/push_notification_service.dart';
import '../controllers/customer_controller.dart';
import '../../data/customer_outbox.dart';
import '../../data/customer_disputes_repository.dart';
import '../screens/customer_disputes_screen.dart';
import '../../../../app/router/app_routes.dart';
import '../../../../app/theme/app_colors.dart';

Future<bool> presentCustomerDispute(
  BuildContext context,
  WidgetRef ref, {
  required String entryId,
  String? ownerId,
  Map<String, dynamic>? entry,
  String? businessName,
}) async {
  final repository = ref.read(customerRepositoryProvider);
  final owner = repository.userId;
  if (owner == null || (ownerId != null && owner != ownerId)) return false;
  final request =
      await showModalBottomSheet<({String reason, String description})>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: AppColors.transparent,
        builder: (_) => _DisputeForm(entry: entry, businessName: businessName),
      );
  if (!context.mounted || request == null || repository.userId != owner) {
    return false;
  }
  try {
    await repository.openDispute(
      entryId: entryId,
      reason: request.reason,
      description: request.description,
    );
    if (!context.mounted || repository.userId != owner) return false;
    PushNotificationService.instance.changes.value++;
    TopNotice.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'طلبك محفوظ. سنرسله للتاجر عند توفر الإنترنت. تابع رده من «اعتراضاتي وردود المتاجر».',
        ),
      ),
    );
    return true;
  } catch (e) {
    if (context.mounted && repository.userId == owner) {
      TopNotice.of(
        context,
      ).showSnackBar(SnackBar(content: Text(repository.friendlyError(e))));
    }
    return false;
  }
}

class CustomerDisputeButton extends ConsumerStatefulWidget {
  const CustomerDisputeButton({
    super.key,
    required this.entry,
    this.ownerId,
    this.businessName,
  });
  final Map<String, dynamic> entry;
  final String? ownerId;
  final String? businessName;
  @override
  ConsumerState<CustomerDisputeButton> createState() =>
      _CustomerDisputeButtonState();
}

class _CustomerDisputeButtonState extends ConsumerState<CustomerDisputeButton> {
  bool _busy = false, _queued = false;
  String? _disputeId, _status;
  Map<String, dynamic>? _failed;
  @override
  void initState() {
    super.initState();
    CustomerOutbox.changes.addListener(_reload);
    CustomerDisputesRepository.changes.addListener(_reload);
    _loadPending();
  }

  void _reload() {
    _loadPending();
  }

  @override
  void dispose() {
    CustomerOutbox.changes.removeListener(_reload);
    CustomerDisputesRepository.changes.removeListener(_reload);
    super.dispose();
  }

  Future<void> _loadPending() async {
    final repo = ref.read(customerRepositoryProvider);
    final owner = repo.userId;
    if (owner == null || (widget.ownerId != null && owner != widget.ownerId)) {
      return;
    }
    try {
      final pending = await repo.pendingActions();
      final disputes = await CustomerDisputesRepository().local(owner);
      if (mounted && repo.userId == owner) {
        setState(() {
          final dispute = disputes
              .where((d) => d['entry_id'] == widget.entry['id'])
              .firstOrNull;
          _disputeId = dispute?['id'] as String?;
          _status = dispute?['status'] as String?;
          _failed = pending
              .where(
                (a) =>
                    a['target_id'] == widget.entry['id'] &&
                    a['status'] == 'failed',
              )
              .firstOrNull;
          _queued = pending.any(
            (a) =>
                a['target_id'] == widget.entry['id'] &&
                a['status'] == 'pending',
          );
        });
      }
    } catch (_) {
      /* Submission will expose any local storage failure. */
    }
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    if (entry['id'] is! String) {
      return const SizedBox.shrink();
    }
    final active = {
      'open',
      'awaiting_merchant',
      'awaiting_customer',
      'escalated',
    }.contains(_status ?? entry['dispute_status']);
    if (_disputeId != null || active || _failed != null || _queued) {
      return OutlinedButton.icon(
        icon: const Icon(Icons.forum_outlined),
        label: Text(
          _failed != null
              ? 'لم يُرسل طلبك • اضغط للمراجعة'
              : _queued || active
              ? 'متابعة طلبك'
              : 'عرض رد التاجر',
        ),
        onPressed: () => Navigator.of(context).push(
          AppRoutes.accountPage(
            builder: (_) => CustomerDisputesScreen(
              disputeId: _disputeId,
              entryId: entry['id'] as String,
            ),
          ),
        ),
      );
    }
    if (entry['entry_type'] == 'reversal' ||
        entry['is_reversed'] == true ||
        entry['is_reversed'] == 1) {
      return const SizedBox.shrink();
    }
    return OutlinedButton.icon(
      icon: const Icon(Icons.report_problem_outlined),
      label: const Text('لدي مشكلة'),
      onPressed: _busy || _queued || active
          ? null
          : () async {
              setState(() => _busy = true);
              final saved = await presentCustomerDispute(
                context,
                ref,
                entryId: entry['id'] as String,
                ownerId: widget.ownerId,
                entry: entry,
                businessName: widget.businessName,
              );
              if (mounted) {
                setState(() {
                  _busy = false;
                  _queued = saved;
                });
              }
            },
    );
  }
}

class _DisputeForm extends StatefulWidget {
  const _DisputeForm({this.entry, this.businessName});
  final Map<String, dynamic>? entry;
  final String? businessName;
  @override
  State<_DisputeForm> createState() => _DisputeFormState();
}

class _DisputeFormState extends State<_DisputeForm> {
  final _form = GlobalKey<FormState>();
  final _description = TextEditingController();
  String _reason = 'wrong_amount';

  /// Each reason with its icon and an example that shows what to write.
  static const _reasons = <String, (String, IconData, String)>{
    'wrong_amount': (
      'المبلغ غير صحيح',
      Icons.calculate_outlined,
      'مثال: سُجل 5000 والصحيح 500',
    ),
    'unknown_transaction': (
      'لم أقم بهذه العملية',
      Icons.help_outline_rounded,
      'مثال: لم أشترِ شيئًا في هذا اليوم',
    ),
    'duplicate': (
      'العملية مكررة',
      Icons.copy_all_outlined,
      'مثال: سُجلت نفس الفاتورة مرتين',
    ),
    'already_paid': (
      'تم سدادها مسبقًا',
      Icons.price_check_rounded,
      'مثال: دفعتها نقدًا يوم الخميس',
    ),
    'wrong_date': (
      'التاريخ غير صحيح',
      Icons.event_busy_outlined,
      'مثال: كانت العملية في الشهر الماضي',
    ),
    'wrong_description': (
      'الوصف غير صحيح',
      Icons.edit_note_rounded,
      'مثال: الأصناف المذكورة ليست مشترياتي',
    ),
    'other': ('سبب آخر', Icons.more_horiz_rounded, 'اكتب المشكلة باختصار'),
  };

  @override
  void dispose() {
    _description.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_form.currentState!.validate()) return;
    Navigator.pop(context, (
      reason: _reason,
      description: _description.text.trim(),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final occurred = DateTime.tryParse(entry?['occurred_at']?.toString() ?? '');
    return Form(
      key: _form,
      child: FormSheet(
        icon: Icons.report_problem_outlined,
        accent: AppColors.warningStrong,
        title: 'الإبلاغ عن مشكلة',
        subtitle: widget.businessName == null
            ? 'سنطلب من التاجر مراجعة هذه العملية'
            : 'سنطلب من ${widget.businessName} مراجعة هذه العملية',
        actions: [
          sheetPrimaryButton(
            label: 'إرسال للتاجر',
            icon: Icons.send_rounded,
            onPressed: _submit,
          ),
          sheetSecondaryButton(
            label: 'إلغاء',
            onPressed: () => Navigator.pop(context),
          ),
        ],
        children: [
          if (entry != null) ...[
            SubjectSummaryCard(
              label: 'العملية',
              title: entry['description']?.toString().trim().isNotEmpty == true
                  ? readableEntryDescription(entry['description'])
                  : 'عملية مسجلة',
              amount: formatMoneyAmount(
                num.tryParse('${entry['amount']}') ?? 0,
                '${entry['currency_code'] ?? ''}',
              ),
              lines: [if (occurred != null) formatDateTime(occurred)],
            ),
            const SizedBox(height: 14),
          ],
          const SheetSectionLabel('ما المشكلة؟'),
          ChoicePills<String>(
            color: AppColors.warningStrong,
            options: [
              for (final reason in _reasons.entries)
                (reason.key, reason.value.$1, reason.value.$2),
            ],
            selected: _reason,
            onSelected: (value) => setState(() => _reason = value),
          ),
          const SizedBox(height: 16),
          const SheetSectionLabel('اشرح للتاجر'),
          TextFormField(
            controller: _description,
            minLines: 3,
            maxLines: 5,
            // The server keeps objections between 5 and 2000 characters.
            maxLength: 2000,
            textInputAction: TextInputAction.newline,
            decoration: formFieldDecoration(
              hint: _reasons[_reason]!.$3,
              helper: 'اكتب تفاصيل تساعد التاجر على التحقق (5 أحرف على الأقل)',
            ),
            validator: (value) {
              final text = (value ?? '').trim();
              if (text.isEmpty) return 'اكتب توضيحًا قصيرًا للتاجر';
              if (text.length < 5) {
                return 'اكتب توضيحًا أوضح (5 أحرف على الأقل)';
              }
              return null;
            },
          ),
          const SizedBox(height: 8),
          const FormNote(
            icon: Icons.verified_user_outlined,
            text:
                'يبقى المبلغ كما هو حتى يوافق التاجر على تغييره. '
                'يُحفظ طلبك على جهازك ويُرسل تلقائيًا عند توفر الإنترنت.',
          ),
        ],
      ),
    );
  }
}
