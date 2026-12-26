import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../../core/finance/amount_input_formatter.dart';
import '../../../../core/finance/money.dart';
import '../../../../core/finance/currency_info.dart';
import '../../../auth/presentation/validators/auth_validators.dart';
import '../../data/models/business_customer_model.dart';

/// The customer's details as the owner left them. A null [creditLimit] means
/// no limit.
typedef CustomerEdit = ({String name, String note, double? creditLimit});

class EditCustomerDialog extends StatefulWidget {
  const EditCustomerDialog({super.key, required this.customer});

  final BusinessCustomerModel customer;

  static Future<CustomerEdit?> open(
    BuildContext context,
    BusinessCustomerModel customer,
  ) => showDialog<CustomerEdit>(
    context: context,
    builder: (_) => EditCustomerDialog(customer: customer),
  );

  @override
  State<EditCustomerDialog> createState() => _EditCustomerDialogState();
}

class _EditCustomerDialogState extends State<EditCustomerDialog> {
  final _formKey = GlobalKey<FormState>();
  late final _name = TextEditingController(
    text: widget.customer.localDisplayName,
  );
  late final _note = TextEditingController(
    text: widget.customer.localNote ?? '',
  );
  late final _limit = TextEditingController(
    text: _plain(widget.customer.creditLimit),
  );

  static String _plain(double? value) => value == null
      ? ''
      : value == value.roundToDouble()
      ? value.toStringAsFixed(0)
      : '$value';

  static double? _amount(String value) => Money.tryParse(value)?.toDouble();

  @override
  void dispose() {
    _name.dispose();
    _note.dispose();
    _limit.dispose();
    super.dispose();
  }

  /// What the customer owes, most first, such as "4,500 ر.ي".
  late final _owed =
      widget.customer.currencyBalances.entries
          .where((entry) => entry.value > 0)
          .toList()
        ..sort((a, b) => b.value.compareTo(a.value));

  String _owedText(MapEntry<String, double> entry) =>
      '${NumberFormat('#,##0.##', 'en').format(entry.value)} '
      '${CurrencyCatalog.forCode(entry.key).symbol}';

  /// The limit is the most the customer may owe in all, not an amount added
  /// to what they owe. A lower one is allowed, and stops new debts.
  String? get _belowBalance {
    final limit = _amount(_limit.text);
    if (limit == null) return null;
    final over = _owed.where((entry) => entry.value >= limit);
    if (over.isEmpty) return null;
    return 'على العميل الآن ${over.map(_owedText).join(' و')}. '
        'بهذا الحد لن يُقبل عليه دين جديد حتى يسدد.';
  }

  void _save() {
    if (!_formKey.currentState!.validate()) return;
    Navigator.pop<CustomerEdit>(context, (
      name: _name.text.trim(),
      note: _note.text.trim(),
      creditLimit: _amount(_limit.text),
    ));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('تحرير بيانات العميل'),
    content: SingleChildScrollView(
      child: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              controller: _name,
              decoration: const InputDecoration(labelText: 'الاسم'),
              validator: (value) => AuthValidators.nameError(value ?? ''),
            ),
            TextFormField(
              controller: _limit,
              onChanged: (_) => setState(() {}),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: const [AmountInputFormatter()],
              decoration: const InputDecoration(
                labelText: 'الحد الائتماني',
                helperText:
                    'أقصى مبلغ إجمالي يمكن أن يكون على العميل في كل عملة. '
                    'اتركه فارغًا إن لم ترد حدًا.',
                helperMaxLines: 3,
              ),
              validator: (value) {
                final raw = value?.trim() ?? '';
                if (raw.isEmpty) return null;
                final amount = _amount(raw);
                return amount == null || amount < 0
                    ? 'أدخل مبلغًا صحيحًا غير سالب'
                    : null;
              },
            ),
            if (_belowBalance case final warning?)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    warning,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            TextFormField(
              controller: _note,
              maxLines: 3,
              decoration: const InputDecoration(labelText: 'ملاحظة داخلية'),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('إلغاء'),
      ),
      FilledButton(onPressed: _save, child: const Text('حفظ')),
    ],
  );
}
