import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/core/finance/currency_info.dart';
import 'package:muthbat/app/theme/app_scale.dart';
import '../../app/theme/app_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';
import '../../app/theme/app_colors.dart';
import 'local_ledger_store.dart';
import 'local_customer_screen.dart';
import 'package:muthbat/core/finance/amount_input_formatter.dart';
import 'package:muthbat/core/finance/money.dart';
import '../../app/theme/app_typography.dart';
import '../../shared/widgets/form_sheet_components.dart';
import '../../shared/widgets/home_components.dart';

class LocalEntryScreen extends StatefulWidget {
  const LocalEntryScreen({
    super.key,
    required this.store,
    required this.document,
    this.customerId,
    this.initialType = 'debt',
  });
  final LocalLedgerStore store;
  final JsonMap document;
  final String? customerId;
  final String initialType;
  @override
  State<LocalEntryScreen> createState() => _LocalEntryScreenState();
}

class _LocalEntryScreenState extends State<LocalEntryScreen> {
  late List customers = List.of(widget.document['customers'] as List);
  late final customerSearch = TextEditingController(
    text:
        customers
            .where((c) => c['id'] == widget.customerId)
            .firstOrNull?['name'] ??
        '',
  );
  String customerQuery = '';
  final customerFocus = FocusNode();
  final amount = TextEditingController();
  final notes = TextEditingController();
  late String type = widget.initialType;
  late String? customer = widget.customerId;
  bool saving = false;
  String? error;
  final requestId = const Uuid().v4();
  DateTime occurredAt = DateTime.now();
  String category = 'عام';
  late String currency = widget.document['currency'].toString();

  /// The amount typed so far, in minor units, or null while it is not valid.
  int? get typedMinor {
    final money = Money.tryParse(LocalLedgerStore.normalizeDigits(amount.text));
    return money == null || money.minorUnits <= 0 ? null : money.minorUnits;
  }

  /// The selected customer's balance in the chosen currency.
  int get currentBalance => customer == null
      ? 0
      : LocalLedgerStore.balance(
          widget.document,
          customer!,
          currency: currency,
        );

  Future<void> addCustomer() async {
    if (saving) return;
    final id = await LocalCustomerScreen.open(context, widget.store);
    if (!mounted || id == null) return;
    final document = await widget.store.current();
    if (!mounted || document == null) return;
    setState(() {
      customers = List.of(document['customers'] as List);
      customer = id;
      customerSearch.text = customers.firstWhere((c) => c['id'] == id)['name'];
      customerQuery = '';
    });
  }

  @override
  void dispose() {
    amount.dispose();
    customerFocus.dispose();
    customerSearch.dispose();
    notes.dispose();
    super.dispose();
  }

  Future<void> save() async {
    if (saving) return;
    if (customer == null) {
      setState(() => error = 'اختر العميل أولًا أو أضفه من شاشة إضافة عميل.');
      return;
    }
    if (LocalLedgerStore.descriptionError(notes.text) != null) {
      setState(() => error = LocalLedgerStore.descriptionError(notes.text));
      return;
    }
    setState(() {
      saving = true;
      error = null;
    });
    try {
      final id = await widget.store.record(
        requestId: requestId,
        customerId: customer,
        type: type,
        amount: amount.text,
        description: notes.text.trim(),
        occurredAt: occurredAt,
        category: category,
        currency: currency,
      );
      if (mounted) Navigator.pop(context, id);
    } catch (e) {
      if (mounted) {
        setState(() {
          error = e is FormatException
              ? e.message
              : e is StateError
              ? e.message.toString()
              : 'تعذر الحفظ. بيانات النموذج محفوظة؛ أعد المحاولة.';
          saving = false;
        });
      }
    }
  }

  String _money(int minor) => LocalLedgerStore.display(minor, currency);

  static const _categories = [
    'عام',
    'مشتريات',
    'إيجار',
    'قرض',
    'خدمات',
    'أخرى',
  ];

