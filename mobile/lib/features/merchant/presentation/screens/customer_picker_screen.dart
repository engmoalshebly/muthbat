import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_decorations.dart';
import '../../../../app/theme/app_typography.dart';
import '../../../../core/finance/currency_info.dart';
import '../../data/merchant_repository.dart';
import '../../data/models/business_customer_model.dart';

typedef CustomerPageLoader =
    Future<List<BusinessCustomerModel>> Function(
      String query,
      int limit,
      int offset,
    );

/// Pick who a debt or payment is for: search, see each balance, tap.
class CustomerPickerScreen extends StatefulWidget {
  const CustomerPickerScreen({
    super.key,
    required this.businessId,
    required this.isDebt,
    this.initialCustomers = const [],
    this.defaultCurrency = 'YER',
    this.loader,
  });

  final String businessId;
  final bool isDebt;

  /// Shown at once while the full list loads from the device.
  final List<BusinessCustomerModel> initialCustomers;
  final String defaultCurrency;
  final CustomerPageLoader? loader;

  static Future<BusinessCustomerModel?> open(
    BuildContext context, {
    required String businessId,
    required bool isDebt,
    List<BusinessCustomerModel> initialCustomers = const [],
    String defaultCurrency = 'YER',
  }) => Navigator.of(context).push<BusinessCustomerModel>(
    MaterialPageRoute(
      builder: (_) => CustomerPickerScreen(
        businessId: businessId,
        isDebt: isDebt,
        initialCustomers: initialCustomers,
        defaultCurrency: defaultCurrency,
      ),
    ),
  );

  @override
  State<CustomerPickerScreen> createState() => _CustomerPickerScreenState();
}

class _CustomerPickerScreenState extends State<CustomerPickerScreen> {
  static const _pageSize = 50;
  final _search = TextEditingController();
  late List<BusinessCustomerModel> _customers = widget.initialCustomers
      .where((c) => !c.isArchived)
      .toList();
  bool _more = false, _loading = false;
  String? _error;
  Timer? _debounce;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _load(reset: true);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<List<BusinessCustomerModel>> _fetch(
    String query,
    int limit,
    int offset,
  ) =>
      widget.loader?.call(query, limit, offset) ??
      MerchantRepository().getCustomers(
        widget.businessId,
        searchQuery: query,
        limit: limit,
        offset: offset,
      );

