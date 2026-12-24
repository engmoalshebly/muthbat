import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/router/app_routes.dart';
import '../../../core/database/app_database.dart';
import '../../customer/data/customer_outbox.dart';
import '../../store_cash/data/store_cash_repository.dart';
import 'controllers/auth_controller.dart';

Future<void> confirmAccountSignOut(BuildContext context, WidgetRef ref) async {
  final navigator = Navigator.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final unsent = await _unsentOperations();
  if (!context.mounted) return;
  final confirm = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('تسجيل الخروج من هذا الجهاز'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (unsent > 0) ...[
            Text(
              unsent == 1
                  ? 'لديك عملية واحدة لم تُرفع إلى الخادم بعد.'
                  : 'لديك $unsent عمليات لم تُرفع إلى الخادم بعد.',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            const Text(
              'لن تصل إلى المتجر أو العملاء حتى تعود إلى هذا الحساب على هذا '
              'الجهاز. الأفضل أن تتصل بالإنترنت وتنتظر رفعها قبل الخروج.',
            ),
            const SizedBox(height: 12),
          ],
          const Text(
            'ستبقى بيانات هذا الحساب والعمليات غير المزامنة محفوظة على الجهاز. '
            'تستأنف المزامنة بعد الدخول إلى الحساب نفسه بجلسة صالحة؛ وقد تحتاج العمليات المرفوضة إلى مراجعة. '
            'لن تُحذف بيانات الجهاز ولن تُسجّل الأجهزة الأخرى خروجًا.',
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('تسجيل الخروج'),
        ),
      ],
    ),
  );
  if (confirm != true || !context.mounted) return;
  final controller = ref.read(authControllerProvider.notifier);
  final result = await controller.signOut();
  // The guard can dispose the original account screen during sign-out.
  if (!navigator.mounted) return;
  if (result.signedOut) {
    navigator.pushNamedAndRemoveUntil(AppRoutes.login, (_) => false);
    if (messenger.mounted) {
      final count = result.preservedPendingCount;
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            count != null && count > 0
                ? 'تم الخروج. احتُفظ بـ $count عملية لهذا الحساب على الجهاز.'
                : 'تم الخروج من هذا الجهاز. بيانات الحساب المحلية محفوظة.',
          ),
        ),
      );
    }
  } else if (messenger.mounted) {
    messenger.showSnackBar(
      const SnackBar(
        content: Text('تعذر إكمال الخروج. بياناتك محفوظة؛ حاول مجددًا.'),
      ),
    );
  }
}

/// Operations of this account still waiting on this device: merchant queue
/// rows (refused ones included) and customer requests.
Future<int> _unsentOperations() async {
  final owner = AppDatabase.instance.accountId;
  if (owner == null) return 0;
  var count = 0;
  try {
    count =
        await AppDatabase.instance.getPendingMutationsCount() +
        await AppDatabase.instance.getDeadLetterCount();
  } catch (_) {}
  try {
    count += (await CustomerOutbox().list(owner)).length;
  } catch (_) {}
  try {
    count += await StoreCashRepository.instance.unsentCount(owner);
  } catch (_) {}
  return count;
}
