import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/router/app_routes.dart';
import '../../../app/theme/app_colors.dart';
import '../../../core/database/app_database.dart';
import '../../../shared/widgets/offline_note.dart';
import '../../customer/data/customer_outbox.dart';
import '../../store_cash/data/store_cash_repository.dart';
import 'controllers/auth_controller.dart';

/// Explains what is lost, asks for the password again, then deletes the
/// account on the server and wipes this device's copy.
Future<void> confirmAccountDeletion(BuildContext context, WidgetRef ref) async {
  if (!await requireInternet(context) || !context.mounted) return;
  final navigator = Navigator.of(context);
  final messenger = ScaffoldMessenger.of(context);
  var unsynced = 0;
  var unsentDisputes = 0, unsentOther = 0;
  final owner = AppDatabase.instance.accountId;
  try {
    if (owner != null) {
      unsynced =
          await AppDatabase.instance.getPendingMutationsCount() +
          await AppDatabase.instance.getDeadLetterCount() +
          await StoreCashRepository.instance.unsentCount(owner);
    }
  } catch (_) {
    unsynced = 0;
  }
  // Customers who never linked an account keep no copy of their balance:
  // once the store closes, the merchant's ledger is the only record.
  var unlinkedWithBalance = 0;
  try {
    if (owner != null) {
      final db = await AppDatabase.instance.database;
      final rows = await db.rawQuery(
        '''SELECT COUNT(DISTINCT c.id) AS n
             FROM local_business_customers c
             JOIN local_businesses b ON b.id = c.business_id
            WHERE b.owner_user_id = ? AND c.link_status <> 'linked'
              AND COALESCE(c.is_archived, 0) = 0
              AND (c.current_balance_minor <> 0 OR EXISTS (
                SELECT 1 FROM local_customer_currency_balances x
                 WHERE x.business_customer_id = c.id
                   AND COALESCE(x.current_balance, 0) <> 0))''',
        [owner],
      );
      unlinkedWithBalance = (rows.first['n'] as num?)?.toInt() ?? 0;
    }
  } catch (_) {
    unlinkedWithBalance = 0;
  }
  // Customer requests waiting on this device never reached the store.
  try {
    if (owner != null) {
      for (final action in await CustomerOutbox().list(owner)) {
        String? kind;
        try {
          kind =
              (jsonDecode(action['payload'] as String) as Map)['kind']
                  as String?;
        } catch (_) {}
        if (kind == 'dispute' || kind == 'dispute_reply') {
          unsentDisputes++;
        } else {
          unsentOther++;
        }
      }
    }
  } catch (_) {
    // No customer workspace on this device.
  }
  if (!context.mounted) return;
  final deleted = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _DeleteAccountDialog(
      unsyncedCount: unsynced,
      unsentDisputes: unsentDisputes,
      unsentCustomerActions: unsentOther,
      unlinkedCustomersWithBalance: unlinkedWithBalance,
      delete: ref.read(authControllerProvider.notifier).deleteAccount,
    ),
  );
  if (deleted != true || !navigator.mounted) return;
  navigator.pushNamedAndRemoveUntil(AppRoutes.login, (_) => false);
  if (messenger.mounted) {
    messenger.showSnackBar(
      const SnackBar(content: Text('تم حذف حسابك وبياناته من هذا الجهاز.')),
    );
  }
}

class _DeleteAccountDialog extends StatefulWidget {
  const _DeleteAccountDialog({
    required this.unsyncedCount,
    required this.delete,
    this.unsentDisputes = 0,
    this.unsentCustomerActions = 0,
    this.unlinkedCustomersWithBalance = 0,
  });

  final int unsyncedCount;
  final int unsentDisputes;
  final int unsentCustomerActions;
  final int unlinkedCustomersWithBalance;
  final Future<AccountDeletionResult> Function(String password) delete;

  @override
  State<_DeleteAccountDialog> createState() => _DeleteAccountDialogState();
}

