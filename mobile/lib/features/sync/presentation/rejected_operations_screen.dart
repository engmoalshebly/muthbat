import 'package:muthbat/app/theme/app_scale.dart';
import 'package:muthbat/shared/widgets/top_notice.dart';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_decorations.dart';
import '../../../app/theme/app_icons.dart';
import '../../../core/database/app_database.dart';
import '../../../core/sync/sync_engine.dart';
import '../../../core/sync/sync_policy.dart';
import '../../merchant/data/correction_refusals.dart';
import '../../auth/data/business_access_repository.dart';
import '../../subscription/presentation/my_plan_screen.dart';

/// قائمة صريحة ودائمة للأوامر التي رفضها الخادم.
/// يمكن تصحيح السبب ثم إعادة المحاولة، أو سحب العملية من هذا الجهاز بتأكيد صريح.
class RejectedOperationsScreen extends StatefulWidget {
  const RejectedOperationsScreen({super.key, this.loadOperations});

  final Future<List<Map<String, dynamic>>> Function()? loadOperations;

  @override
  State<RejectedOperationsScreen> createState() =>
      _RejectedOperationsScreenState();
}

class _RejectedOperationsScreenState extends State<RejectedOperationsScreen> {
  late Future<List<Map<String, dynamic>>> _operations;

  /// Staff can't upgrade: the plan belongs to the store's owner.
  bool _staff = false;

  @override
  void initState() {
    super.initState();
    _operations = _load();
    _loadRole();
  }

  Future<void> _loadRole() async {
    final account = AppDatabase.instance.accountId;
    if (account == null) return;
    try {
      final access = await BusinessAccessRepository().cached(account);
      if (mounted && access != null && access.role != 'owner') {
        setState(() => _staff = true);
      }
    } catch (_) {
      // Unknown role: the button stays, and the server decides.
    }
  }

  Future<List<Map<String, dynamic>>> _load() =>
      widget.loadOperations?.call() ??
      AppDatabase.instance.getDeadLetterMutations();

  void _refresh() => setState(() => _operations = _load());

  Future<void> _retry(String requestId) => _run(() async {
    await AppDatabase.instance.retryDeadLetterMutation(requestId);
    await SyncEngine.instance.triggerSync(retryNow: true);
  });

  Future<void> _discard(String requestId) => _run(() async {
    await AppDatabase.instance.discardDeadLetterMutation(requestId);
    // Blocked operations that depended on other work can now proceed.
    await SyncEngine.instance.triggerSync(retryNow: true);
  });

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } on StateError catch (error) {
      if (mounted) {
        TopNotice.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.message)));
      }
    }
    if (mounted) _refresh();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('عمليات رفضها الخادم')),
      body: FutureBuilder<List<Map<String, dynamic>>>(
        future: _operations,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return Center(
              child: Text('تعذر قراءة العمليات: ${snapshot.error}'),
            );
          }
          final rows = snapshot.data ?? const [];
          if (rows.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(AppSpace.section),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(AppIcons.synced, color: AppColors.success, size: 52),
                    SizedBox(height: 12),
                    Text('لا توجد عمليات مرفوضة'),
                  ],
                ),
              ),
            );
          }
          return RefreshIndicator(
            onRefresh: () async => _refresh(),
            child: ListView.separated(
              padding: const EdgeInsets.all(AppSpace.lg),
              itemCount: rows.length,
              separatorBuilder: (_, _) => const SizedBox(height: 12),
              itemBuilder: (context, index) => _RejectedOperationCard(
                operation: rows[index],
                staff: _staff,
                onRetry: _retry,
                onDiscard: _discard,
              ),
            ),
          );
        },
      ),
    );
  }
}

class _RejectedOperationCard extends StatelessWidget {
  const _RejectedOperationCard({
    required this.operation,
    required this.staff,
    required this.onRetry,
    required this.onDiscard,
  });

  final Map<String, dynamic> operation;
  final bool staff;
  final Future<void> Function(String requestId) onRetry;
  final Future<void> Function(String requestId) onDiscard;

