import 'package:flutter/material.dart';

import '../../../../app/theme/app_colors.dart';
import '../../../../core/finance/currency_info.dart';
import '../../data/models/business_customer_model.dart';

/// Asks before archiving [customer]. An open balance leaves the store's totals
/// with the customer, so it is named here rather than found missing later.
Future<bool> confirmArchiveCustomer(
  BuildContext context,
  BusinessCustomerModel customer, {
  required String baseCurrency,
}) async {
  final balances = customer.currencyBalances.isEmpty
      ? {baseCurrency: customer.currentBalance}
      : customer.currencyBalances;
  final open = balances.entries.where((e) => e.value != 0).toList();
  final accepted = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(open.isEmpty ? 'أرشفة العميل؟' : 'رصيد هذا العميل غير مسدد'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final balance in open)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  '${balance.value > 0 ? 'عليه' : 'له'}: '
                  '${formatMoneyAmount(balance.value.abs(), balance.key)}',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: AppColors.balanceColor(balance.value),
                  ),
                ),
              ),
            Text(
              open.isEmpty
                  ? 'سيختفي من القائمة النشطة، مع بقاء قيوده محفوظة دون حذف. '
                        'يمكنك استعادته من «العملاء المؤرشفون».'
                  : 'بعد الأرشفة لن يدخل هذا الرصيد في إجماليات الرئيسية '
                        'وأرصدة التقارير، ولن تُسجَّل له عمليات جديدة. تبقى قيوده محفوظة، '
                        'ويمكنك استعادته من «العملاء المؤرشفون».',
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          style: open.isEmpty
              ? null
              : FilledButton.styleFrom(backgroundColor: AppColors.error),
          onPressed: () => Navigator.pop(dialogContext, true),
          child: Text(open.isEmpty ? 'أرشفة' : 'أرشفة مع الرصيد'),
        ),
      ],
    ),
  );
  return accepted == true;
}