class _DeleteAccountDialogState extends State<_DeleteAccountDialog> {
  final _password = TextEditingController();
  bool _busy = false;
  bool _obscure = true;
  String? _error, _hint;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_password.text.isEmpty) {
      setState(() => _error = 'أدخل كلمة المرور لتأكيد الحذف.');
      return;
    }
    setState(() {
      _busy = true;
      _error = _hint = null;
    });
    final result = await widget.delete(_password.text);
    if (!mounted) return;
    if (result == AccountDeletionResult.deleted) {
      Navigator.pop(context, true);
      return;
    }
    if (result == AccountDeletionResult.offline) {
      setState(() {
        _busy = false;
        _hint = 'لم يصل رد الخادم. تحقق من الإنترنت ثم أعد المحاولة.';
      });
      return;
    }
    setState(() {
      _busy = false;
      _error = switch (result) {
        AccountDeletionResult.wrongPassword => 'كلمة المرور غير صحيحة.',
        AccountDeletionResult.openCustomerAccounts =>
          'لا يمكن حذف الحساب ومتجرك فيه عملاء لهم أرصدة أو اعتراضات مفتوحة. سوِّ أرصدتهم وأغلق الاعتراضات أولًا؛ لم يُحذف شيء.',
        AccountDeletionResult.passwordNotAvailable =>
          'لا توجد كلمة مرور لهذا الحساب. عيّن كلمة مرور من «نسيت كلمة المرور» ثم أعد المحاولة.',
        AccountDeletionResult.rateLimited =>
          'محاولات كثيرة. حاول مجددًا بعد ساعة.',
        AccountDeletionResult.sessionRequired =>
          'سجّل الدخول من جديد ثم أعد المحاولة.',
        _ => 'تعذر حذف الحساب الآن. لم يُحذف شيء؛ حاول مجددًا.',
      };
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('حذف الحساب نهائيًا'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'لا يمكن التراجع عن هذا الإجراء. عند الحذف:\n'
              '• يُحذف اسمك ورقم هاتفك وأجهزتك وإشعاراتك.\n'
              '• يُغلق متجرك إن كنت مالكه، ولن يراه عملاؤك بعد ذلك.\n'
              '• يُلغى ربطك بالمتاجر التي تتعامل معها، وتبقى سجلاتها المالية لديها.\n'
              '• تُمحى بيانات الحساب من هذا الجهاز.',
            ),
            if (widget.unsyncedCount > 0) ...[
              const SizedBox(height: 12),
              Text(
                'لديك ${widget.unsyncedCount} عملية لم تُرفع بعد وستُفقد نهائيًا.',
                style: const TextStyle(
                  color: AppColors.error,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
            if (widget.unlinkedCustomersWithBalance > 0) ...[
              const SizedBox(height: 12),
              Text(
                'لديك ${widget.unlinkedCustomersWithBalance} عميل غير مرتبط '
                'بالتطبيق وعليه رصيد. هؤلاء لا يحتفظون بنسخة من حسابهم، '
                'فستفقد سجل ديونهم نهائيًا. صدّر كشوفهم من «التقارير» قبل الحذف.',
                style: const TextStyle(
                  color: AppColors.error,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
            if (widget.unsentDisputes + widget.unsentCustomerActions > 0) ...[
              const SizedBox(height: 12),
              Text(
                [
                      if (widget.unsentDisputes > 0)
                        '${widget.unsentDisputes} اعتراض أو رد لم يصل إلى المتجر بعد',
                      if (widget.unsentCustomerActions > 0)
                        '${widget.unsentCustomerActions} تأكيد أو رد على طلب ربط لم يُرسل بعد',
                    ].join('، و') +
                    '؛ لن يُرسل شيء منها بعد الحذف.',
                style: const TextStyle(
                  color: AppColors.error,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
            const SizedBox(height: 16),
            TextField(
              controller: _password,
              obscureText: _obscure,
              enabled: !_busy,
              autofillHints: const [AutofillHints.password],
              onSubmitted: (_) => _busy ? null : _submit(),
              decoration: InputDecoration(
                labelText: 'كلمة المرور',
                errorText: _error,
                helperText: _hint,
                helperMaxLines: 3,
                errorMaxLines: 3,
                suffixIcon: IconButton(
                  tooltip: _obscure ? 'إظهار' : 'إخفاء',
                  icon: Icon(
                    _obscure
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                  onPressed: () => setState(() => _obscure = !_obscure),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context, false),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: AppColors.error),
          onPressed: _busy ? null : _submit,
          child: _busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('حذف حسابي'),
        ),
      ],
    );
  }
}
