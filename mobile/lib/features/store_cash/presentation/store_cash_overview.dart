/// The pieces above the store cash list: the month's summary, search and
/// filters, where the expenses went, and each day's title. They show what they
/// are given and tell what was tapped.
library;

import 'package:flutter/material.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_decorations.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/finance/currency_info.dart';
import '../../../core/finance/money.dart';
import '../data/store_cash_entry.dart';
import '../data/store_cash_summary.dart';

String cashMoney(int minor, String currency) =>
    formatMoneyAmount(Money.fromMinorUnits(minor).toDouble(), currency);

final _card = BoxDecoration(
  color: AppColors.surfaceLight,
  borderRadius: AppDecorations.roundedMedium,
  border: Border.all(color: AppColors.borderLight),
);

/// The month's expenses and income, each against the month before.
class CashSummaryCards extends StatelessWidget {
  const CashSummaryCards({
    super.key,
    required this.summary,
    required this.currency,
    required this.previousMonth,
    required this.ownOnly,
  });

  final CashMonthSummary summary;
  final String currency;

  /// The name of the month compared with.
  final String previousMonth;

  /// The totals cover only what this person recorded.
  final bool ownOnly;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      LayoutBuilder(
        builder: (context, box) {
          final wide =
              box.maxWidth >= 310 &&
              MediaQuery.textScalerOf(context).scale(14) < 19;
          final width = wide ? (box.maxWidth - 10) / 2 : box.maxWidth;
          return Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _total(
                key: const Key('cash-summary-expenses'),
                width: width,
                label: ownOnly ? 'ما سجّلته مصروفًا' : 'المصروفات',
                minor: summary.expenses,
                change: summary.expensesChangePercent,
                icon: Icons.trending_down_rounded,
                color: AppColors.debtRed,
              ),
              _total(
                key: const Key('cash-summary-income'),
                width: width,
                label: ownOnly ? 'ما سجّلته دخلًا' : 'الدخل النقدي',
                minor: summary.income,
                change: summary.incomeChangePercent,
                icon: Icons.trending_up_rounded,
                color: AppColors.paymentGreen,
              ),
            ],
          );
        },
      ),
      if (ownOnly)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            'تشمل ما سجّلته أنت فقط',
            style: AppTypography.caption(color: AppColors.textSecondary),
          ),
        ),
    ],
  );

  Widget _total({
    required Key key,
    required double width,
    required String label,
    required int minor,
    required int? change,
    required IconData icon,
    required Color color,
  }) {
    final tone = minor == 0 ? AppColors.textMuted : color;
    return Container(
      key: key,
      width: width,
      padding: const EdgeInsets.all(14),
      decoration: _card,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: tone),
              const SizedBox(width: 6),
              Expanded(child: Text(label, style: AppTypography.bodySmall())),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            cashMoney(minor, currency),
            style: AppTypography.titleMedium(color: tone),
          ),
          if (change != null) ...[
            const SizedBox(height: 4),
            _change(change, color),
          ],
        ],
      ),
    );
  }

  /// A rise takes the total's colour; the arrow and the words say it too.
  Widget _change(int change, Color rise) {
    // The summary holds a change within 999.
    final size = change.abs() >= 999 ? '+999%' : '${change.abs()}%';
    final percent = '\u2066$size\u2069';
    final arrow = change > 0
        ? '▲ '
        : change < 0
        ? '▼ '
        : '';
    final direction = change > 0
        ? 'ارتفاع '
        : change < 0
        ? 'انخفاض '
        : '';
    return Text(
      '$arrow$percent عن $previousMonth',
      semanticsLabel: '$direction$percent عن $previousMonth',
      style: AppTypography.caption(
        color: change > 0 ? rise : AppColors.textMuted,
      ),
    );
  }
}

/// The search field with the type and payment method menus under it.
class CashFilterBar extends StatelessWidget {
  const CashFilterBar({
    super.key,
    required this.search,
    required this.filter,
    required this.onQueryChanged,
    required this.onQueryCleared,
    required this.onCategory,
    required this.onPaymentMethod,
  });

  final TextEditingController search;
  final CashFilter filter;
  final ValueChanged<String> onQueryChanged;
  final VoidCallback onQueryCleared;

  /// A category with its kind, or null for all of them.
  final ValueChanged<(CashEntryKind, String)?> onCategory;
  final ValueChanged<String?> onPaymentMethod;

