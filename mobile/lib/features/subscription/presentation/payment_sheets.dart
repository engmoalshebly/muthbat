import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_decorations.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/finance/amount_input_formatter.dart';
import '../../../core/finance/money.dart';
import '../../../core/services/cloud_error_text.dart';
import '../../../shared/widgets/offline_note.dart';
import '../data/subscription_repository.dart';

/// Asks for an activation code and redeems it. Pops with the result on
/// success, so the caller can refresh the plan.
class RedeemCodeSheet extends StatefulWidget {
  const RedeemCodeSheet({super.key, required this.repository});
  final SubscriptionRepository repository;

  static Future<RedeemResult?> open(
    BuildContext context,
    SubscriptionRepository repository,
  ) => showModalBottomSheet<RedeemResult>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => RedeemCodeSheet(repository: repository),
  );

  @override
  State<RedeemCodeSheet> createState() => _RedeemCodeSheetState();
}

class _RedeemCodeSheetState extends State<RedeemCodeSheet> {
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final raw = _code.text.replaceAll(RegExp('[^A-Za-z0-9]'), '');
    if (raw.length != 15) {
      setState(
        () => _error = 'الكود 12 حرفًا ورقمًا بعد MTB، مثل MTB-ABCD-EFGH-JKMN.',
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await widget.repository.redeemCode(_code.text);
      if (!mounted) return;
      if (result.ok) {
        Navigator.of(context).pop(result);
      } else {
        setState(() => _error = result.errorText);
      }
    } catch (e) {
      if (mounted && isWaitingForConnection(e)) {
        showConnectionWait(context, e);
      } else if (mounted) {
        setState(() => _error = SubscriptionRepository.errorText(e));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(
      20,
      4,
      20,
      20 + MediaQuery.viewInsetsOf(context).bottom,
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'تفعيل بكود',
          style: AppTypography.titleMedium(color: AppColors.textPrimary),
        ),
        const SizedBox(height: 6),
        Text(
          'اكتب الكود الموجود على البطاقة التي اشتريتها من أحد وكلاء مُثبَت.',
          style: AppTypography.bodySmall(color: AppColors.textSecondary),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _code,
          autofocus: true,
          textDirection: TextDirection.ltr,
          textCapitalization: TextCapitalization.characters,
          decoration: InputDecoration(
            labelText: 'كود التفعيل',
            hintText: 'MTB-XXXX-XXXX-XXXX',
            errorText: _error,
            errorMaxLines: 3,
          ),
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: Text(_busy ? 'جارٍ التحقق…' : 'تفعيل'),
        ),
      ],
    ),
  );
}

/// Shows where to transfer, then records the transfer reference for the
/// team to check. Pops with true once the request is sent.
class PayByWalletSheet extends StatefulWidget {
  const PayByWalletSheet({
    super.key,
    required this.repository,
    required this.plans,
    required this.methods,
    this.initialPlan,
    this.initialPeriod,
  });
  final SubscriptionRepository repository;
  final List<PlanOption> plans;
  final List<PaymentMethod> methods;

  /// Preselected from the plan the owner tapped.
  final String? initialPlan, initialPeriod;

  static Future<bool?> open(
    BuildContext context, {
    required SubscriptionRepository repository,
    required List<PlanOption> plans,
    required List<PaymentMethod> methods,
    String? initialPlan,
    String? initialPeriod,
  }) => showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => PayByWalletSheet(
      repository: repository,
      plans: plans,
      methods: methods,
      initialPlan: initialPlan,
      initialPeriod: initialPeriod,
    ),
  );

  @override
  State<PayByWalletSheet> createState() => _PayByWalletSheetState();
}

