import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/router/app_routes.dart';
import '../../../app/theme/app_colors.dart';
import '../../../core/database/app_database.dart';
import 'controllers/auth_controller.dart';

/// Explains what is lost, asks for the password again, then deletes the
/// account on the server and wipes this device's copy.
Future<void> confirmAccountDeletion(BuildContext context, WidgetRef ref) async {
  final navigator = Navigator.of(context);
  final messenger = ScaffoldMessenger.of(context);
  var unsynced = 0;
  try {
    if (AppDatabase.instance.accountId != null) {
      unsynced =
          await AppDatabase.instance.getPendingMutationsCount() +
          await AppDatabase.instance.getDeadLetterCount();
    }
  } catch (_) {
    unsynced = 0;
  }
  if (!context.mounted) return;
  final deleted = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _DeleteAccountDialog(
      unsyncedCount: unsynced,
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
  });

  final int unsyncedCount;
  final Future<AccountDeletionResult> Function(String password) delete;

  @override
  State<_DeleteAccountDialog> createState() => _DeleteAccountDialogState();
}

class _DeleteAccountDialogState extends State<_DeleteAccountDialog> {
  final _password = TextEditingController();
  bool _busy = false;
  bool _obscure = true;
  String? _error;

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
      _error = null;
    });
    final result = await widget.delete(_password.text);
    if (!mounted) return;
    if (result == AccountDeletionResult.deleted) {
      Navigator.pop(context, true);
      return;
    }
    setState(() {
      _busy = false;
      _error = switch (result) {
        AccountDeletionResult.wrongPassword => 'كلمة المرور غير صحيحة.',
        AccountDeletionResult.rateLimited =>
          'محاولات كثيرة. حاول مجددًا بعد ساعة.',
        AccountDeletionResult.sessionRequired =>
          'سجّل الدخول من جديد ثم أعد المحاولة.',
        AccountDeletionResult.offline =>
          'يتطلب حذف الحساب اتصالًا بالإنترنت. لم يُحذف شيء.',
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