  Color get _accent => AppColors.transactionColor(type);

  Widget _card({required Widget child}) => Container(
    padding: const EdgeInsets.all(AppSpace.md),
    decoration: BoxDecoration(
      color: AppColors.white,
      borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
      border: Border.all(color: AppColors.borderLight),
    ),
    child: child,
  );

  Widget _fieldLabel(String text) =>
      Text(text, style: AppTypography.caption(color: AppColors.textSecondary));

  InputDecoration _compactDecoration({
    String? label,
    String? hint,
    IconData? icon,
  }) => InputDecoration(
    isDense: true,
    labelText: label,
    hintText: hint,
    prefixIcon: icon == null ? null : Icon(icon, size: 19),
    prefixIconConstraints: const BoxConstraints(minWidth: 38, minHeight: 36),
    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
  );

  /// Who the operation is for, with their balance in every currency.
  Widget _customerCard() {
    final c = customers.firstWhere((c) => c['id'] == customer);
    final name = c['name'].toString().trim();
    final balances = LocalLedgerStore.balances(widget.document, customer!);
    final parts = [
      for (final b in balances.entries)
        '${b.value > 0 ? 'عليه' : 'له'} ${LocalLedgerStore.display(b.value.abs(), b.key)}',
    ];
    return _card(
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppColors.primaryContainer,
              borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
            ),
            child: Text(
              name.isEmpty ? 'ع' : name.characters.first,
              style: AppTypography.titleMedium(color: AppColors.primaryDark),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.bodyMedium(
                    color: AppColors.textPrimary,
                  ).copyWith(fontWeight: FontWeight.w500),
                ),
                const SizedBox(height: 3),
                Text(
                  parts.isEmpty
                      ? 'الحساب خالص'
                      : 'الرصيد الحالي: ${parts.join(' • ')}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.caption(
                    color: parts.isEmpty
                        ? AppColors.textMuted
                        : balances.length == 1
                        ? AppColors.balanceColor(balances.values.first)
                        : AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          if (widget.customerId == null)
            TextButton(
              onPressed: saving
                  ? null
                  : () {
                      setState(() {
                        customer = null;
                        customerSearch.clear();
                        customerQuery = '';
                      });
                      customerFocus.requestFocus();
                    },
              child: const Text('تغيير'),
            ),
        ],
      ),
    );
  }

  /// Search for an existing customer, or add a new one.
  Widget _customerPicker() => _card(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: _fieldLabel('العميل')),
            TextButton.icon(
              onPressed: saving ? null : addCustomer,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              icon: const Icon(Icons.person_add_alt_1_rounded, size: 17),
              label: const Text('عميل جديد'),
            ),
          ],
        ),
        LayoutBuilder(
          builder: (context, constraints) => RawAutocomplete<Map>(
            textEditingController: customerSearch,
            focusNode: customerFocus,
            displayStringForOption: (c) => c['name'].toString(),
            optionsBuilder: (value) {
              if (saving || value.text.trim().isEmpty) {
                return const Iterable<Map>.empty();
              }
              return customers
                  .where((c) => LocalLedgerStore.matchesCustomer(c, value.text))
                  .cast<Map>();
            },
            onSelected: (c) {
              setState(() {
                customer = c['id'];
                customerQuery = '';
                error = null;
              });
              customerFocus.unfocus();
            },
            fieldViewBuilder: (context, controller, focus, submit) => TextField(
              controller: controller,
              focusNode: focus,
              enabled: !saving,
              onSubmitted: (_) => submit(),
              onChanged: (value) => setState(() {
                customerQuery = value;
                customer = null;
                error = null;
              }),
              decoration: _compactDecoration(
                label: 'اسم العميل أو رقم الهاتف',
                icon: AppIcons.search,
              ),
            ),
            optionsViewBuilder: (context, select, options) {
              final matches = options.toList();
              return Align(
                alignment: AlignmentDirectional.topStart,
                child: Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Material(
                    elevation: 6,
                    color: AppColors.surfaceLight,
                    borderRadius: BorderRadius.circular(
                      AppDecorations.radiusMedium,
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: SizedBox(
                      width: constraints.maxWidth,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 220),
                        child: ListView.builder(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          shrinkWrap: true,
                          itemCount: matches.length,
                          itemBuilder: (context, index) {
                            final c = matches[index];
                            final highlighted =
                                AutocompleteHighlightedOption.of(context) ==
                                index;
                            return ListTile(
                              dense: true,
                              selected: highlighted,
                              selectedTileColor: AppColors.primaryContainer,
                              leading: const Icon(
                                AppIcons.singleCustomer,
                                size: 18,
                              ),
                              title: Text(
                                c['name'].toString(),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: c['phone'] == null
                                  ? null
                                  : Text(
                                      c['phone'].toString(),
                                      textDirection: TextDirection.ltr,
                                    ),
                              onTap: () => select(c),
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        if (customers.isEmpty) ...[
          const SizedBox(height: 6),
          Text(
            'لا يوجد عملاء بعد. أضف عميلًا جديدًا للبدء.',
            style: AppTypography.caption(),
          ),
        ],
      ],
    ),
  );

  Widget _typeSwitcher() => SegmentedPills<String>(
    options: const [('debt', 'دين'), ('payment', 'دفعة'), ('discount', 'خصم')],
    selected: type,
    enabled: !saving,
    selectedColor: _accent,
    onSelected: (value) => setState(() {
      type = value;
      error = null;
    }),
  );

  /// The currency sits beside the amount; a tap lists the others.
  Widget _currencySelector() {
    final info = CurrencyCatalog.forCode(currency);
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.primaryContainer,
        borderRadius: BorderRadius.circular(AppDecorations.radiusPill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            info.name,
            style: AppTypography.caption(
              color: AppColors.primaryDark,
            ).copyWith(fontWeight: FontWeight.w500),
          ),
          const SizedBox(width: 2),
          const Icon(
            Icons.expand_more_rounded,
            size: 16,
            color: AppColors.primaryDark,
          ),
        ],
      ),
    );
    return PopupMenuButton<String>(
      key: const Key('local-entry-currency'),
      tooltip: 'تغيير العملة',
      enabled: !saving,
      initialValue: currency,
      onSelected: (value) => setState(() {
        currency = value;
        error = null;
      }),
      itemBuilder: (_) => [
        for (final code in LocalLedgerStore.supportedCurrencies)
          PopupMenuItem(
            value: code,
            child: Text(
              '${CurrencyCatalog.forCode(code).name} (${CurrencyCatalog.forCode(code).symbol})',
            ),
          ),
      ],
      child: chip,
    );
  }

  Widget _amountInput() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          Expanded(child: _fieldLabel('المبلغ')),
          _currencySelector(),
        ],
      ),
      TextField(
        key: const Key('local-entry-amount'),
        controller: amount,
        enabled: !saving,
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.right,
        inputFormatters: const [AmountInputFormatter()],
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        onChanged: (_) => setState(() => error = null),
        style: AppTypography.financialAmount(color: AppColors.textPrimary),
        decoration: InputDecoration(
          isDense: true,
          hintText: '0',
          hintStyle: AppTypography.financialAmount(color: AppColors.textMuted),
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          disabledBorder: InputBorder.none,
          filled: false,
          contentPadding: const EdgeInsets.symmetric(vertical: 6),
          suffixText: CurrencyCatalog.forCode(currency).symbol,
          suffixStyle: AppTypography.titleMedium(color: AppColors.textMuted),
        ),
      ),
      const Divider(height: 1),
    ],
  );

  /// What the balance becomes once this operation is saved.
  Widget _balancePreview() {
    final minor = typedMinor;
    final before = currentBalance;
    final after = minor == null
        ? null
        : before + (type == 'debt' ? minor : -minor);
    String describe(int balance) => balance == 0
        ? 'خالص'
        : balance > 0
        ? 'عليه ${_money(balance)}'
        : 'له ${_money(-balance)}';
    Widget row(
      String label,
      String value, {
      bool strong = false,
      Color? color,
    }) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(child: Text(label, style: AppTypography.caption())),
          Text(
            value,
            style: AppTypography.bodySmall(
              color: color ?? AppColors.textPrimary,
            ).copyWith(fontWeight: strong ? FontWeight.w700 : FontWeight.w500),
          ),
        ],
      ),
    );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.backgroundLight,
        borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
      ),
      child: Column(
        children: [
          row(
            'الرصيد الحالي بهذه العملة',
            describe(before),
            color: AppColors.balanceColor(before),
          ),
          if (type == 'discount')
            row(
              'أقصى خصم ممكن',
              before > 0 ? _money(before) : 'لا يوجد دين بهذه العملة',
              color: before <= 0 || (minor != null && minor > before)
                  ? AppColors.error
                  : null,
            ),
          if (after != null)
            row(
              'الرصيد بعد العملية',
              describe(after),
              strong: true,
              color: AppColors.balanceColor(after),
            ),
        ],
      ),
    );
  }

  Widget _categorySelector() => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: Row(
      children: [
        for (final c in _categories)
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 6),
            child: ChoiceChip(
              label: Text(c),
              selected: category == c,
              showCheckmark: false,
              visualDensity: VisualDensity.compact,
              selectedColor: AppColors.primary,
              backgroundColor: AppColors.backgroundLight,
              side: BorderSide(
                color: category == c
                    ? AppColors.primary
                    : AppColors.borderLight,
              ),
              labelStyle: AppTypography.bodySmall(
                color: category == c
                    ? AppColors.white
                    : AppColors.textSecondary,
              ).copyWith(fontWeight: FontWeight.w500),
              onSelected: saving ? null : (_) => setState(() => category = c),
            ),
          ),
      ],
    ),
  );

  Widget _dateField() {
    final text =
        '${occurredAt.year}/${occurredAt.month.toString().padLeft(2, '0')}/${occurredAt.day.toString().padLeft(2, '0')}';
    return InkWell(
      borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
      onTap: saving
          ? null
          : () async {
              final chosen = await showDatePicker(
                context: context,
                initialDate: occurredAt,
                firstDate: DateTime(1900),
                lastDate: DateTime.now(),
              );
              if (chosen != null && mounted) {
                setState(
                  () => occurredAt = DateTime(
                    chosen.year,
                    chosen.month,
                    chosen.day,
                    occurredAt.hour,
                    occurredAt.minute,
                  ),
                );
              }
            },
      child: InputDecorator(
        decoration: _compactDecoration(
          label: 'تاريخ العملية',
          icon: AppIcons.calendar,
        ),
        child: Text(text, textDirection: TextDirection.ltr),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final accent = _accent;
    final title = type == 'debt'
        ? 'تسجيل دين'
        : type == 'payment'
        ? 'تسجيل دفعة'
        : 'تسجيل خصم';
    return PopScope(
      canPop: !saving,
      child: Scaffold(
        backgroundColor: AppColors.backgroundLight,
        appBar: AppBar(
          centerTitle: false,
          titleSpacing: 0,
          leading: IconButton(
            tooltip: 'رجوع',
            onPressed: saving ? null : () => Navigator.maybePop(context),
            icon: const Icon(Icons.arrow_back_rounded, size: 22),
          ),
          title: Text(title, style: AppTypography.titleMedium()),
          backgroundColor: AppColors.backgroundLight,
          foregroundColor: AppColors.textPrimary,
          elevation: 0,
          scrolledUnderElevation: 0,
          systemOverlayStyle: SystemUiOverlayStyle.dark.copyWith(
            statusBarColor: AppColors.transparent,
          ),
        ),
        bottomNavigationBar: SafeArea(
          top: false,
          child: Container(
            // A Scaffold leaves this bar under the keyboard; lift it so the
            // entry can be saved while typing.
            margin: EdgeInsets.only(
              bottom: MediaQuery.viewInsetsOf(context).bottom,
            ),
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            decoration: const BoxDecoration(
              color: AppColors.white,
              border: Border(top: BorderSide(color: AppColors.borderLight)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Beside the button: below the form it hides under the
                // keyboard, and a refused save looks like a dead button.
                if (error != null) ...[
                  FormNote(
                    icon: Icons.error_outline_rounded,
                    color: AppColors.error,
                    text: error!,
                  ),
                  const SizedBox(height: 10),
                ],
                FilledButton.icon(
                  onPressed: saving ? null : save,
                  style: FilledButton.styleFrom(
                    backgroundColor: accent,
                    foregroundColor: AppColors.white,
                    minimumSize: const Size.fromHeight(48),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(
                        AppDecorations.radiusControl,
                      ),
                    ),
                  ),
                  icon: saving
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AppColors.white,
                          ),
                        )
                      : const Icon(Icons.check_rounded, size: 22),
                  label: Text(
                    saving
                        ? 'جارٍ الحفظ…'
                        : type == 'debt'
                        ? 'حفظ الدين'
                        : type == 'payment'
                        ? 'حفظ الدفعة'
                        : 'حفظ الخصم',
                    style: const TextStyle(
                      fontSize: AppTypeSize.action,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        body: SafeArea(
          top: false,
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: ListView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                children: [
                  customer == null ? _customerPicker() : _customerCard(),
                  const SizedBox(height: 12),
                  _typeSwitcher(),
                  const SizedBox(height: 12),
                  _card(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _amountInput(),
                        if (customer != null) ...[
                          const SizedBox(height: 10),
                          _balancePreview(),
                        ],
                        const SizedBox(height: 14),
                        _fieldLabel('التصنيف'),
                        const SizedBox(height: 6),
                        _categorySelector(),
                        const SizedBox(height: 14),
                        TextField(
                          controller: notes,
                          enabled: !saving,
                          minLines: 1,
                          maxLines: 3,
                          maxLength: 500,
                          onChanged: (_) {
                            if (error != null) setState(() => error = null);
                          },
                          style: const TextStyle(
                            fontSize: AppTypeSize.label,
                            height: 1.4,
                          ),
                          decoration: _compactDecoration(
                            label: 'البيان',
                            hint: type == 'debt'
                                ? 'مثال: مشتريات الأسبوع'
                                : type == 'payment'
                                ? 'مثال: دفعة نقدية'
                                : 'مثال: خصم تسوية',
                            icon: Icons.notes_rounded,
                          ).copyWith(counterText: ''),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    decoration: BoxDecoration(
                      color: AppColors.white,
                      borderRadius: BorderRadius.circular(
                        AppDecorations.radiusMedium,
                      ),
                      border: Border.all(color: AppColors.borderLight),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: ExpansionTile(
                      shape: const Border(),
                      collapsedShape: const Border(),
                      dense: true,
                      visualDensity: VisualDensity.compact,
                      tilePadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 2,
                      ),
                      leading: const Icon(Icons.tune_rounded, size: 19),
                      title: const Text(
                        'تفاصيل إضافية',
                        style: TextStyle(
                          fontSize: AppTypeSize.body,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      subtitle: const Text(
                        'تاريخ العملية · اليوم افتراضيًا',
                        style: TextStyle(
                          fontSize: AppTypeSize.caption,
                          color: AppColors.textSecondary,
                        ),
                      ),
                      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      maintainState: true,
                      children: [_dateField()],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'تُحفظ العملية في دفتر هذا الجهاز.',
                    textAlign: TextAlign.center,
                    style: AppTypography.caption(),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