  @override
  Widget build(BuildContext context) {
    final categories = [
      for (final kind in CashEntryKind.values)
        if (filter.kind == null || filter.kind == kind)
          for (final (code, label, _) in cashCategories[kind]!)
            ((kind, code), label),
    ];
    (CashEntryKind, String)? category;
    for (final (value, _) in categories) {
      if (value.$2 == filter.category) {
        category = value;
        break;
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const Key('cash-search'),
          controller: search,
          onChanged: onQueryChanged,
          // Else the keyboard comes back when a form opened from here closes.
          onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
          textInputAction: TextInputAction.search,
          decoration: _field(
            hint: 'ابحث في العمليات',
            prefix: const Icon(
              Icons.search_rounded,
              size: 20,
              color: AppColors.textSecondary,
            ),
            suffix: ValueListenableBuilder(
              valueListenable: search,
              builder: (_, value, _) => value.text.isEmpty
                  ? const SizedBox.shrink()
                  : IconButton(
                      tooltip: 'مسح البحث',
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: onQueryCleared,
                    ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: _menu<(CashEntryKind, String)>(
                key: const Key('cash-filter-category'),
                label: 'النوع',
                all: 'كل الأنواع',
                selected: category,
                options: categories,
                onChanged: onCategory,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _menu<String>(
                key: const Key('cash-filter-method'),
                label: 'طريقة الدفع',
                all: 'كل طرق الدفع',
                selected: filter.paymentMethod,
                options: const [
                  ('cash', 'نقدًا'),
                  ('bank_transfer', 'بنك أو محفظة'),
                ],
                onChanged: onPaymentMethod,
              ),
            ),
          ],
        ),
      ],
    );
  }

  static InputDecoration _field({
    String? hint,
    String? label,
    Widget? prefix,
    Widget? suffix,
  }) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
      borderSide: const BorderSide(color: AppColors.borderLight),
    );
    return InputDecoration(
      hintText: hint,
      labelText: label,
      prefixIcon: prefix,
      suffixIcon: suffix,
      filled: true,
      fillColor: AppColors.white,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      border: border,
      enabledBorder: border,
    );
  }

  Widget _menu<T>({
    required Key key,
    required String label,
    required String all,
    required T? selected,
    required List<(T, String)> options,
    required ValueChanged<T?> onChanged,
  }) {
    Widget item(String text) =>
        Text(text, maxLines: 1, overflow: TextOverflow.ellipsis);
    return InputDecorator(
      decoration: _field(label: label),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T?>(
          key: key,
          value: selected,
          isExpanded: true,
          isDense: true,
          style: AppTypography.bodySmall(color: AppColors.textPrimary),
          items: [
            DropdownMenuItem<T?>(child: item(all)),
            for (final (value, text) in options)
              DropdownMenuItem<T?>(value: value, child: item(text)),
          ],
          onChanged: onChanged,
        ),
      ),
    );
  }
}

/// The month's expenses by category, largest first. Tapping one filters by it.
class CashCategoryCard extends StatelessWidget {
  const CashCategoryCard({
    super.key,
    required this.categories,
    required this.currency,
    required this.open,
    required this.selected,
    required this.onToggle,
    required this.onTap,
  });

  final List<(String category, int minor, int percent)> categories;
  final String currency;
  final bool open;

  /// The expense category the list is filtered by.
  final String? selected;
  final VoidCallback onToggle;
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) => Container(
    decoration: _card,
    child: Material(
      type: MaterialType.transparency,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            expanded: open,
            child: InkWell(
              borderRadius: AppDecorations.roundedMedium,
              onTap: onToggle,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'أين ذهبت المصروفات',
                        style: AppTypography.titleSmall(
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                    Icon(
                      open
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      color: AppColors.textSecondary,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (open)
            for (final (code, minor, percent) in categories)
              _row(code, minor, percent),
        ],
      ),
    ),
  );

  Widget _row(String code, int minor, int percent) {
    final chosen = code == selected;
    return Semantics(
      button: true,
      selected: chosen,
      child: InkWell(
        key: Key('cash-category-$code'),
        onTap: () => onTap(code),
        child: Ink(
          color: chosen ? AppColors.primaryContainer : null,
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  if (chosen) ...[
                    const Icon(
                      Icons.check_rounded,
                      size: 16,
                      color: AppColors.primary,
                    ),
                    const SizedBox(width: 4),
                  ],
                  Expanded(
                    child: Text(
                      cashCategory(CashEntryKind.expense, code).$2,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodySmall(
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  // Sized to itself, so it ends the line; a long one shrinks.
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 160),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        '${cashMoney(minor, currency)} · \u2066$percent%\u2069',
                        style: AppTypography.bodySmall(
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              LinearProgressIndicator(
                value: percent / 100,
                minHeight: 5,
                borderRadius: BorderRadius.circular(AppDecorations.radiusPill),
                color: AppColors.debtRed,
                backgroundColor: AppColors.borderLight,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A day's title with what it counts to.
class CashDayHeader extends StatelessWidget {
  const CashDayHeader({
    super.key,
    required this.day,
    required this.expenses,
    required this.income,
    required this.currency,
  });

  final String day;

  /// In [Money.factor] units.
  final int expenses, income;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final totals = [
      if (expenses > 0) cashMoney(expenses, currency),
      if (income > 0) 'دخل ${cashMoney(income, currency)}',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(6, 0, 6, 8),
      child: Semantics(
        header: true,
        child: Text(
          totals.isEmpty ? day : '$day — $totals',
          style: AppTypography.bodySmall(
            color: AppColors.textSecondary,
          ).copyWith(fontWeight: FontWeight.w700),
        ),
      ),
    );
  }
}
