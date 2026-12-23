import 'package:flutter/material.dart';

import '../../../../core/finance/amount_input_formatter.dart';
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

  static double? _amount(String value) =>
      double.tryParse(value.replaceAll(',', '').trim());

  @override
  void dispose() {
    _name.dispose();
    _note.dispose();
    _limit.dispose();
    super.dispose();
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
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: const [AmountInputFormatter()],
              decoration: const InputDecoration(
                labelText: 'الحد الائتماني',
                helperText:
                    'يُطبّق على رصيد كل عملة على حدة. اتركه فارغًا إن لم ترد حدًا.',
                helperMaxLines: 3,
              ),
              validator: (value) {
                final raw = value?.trim() ?? '';
                if (raw.isEmpty) return null;
                final amount = _amount(raw);
                return amount == null || !amount.isFinite || amount < 0
                    ? 'أدخل مبلغًا صحيحًا غير سالب'
                    : null;
              },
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