  @override
  Widget build(BuildContext context) {
    final requestId = operation['client_request_id'] as String;
    final command = operation['command_type'] as String? ?? 'unknown';
    final payload = _payload(operation['payload_json']);
    final amount =
        payload['p_amount'] ??
        payload['p_corrected_amount'] ??
        payload['amount'];
    final currency = payload['p_currency_code'] ?? payload['currencyCode'];
    final code = operation['last_error_code'] as String?;
    final rawError = operation['last_error'] as String?;
    final isPlanLimit = isPlanLimitRejection(rawError, code: code);
    final error = rejectionReason(rawError, code: code, command: command);
    final name = operation['customer_name'] as String?;
    final storeName = (operation['store_name'] as String?)?.trim() ?? '';
    final dependents = operation['dependent_count'] as num? ?? 0;
    // The code only helps when the reason is not put in words.
    final explained =
        error != rawError?.trim() && error != _unexplainedRejection;
    // Sending it again cannot succeed, so removing it is the only way on.
    final neverAccepted = isReplyRefusedByRole(command, rawError);
    final reply = command == disputeReplyCommand
        ? (payload['p_message'] as String?)?.trim() ?? ''
        : '';
    return Card(
      color: AppColors.errorLight,
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(AppIcons.warning, color: AppColors.error),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _label(command, payload),
                    style: const TextStyle(fontWeight: FontWeight.w500),
                  ),
                ),
                if (amount != null)
                  Text('${amount.toString()} ${currency ?? ''}'.trim()),
              ],
            ),
            const SizedBox(height: 10),
            // The list holds the work of every store, not only the open one.
            if (storeName.isNotEmpty || neverAccepted) ...[
              Text(
                storeName.isNotEmpty
                    ? 'المتجر: $storeName'
                    : 'المتجر: متجر غادرته أو لم تعد بياناته على هذا الهاتف',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 6),
            ],
            if (name != null)
              Text(name, style: const TextStyle(fontWeight: FontWeight.w500)),
            if (reply.isNotEmpty) ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(AppSpace.md),
                decoration: BoxDecoration(
                  color: AppColors.white,
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusControl,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'نص الرد',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 2),
                    // Whole and selectable: it may be worth copying before
                    // it is removed.
                    SelectableText(reply),
                  ],
                ),
              ),
              const SizedBox(height: 10),
            ],
            Text(error, maxLines: 4, overflow: TextOverflow.ellipsis),
            if (dependents > 0)
              Text(
                '$dependents عمليات تابعة محفوظة محليًا تنتظر نجاح هذه العملية.',
              ),
            if (code != null && !explained) ...[
              const SizedBox(height: 4),
              Text(
                'رمز الخطأ: $code',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: 12),
            // Up to three buttons, which do not fit one line on a small phone.
            SizedBox(
              width: double.infinity,
              child: Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 4,
                children: [
                  if (isPlanLimit && !staff)
                    OutlinedButton.icon(
                      onPressed: () => MyPlanScreen.open(context),
                      icon: const Icon(
                        Icons.workspace_premium_outlined,
                        size: 18,
                      ),
                      label: const Text('ترقية الخطة'),
                    ),
                  if (isCustomerCreationCommand(command) &&
                      code != 'dependency_failed')
                    TextButton(
                      onPressed: () => _confirmDiscardCustomer(
                        context,
                        requestId,
                        entries:
                            (operation['customer_entry_count'] as num?)
                                ?.toInt() ??
                            0,
                      ),
                      child: const Text('حذف العميل'),
                    )
                  else if (canDiscardSyncCommand(command))
                    TextButton(
                      onPressed: () => _confirmDiscard(context, requestId),
                      child: const Text('تجاهل العملية'),
                    )
                  else if (_correctionDialogs.containsKey(command) &&
                      code != 'dependency_failed')
                    _correctionButton(
                      context,
                      requestId,
                      _correctionDialogs[command]!,
                      primary: neverAccepted,
                    )
                  else if (isFinancialSyncCommand(command) &&
                      code != 'dependency_failed')
                    TextButton(
                      onPressed: () => _confirmDiscard(
                        context,
                        requestId,
                        financial: true,
                        dependents: dependents.toInt(),
                      ),
                      child: const Text('حذف من هذا الجهاز'),
                    )
                  else if (command == customerProfileCommand &&
                      code != 'dependency_failed')
                    TextButton(
                      onPressed: () => _confirmDiscardCustomerChange(
                        context,
                        requestId,
                        isRestore: payload['p_action'] == 'restore',
                        dependents: dependents.toInt(),
                      ),
                      child: const Text('تجاهل التعديل'),
                    ),
                  if (!neverAccepted)
                    FilledButton.icon(
                      onPressed: () => onRetry(requestId),
                      icon: const Icon(AppIcons.sync),
                      label: Text(
                        code == 'dependency_failed'
                            ? 'إعادة محاولة العملية الأصلية'
                            : 'إعادة المحاولة',
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmDiscard(
    BuildContext context,
    String requestId, {
    bool financial = false,
    int dependents = 0,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          financial
              ? 'حذف القيد المرفوض من هذا الجهاز؟'
              : 'تجاهل عملية غير مالية؟',
        ),
        content: Text(
          financial
              ? 'رفض الخادم هذا القيد ولم يُسجَّل في الحساب. سيُحذف من هذا الجهاز '
                    'ويُصحَّح رصيد العميل المعروض'
                    '${dependents > 0 ? '، وتُحذف معه $dependents عمليات تابعة له' : ''}. '
                    'لا يمكن التراجع؛ إن كان القيد صحيحًا فأعد تسجيله بعد معالجة سبب الرفض.'
              : 'سيُحذف طلب المزامنة فقط. لا يغيّر هذا أي قيد مالي.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            style: financial
                ? FilledButton.styleFrom(backgroundColor: AppColors.error)
                : null,
            onPressed: () => Navigator.pop(context, true),
            child: Text(financial ? 'حذف القيد' : 'تجاهل'),
          ),
        ],
      ),
    );
    if (confirmed == true) await onDiscard(requestId);
  }

  Future<void> _confirmDiscardCustomer(
    BuildContext context,
    String requestId, {
    required int entries,
  }) async {
    final recorded = entries == 0
        ? ''
        : '، ومعه $entries من القيود المسجلة له على هذا الجهاز ولم تُرسل';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('حذف العميل المرفوض؟'),
        content: Text(
          'رفض الخادم إضافة هذا العميل. سيُحذف من هذا الجهاز$recorded. '
          'لا يمكن التراجع؛ إن كانت ديونه صحيحة فدوّنها أولًا لتسجلها من جديد.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.error),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('حذف العميل'),
          ),
        ],
      ),
    );
    if (confirmed == true) await onDiscard(requestId);
  }

  /// Refused corrections: dropping one leaves the original as it was.
  static const _correctionDialogs =
      <String, ({String action, String title, String text})>{
        amendEntryCommand: (
          action: 'حذف التعديل',
          title: 'حذف التعديل المرفوض؟',
          text:
              'رفض الخادم هذا التعديل، فبقي القيد الأصلي والرصيد كما كانا. '
              'سيُحذف التعديل من هذا الجهاز، ويمكنك تعديل القيد من جديد.',
        ),
        disputeReplyCommand: (
          action: 'حذف الرد',
          title: 'حذف الرد المرفوض؟',
          text:
              'رفض الخادم هذا الرد، فلم يصل إلى العميل. سيُحذف من هذا الجهاز، '
              'ولا يتغير بذلك أي قيد أو رصيد.',
        ),
        disputeDecisionCommand: (
          action: 'حذف القرار',
          title: 'حذف القرار المرفوض؟',
          text:
              'رفض الخادم هذا القرار، فلم يتغير القيد ولا الرصيد. سيُحذف القرار '
              'من هذا الجهاز، ويمكنك اتخاذ قرار جديد ما دام الاعتراض مفتوحًا.',
        ),
      };

  Widget _correctionButton(
    BuildContext context,
    String requestId,
    ({String action, String title, String text}) dialog, {
    required bool primary,
  }) {
    void confirm() => _confirmDiscardCorrection(context, requestId, dialog);
    return primary
        ? FilledButton(onPressed: confirm, child: Text(dialog.action))
        : TextButton(onPressed: confirm, child: Text(dialog.action));
  }

  Future<void> _confirmDiscardCorrection(
    BuildContext context,
    String requestId,
    ({String action, String title, String text}) dialog,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(dialog.title),
        content: Text(dialog.text),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(dialog.action),
          ),
        ],
      ),
    );
    if (confirmed == true) await onDiscard(requestId);
  }

  Future<void> _confirmDiscardCustomerChange(
    BuildContext context,
    String requestId, {
    required bool isRestore,
    required int dependents,
  }) async {
    // The server takes no entries for a customer it still has as archived.
    final waiting = dependents == 0
        ? ''
        : isRestore
        ? ' ولن يقبل الخادم القيود المسجلة بعد الاستعادة ما دام العميل '
              'مؤرشفًا؛ إن أردت حفظها فاستخدم «إعادة المحاولة» بدلًا من التجاهل.'
        : ' وستُرسل القيود التي كانت تنتظر هذا التعديل، '
              'ويطبَّق عليها حد الائتمان المسجل على الخادم.';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('تجاهل تعديل العميل المرفوض؟'),
        content: Text(
          isRestore
              ? 'سيبقى العميل ضمن «العملاء المؤرشفون».$waiting'
              : 'ستعود بيانات العميل كما هي على الخادم عند أول اتصال.$waiting',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('تجاهل التعديل'),
          ),
        ],
      ),
    );
    if (confirmed == true) await onDiscard(requestId);
  }

  static Map<String, dynamic> _payload(dynamic raw) {
    try {
      return jsonDecode(raw as String) as Map<String, dynamic>;
    } catch (_) {
      return const {};
    }
  }

  static String _label(String command, Map<String, dynamic> payload) =>
      switch (command) {
        'add_dispute_message' => 'رد على اعتراض مرفوض',
        'update_business_profile' => 'تحديث بيانات المؤسسة',
        customerProfileCommand => switch (payload['p_action']) {
          'archive' => 'أرشفة عميل مرفوضة',
          'restore' => 'استعادة عميل مؤرشف مرفوضة',
          _ => 'تعديل بيانات عميل مرفوض',
        },
        'create_ledger_entry' => 'قيد مالي مرفوض',
        'apply_customer_discount' => 'خصم مرفوض',
        'reverse_ledger_entry' => 'عكس قيد مرفوض',
        amendEntryCommand => 'تعديل قيد مرفوض',
        disputeDecisionCommand => switch (payload['p_resolution']) {
          'rejected' => 'رفض اعتراض لم يعتمده الخادم',
          'partially_accepted' => 'تصحيح مبلغ بعد اعتراض مرفوض',
          _ => 'قبول اعتراض لم يعتمده الخادم',
        },
        'customer_directory' ||
        'pending_directory' ||
        'add_business_customer' => 'إضافة عميل مرفوضة',
        _ => 'عملية مرفوضة ($command)',
      };
}