  Future<void> _load({bool reset = false}) async {
    if (_loading && !reset) return;
    final generation = reset ? ++_generation : _generation;
    final query = _search.text.trim();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await _fetch(
        query,
        _pageSize + 1,
        reset ? 0 : _customers.length,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        final fresh = page.take(_pageSize);
        _customers = reset ? fresh.toList() : [..._customers, ...fresh];
        _more = page.length > _pageSize;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        // Keep what is already on screen; filter it locally.
        if (reset && query.isNotEmpty) {
          _customers = widget.initialCustomers
              .where(
                (c) =>
                    c.localDisplayName.contains(query) ||
                    (c.phone ?? '').contains(query),
              )
              .toList();
        }
        _error = 'تعذر تحميل كل العملاء. اضغط لإعادة المحاولة';
      });
    }
  }

  void _onSearch(String _) {
    _debounce?.cancel();
    _debounce = Timer(
      const Duration(milliseconds: 300),
      () => _load(reset: true),
    );
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final accent = widget.isDebt ? AppColors.debtRed : AppColors.primary;
    final footer = _more || _loading || _error != null;
    return Scaffold(
      backgroundColor: AppColors.backgroundLight,
      appBar: AppBar(
        centerTitle: false,
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.isDebt ? 'تسجيل دين' : 'تسجيل سداد',
              style: AppTypography.titleMedium(),
            ),
            Text('اختر العميل', style: AppTypography.caption()),
          ],
        ),
        actions: [
          Container(
            margin: const EdgeInsetsDirectional.only(end: 16),
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: .10),
              borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
            ),
            child: Icon(
              widget.isDebt
                  ? Icons.north_east_rounded
                  : Icons.south_west_rounded,
              color: accent,
              size: 19,
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            child: TextField(
              controller: _search,
              autofocus: false,
              onChanged: _onSearch,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                isDense: true,
                hintText: 'ابحث بالاسم أو رقم الجوال',
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
                suffixIcon: _search.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'مسح',
                        icon: const Icon(Icons.close_rounded, size: 18),
                        onPressed: () {
                          _search.clear();
                          _onSearch('');
                        },
                      ),
                filled: true,
                fillColor: AppColors.white,
                contentPadding: const EdgeInsets.symmetric(vertical: 11),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusControl,
                  ),
                  borderSide: const BorderSide(color: AppColors.borderLight),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
            child: Row(
              children: [
                Text(
                  _search.text.trim().isEmpty ? 'العملاء' : 'نتائج البحث',
                  style: AppTypography.caption(),
                ),
                const Spacer(),
                if (_customers.isNotEmpty)
                  Text(
                    '${_customers.length}${_more ? '+' : ''}',
                    style: AppTypography.caption(),
                  ),
              ],
            ),
          ),
          Expanded(
            child: _customers.isEmpty && !_loading && _error == null
                ? _empty()
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                    itemCount: _customers.length + (footer ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (index == _customers.length) return _footer();
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _CustomerTile(
                          customer: _customers[index],
                          defaultCurrency: widget.defaultCurrency,
                          onTap: () =>
                              Navigator.pop(context, _customers[index]),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _footer() => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Center(
      child: _loading
          ? const SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : TextButton(
              onPressed: () => _load(reset: _error != null),
              child: Text(_error ?? 'عرض المزيد'),
            ),
    ),
  );

  Widget _empty() => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.person_search_outlined,
            size: 40,
            color: AppColors.textMuted,
          ),
          const SizedBox(height: 10),
          Text(
            _search.text.trim().isEmpty
                ? 'لا يوجد عملاء بعد'
                : 'لا يوجد عميل بهذا الاسم أو الرقم',
            style: AppTypography.bodyMedium(),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    ),
  );
}

class _CustomerTile extends StatelessWidget {
  const _CustomerTile({
    required this.customer,
    required this.defaultCurrency,
    required this.onTap,
  });

  final BusinessCustomerModel customer;
  final String defaultCurrency;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final name = customer.localDisplayName.trim();
    final balances = customer.currencyBalances.isEmpty
        ? {defaultCurrency: customer.currentBalance}
        : customer.currencyBalances;
    final open = balances.entries.where((e) => e.value != 0).toList();
    final main = open.isEmpty ? null : open.first;
    return Material(
      color: AppColors.white,
      borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
            border: Border.all(color: AppColors.borderLight),
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppColors.primaryContainer,
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusControl,
                  ),
                ),
                child: Text(
                  name.isEmpty ? 'ع' : name.characters.first,
                  style: AppTypography.titleSmall(color: AppColors.primaryDark),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      customer.localDisplayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodyMedium(
                        color: AppColors.textPrimary,
                      ).copyWith(fontWeight: FontWeight.w500),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      (customer.phone ?? '').isEmpty
                          ? 'بدون رقم جوال'
                          : '\u2066${customer.phone}\u2069',
                      style: AppTypography.caption(),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    main == null
                        ? 'خالص'
                        : formatMoneyAmount(main.value.abs(), main.key),
                    style: AppTypography.bodySmall(
                      color: main == null
                          ? AppColors.textMuted
                          : AppColors.balanceColor(main.value),
                    ).copyWith(fontWeight: FontWeight.w700),
                  ),
                  if (main != null)
                    Text(
                      open.length > 1
                          ? '${main.value > 0 ? 'عليه' : 'له'} • +${open.length - 1} عملة'
                          : main.value > 0
                          ? 'عليه'
                          : 'له',
                      style: AppTypography.caption(),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