class _PayByWalletSheetState extends State<PayByWalletSheet> {
  // One id per sheet: a retry after a lost reply returns the same request.
  final _requestId = const Uuid().v4();
  final _amount = TextEditingController();
  final _reference = TextEditingController();
  final _note = TextEditingController();
  late PlanOption _plan = widget.plans.firstWhere(
    (p) => p.code == widget.initialPlan,
    orElse: () => widget.plans.first,
  );
  late String _period =
      widget.initialPeriod != null &&
          _plan.usdFor(widget.initialPeriod!) != null
      ? widget.initialPeriod!
      : 'month';
  late PaymentMethod _method = widget.methods.first;
  String _currency = 'YER';
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _amount.dispose();
    _reference.dispose();
    _note.dispose();
    super.dispose();
  }

  List<String> get _periods => [
    for (final p in const ['month', 'quarter', 'year'])
      if (_plan.usdFor(p) != null) p,
  ];

  Future<void> _submit() async {
    if (_busy) return;
    final amount = Money.tryParse(_amount.text)?.toDouble();
    if (amount == null || amount <= 0) {
      setState(() => _error = 'اكتب المبلغ الذي حوّلته.');
      return;
    }
    if (_reference.text.trim().length < 3) {
      setState(() => _error = 'اكتب رقم العملية كما ظهر في رسالة المحفظة.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.repository.submitPayment(
        planCode: _plan.code,
        billingPeriod: _period,
        methodCode: _method.code,
        amount: amount,
        currencyCode: _currency,
        transferReference: _reference.text,
        clientRequestId: _requestId,
        note: _note.text,
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted && isWaitingForConnection(e)) {
        showConnectionWait(context, e);
      } else if (mounted) {
        setState(() => _error = SubscriptionRepository.errorText(e));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _usd(double v) =>
      v == v.roundToDouble() ? '${v.toInt()}\$' : '${v.toStringAsFixed(2)}\$';

  @override
  Widget build(BuildContext context) {
    final price = _plan.usdFor(_period);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        4,
        20,
        20 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'الدفع عبر محفظة',
              style: AppTypography.titleMedium(color: AppColors.textPrimary),
            ),
            const SizedBox(height: 12),
            _label('الخطة'),
            Wrap(
              spacing: 8,
              children: [
                for (final plan in widget.plans)
                  ChoiceChip(
                    label: Text(plan.nameAr),
                    selected: plan.code == _plan.code,
                    onSelected: (_) => setState(() {
                      _plan = plan;
                      if (!_periods.contains(_period)) _period = _periods.first;
                    }),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            _label('المدة'),
            Wrap(
              spacing: 8,
              children: [
                for (final p in _periods)
                  ChoiceChip(
                    label: Text(
                      '${periodLabel(p)} • ${_usd(_plan.usdFor(p)!)}',
                    ),
                    selected: p == _period,
                    onSelected: (_) => setState(() => _period = p),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            _label('المحفظة'),
            Wrap(
              spacing: 8,
              children: [
                for (final m in widget.methods)
                  ChoiceChip(
                    label: Text(m.nameAr),
                    selected: m.code == _method.code,
                    onSelected: (_) => setState(() => _method = m),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            _DestinationCard(
              method: _method,
              amountHint: price == null
                  ? null
                  : 'حوّل ما يعادل ${_usd(price)} بسعر الصرف اليوم.',
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _amount,
                    inputFormatters: const [AmountInputFormatter()],
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'المبلغ المحوّل',
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                DropdownButton<String>(
                  value: _currency,
                  items: const [
                    DropdownMenuItem(value: 'YER', child: Text('ريال يمني')),
                    DropdownMenuItem(value: 'SAR', child: Text('ريال سعودي')),
                    DropdownMenuItem(value: 'USD', child: Text('دولار')),
                  ],
                  onChanged: (v) => setState(() => _currency = v ?? 'YER'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _reference,
              textDirection: TextDirection.ltr,
              decoration: const InputDecoration(
                labelText: 'رقم العملية',
                helperText: 'يظهر في رسالة التأكيد من المحفظة بعد التحويل.',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _note,
              maxLength: 300,
              decoration: const InputDecoration(labelText: 'ملاحظة (اختياري)'),
            ),
            if (_error != null) ...[
              const SizedBox(height: 6),
              Text(
                _error!,
                style: AppTypography.bodySmall(color: AppColors.error),
              ),
            ],
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _busy ? null : _submit,
              child: Text(_busy ? 'جارٍ الإرسال…' : 'أرسل للتحقق'),
            ),
            const SizedBox(height: 6),
            Text(
              'يفعّل الفريق اشتراكك بعد التأكد من وصول المبلغ، وستجد حالة الطلب في «خطتي».',
              style: AppTypography.caption(color: AppColors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(
      text,
      style: AppTypography.bodySmall(color: AppColors.textSecondary),
    ),
  );
}

class _DestinationCard extends StatelessWidget {
  const _DestinationCard({required this.method, this.amountHint});
  final PaymentMethod method;
  final String? amountHint;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: AppColors.primaryContainer,
      borderRadius: AppDecorations.roundedMedium,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'حوّل إلى: ${method.accountName}',
          style: AppTypography.bodySmall(color: AppColors.textPrimary),
        ),
        Row(
          children: [
            Expanded(
              child: Text(
                method.accountNumber,
                textDirection: TextDirection.ltr,
                textAlign: TextAlign.start,
                style: AppTypography.titleMedium(color: AppColors.primary),
              ),
            ),
            IconButton(
              tooltip: 'نسخ الرقم',
              icon: const Icon(Icons.copy_rounded),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: method.accountNumber));
                ScaffoldMessenger.maybeOf(
                  context,
                )?.showSnackBar(const SnackBar(content: Text('تم نسخ الرقم')));
              },
            ),
          ],
        ),
        if (amountHint != null)
          Text(
            amountHint!,
            style: AppTypography.caption(color: AppColors.textSecondary),
          ),
        if ((method.instructions ?? '').trim().isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            method.instructions!,
            style: AppTypography.caption(color: AppColors.textSecondary),
          ),
        ],
      ],
    ),
  );
}