/// Whether the server refused the operation because of the store's plan.
bool isPlanLimitRejection(String? serverError, {String? code}) =>
    code == 'PLN01' ||
    (serverError ?? '').contains('plan_limit_reached') ||
    (serverError ?? '').contains('plan_feature_unavailable');

/// Whether the server refused a dispute reply because of the sender's role in
/// the store, or because they left it.
bool isReplyRefusedByRole(String? command, String? serverError) =>
    command == disputeReplyCommand &&
    (serverError ?? '').contains('Not authorized as merchant');

const _unexplainedRejection = 'رفض الخادم العملية';

/// The server's reason for refusing an operation, in words the merchant can
/// act on. Unknown reasons are shown as the server sent them.
String rejectionReason(String? serverError, {String? code, String? command}) {
  final text = serverError?.trim() ?? '';
  if (command == amendEntryCommand &&
      text.contains('Accounting period is closed')) {
    // An amendment keeps the entry's own date.
    return closedPeriodAmendment;
  }
  if (isPlanLimitRejection(text, code: code)) {
    return 'وصلت إلى حد خطة المتجر الحالية. بعد ترقية الخطة من «خطتي» أعد المحاولة.';
  }
  if (isReplyRefusedByRole(command, text)) {
    return 'دورك في المتجر لا يسمح بالرد على الاعتراضات، أو لم تعد عضوًا '
        'فيه. احذف الرد من هنا.';
  }
  if (text.isEmpty) return _unexplainedRejection;
  const known = {
    'Accounting period is closed':
        'تاريخ العملية يقع في فترة محاسبية مقفلة، فلا يقبلها الخادم. سجّلها من جديد بتاريخ اليوم.',
    'Currency not allowed':
        'عملة العملية غير مفعّلة في المتجر. فعّلها من «العملات» ثم سجّل العملية من جديد.',
    'Currencies with ledger entries':
        'لا يمكن إيقاف عملة عليها قيود مسجلة؛ بقيت العملات كما كانت.',
    'Business is not active': 'المتجر مغلق، فلا تُقبل عمليات جديدة عليه.',
    'business_inactive': 'المتجر مغلق، فلا تُقبل عمليات جديدة عليه.',
    'store_suspended':
        'المتجر موقوف مؤقتًا، فلا تُقبل ديون جديدة. العملية محفوظة هنا؛ أعد المحاولة بعد رفع الإيقاف.',
    'Not authorized': 'لم تعد لديك صلاحية لهذه العملية في المتجر.',
    'Owner permission required': 'هذا التعديل متاح لمالك المتجر فقط.',
    ...correctionRefusals,
  };
  for (final entry in known.entries) {
    if (text.contains(entry.key)) return entry.value;
  }
  // A server function answers with a message meant for the merchant; show it
  // rather than the exception around it.
  if (text.startsWith('FunctionException')) {
    final message = RegExp(r'message: (.+?)\}').firstMatch(text)?.group(1);
    if (message != null) return message;
  }
  return text;
}
