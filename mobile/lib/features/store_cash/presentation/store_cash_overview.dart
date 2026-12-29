/// The pieces above the store cash list: the month's card, where the expenses
/// went, search with its filters, and each day's title. They show what they
/// are given and tell what was tapped.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_decorations.dart';
import '../../../app/theme/app_scale.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/finance/currency_info.dart';
import '../../../core/finance/money.dart';
import '../../../shared/widgets/form_sheet_components.dart';
import '../data/store_cash_entry.dart';
import '../data/store_cash_summary.dart';

String cashMoney(int minor, String currency) =>
    formatMoneyAmount(Money.fromMinorUnits(minor).toDouble(), currency);

/// An entry's amount as the list shows it: income carries a plus, inside the
/// left-to-right run so that it stays beside the digits.
String cashEntryAmount(StoreCashEntry e) => e.isExpense
    ? formatMoneyAmount(e.amount, e.currency)
    : '\u2066+${formatAmountNumber(e.amount, e.currency)}\u2069 '
          '${CurrencyCatalog.forCode(e.currency).symbol}';

/// How long the page's quiet movements take; none for who turned them off.
Duration cashMotion(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context)
    ? Duration.zero
    : const Duration(milliseconds: 200);

/// The month with its totals, each against the month before. Its arrows and a
/// sideways drag move to another month.
class CashMonthCard extends StatelessWidget {
  const CashMonthCard({
    super.key,
    required this.month,
    required this.summary,
    required this.currency,
    required this.previousMonth,
    required this.ownOnly,
    required this.compact,
    required this.onPrevious,
    required this.onNext,
  });

  /// The month shown, by name.
  final String month;
  final CashMonthSummary summary;
  final String currency;

  /// The name of the month compared with.
  final String previousMonth;

  /// The totals cover only what this person recorded.
  final bool ownOnly;

  /// Only the month and its arrows: the totals are not those of a search, and
  /// leave no room for its results above the keyboard.
  final bool compact;
  final VoidCallback onPrevious;

  /// Null on the latest month.
  final VoidCallback? onNext;

  void _dragged(DragEndDetails drag, TextDirection direction) {
    final speed = drag.primaryVelocity ?? 0;
    if (speed.abs() < 200) return;
    // As pages turn: right to left, the month before lies on the right.
    final back = direction == TextDirection.rtl ? speed < 0 : speed > 0;
    back ? onPrevious() : onNext?.call();
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    onHorizontalDragEnd: (drag) => _dragged(drag, Directionality.of(context)),
    child: Container(
      key: const Key('cash-month-card'),
      padding: EdgeInsets.fromLTRB(16, 4, 16, compact ? 4 : 16),
      decoration: BoxDecoration(
        gradient: AppColors.cardGradient,
        borderRadius: compact
            ? AppDecorations.roundedMedium
            : AppDecorations.roundedLarge,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IconButton(
                tooltip: 'الشهر السابق',
                color: AppColors.onSummary,
                onPressed: onPrevious,
                icon: const Icon(Icons.chevron_left_rounded),
              ),
              Expanded(
                child: Text(
                  month,
                  textAlign: TextAlign.center,
                  style: AppTypography.titleMedium(color: AppColors.onSummary),
                ),
              ),
              IconButton(
                tooltip: 'الشهر التالي',
                color: AppColors.onSummary,
                disabledColor: AppColors.white24,
                onPressed: onNext,
                icon: const Icon(Icons.chevron_right_rounded),
              ),
            ],
          ),
          if (!compact) ...[
            const SizedBox(height: AppSpace.sm),
            KeyedSubtree(
              key: const Key('cash-summary-expenses'),
              child: _expenses(context),
            ),
            const Divider(height: 25, color: AppColors.white24),
            KeyedSubtree(
              key: const Key('cash-summary-income'),
              child: _income(context),
            ),
            if (ownOnly)
              Padding(
                padding: const EdgeInsets.only(top: AppSpace.sm),
                child: Text(
                  'تشمل ما سجّلته أنت فقط',
                  style: AppTypography.caption(
                    color: AppColors.textWhiteSecondary,
                  ),
                ),
              ),
          ],
        ],
      ),
    ),
  );

  Widget _expenses(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        ownOnly ? 'ما سجّلته مصروفًا' : 'مصروفات الشهر',
        style: AppTypography.bodySmall(color: AppColors.textWhiteSecondary),
      ),
      const SizedBox(height: AppSpace.xs),
      Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: AppSpace.sm,
        runSpacing: AppSpace.sm,
        children: [
          _number(
            context,
            summary.expenses,
            AppTypography.financialAmount(
              color: AppColors.onSummary,
              fontSize: AppTypeSize.display,
            ),
          ),
          if (summary.expensesChangePercent case final change?)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: AppColors.summaryTile,
                borderRadius: AppDecorations.roundedPill,
              ),
              child: _change(change),
            ),
        ],
      ),
    ],
  );

  Widget _income(BuildContext context) => Wrap(
    alignment: WrapAlignment.spaceBetween,
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: AppSpace.sm,
    runSpacing: AppSpace.xs,
    children: [
      Text(
        ownOnly ? 'ما سجّلته دخلًا' : 'الدخل النقدي',
        style: AppTypography.bodySmall(color: AppColors.textWhiteSecondary),
      ),
      Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: AppSpace.sm,
        children: [
          if (summary.incomeChangePercent case final change?) _change(change),
          _number(
            context,
            summary.income,
            AppTypography.titleMedium(color: AppColors.onSummary),
          ),
        ],
      ),
    ],
  );

  /// Fades to the new number; a long one shrinks rather than break.
  Widget _number(BuildContext context, int minor, TextStyle style) {
    final text = cashMoney(minor, currency);
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: AnimatedSwitcher(
        duration: cashMotion(context),
        child: Text(text, key: ValueKey(text), style: style),
      ),
    );
  }

  /// The arrow and the words tell a rise from a fall; no colour has to.
  Widget _change(int change) {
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
      style: AppTypography.caption(color: AppColors.onSummary),
    );
  }
}

/// The month's expenses by category as one bar, and a chip for each, largest
/// first. Tapping one filters by it and shows its amount.
class CashCategoryStrip extends StatefulWidget {
  const CashCategoryStrip({
    super.key,
    required this.categories,
    required this.currency,
    required this.selected,
    required this.onTap,
  });

  final List<(String category, int minor, int percent)> categories;
  final String currency;

  /// The expense category the list is filtered by.
  final String? selected;
  final ValueChanged<String> onTap;

  @override
  State<CashCategoryStrip> createState() => _CashCategoryStripState();
}

class _CashCategoryStripState extends State<CashCategoryStrip> {
  bool _all = false;

  static Color _colorAt(int index) => index < AppColors.cashShares.length
      ? AppColors.cashShares[index]
      : AppColors.borderMedium;

  @override
  Widget build(BuildContext context) {
    final categories = widget.categories;
    final selected = widget.selected;
    // Two rows on a common phone: four chips, or three and what shows the rest.
    const shown = 3;
    final folds = categories.length > shown + 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ExcludeSemantics(
          child: SizedBox(
            height: 10,
            child: Row(
              key: const Key('cash-category-bar'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, (code, _, percent)) in categories.indexed) ...[
                  if (i > 0) const SizedBox(width: 3),
                  Expanded(
                    // A share under half a percent still shows.
                    flex: math.max(1, percent),
                    child: AnimatedOpacity(
                      duration: cashMotion(context),
                      opacity: selected == null || selected == code ? 1 : .25,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: _colorAt(i),
                          borderRadius: AppDecorations.roundedPill,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: AppSpace.sm,
          runSpacing: AppSpace.sm,
          children: [
            for (final (i, (code, minor, percent)) in categories.indexed)
              if (!folds || _all || i < shown || code == selected)
                _chip(
                  key: Key('cash-category-$code'),
                  dot: _colorAt(i),
                  chosen: code == selected,
                  label: cashCategory(CashEntryKind.expense, code).$2,
                  value: [
                    if (code == selected) cashMoney(minor, widget.currency),
                    '\u2066${percent == 0 ? '<1' : percent}%\u2069',
                  ].join(' · '),
                  onTap: () => widget.onTap(code),
                ),
            if (folds)
              _chip(
                key: const Key('cash-categories-more'),
                label: _all
                    ? 'أقل'
                    : '\u2066+${categories.length - shown}\u2069',
                semanticsLabel: _all ? 'عرض أنواع أقل' : 'عرض بقية الأنواع',
                onTap: () => setState(() => _all = !_all),
              ),
          ],
        ),
      ],
    );
  }

  Widget _chip({
    required Key key,
    required String label,
    required VoidCallback onTap,
    String? value,
    String? semanticsLabel,
    Color? dot,
    bool chosen = false,
  }) => Semantics(
    button: true,
    selected: chosen,
    label: semanticsLabel,
    excludeSemantics: semanticsLabel != null,
    onTap: semanticsLabel != null ? onTap : null,
    child: Material(
      color: chosen ? AppColors.primaryContainer : AppColors.surfaceLight,
      shape: StadiumBorder(
        side: BorderSide(
          color: chosen ? AppColors.primary : AppColors.borderLight,
        ),
      ),
      child: InkWell(
        key: key,
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (dot != null) ...[
                chosen
                    ? const Icon(
                        Icons.check_rounded,
                        size: 14,
                        color: AppColors.primary,
                      )
                    : Container(
                        width: 9,
                        height: 9,
                        decoration: BoxDecoration(
                          color: dot,
                          shape: BoxShape.circle,
                        ),
                      ),
                const SizedBox(width: 6),
              ],
              Flexible(
                child: Text.rich(
                  TextSpan(
                    text: label,
                    children: [
                      if (value != null)
                        TextSpan(
                          text: '  $value',
                          style: const TextStyle(
                            color: AppColors.textSecondary,
                          ),
                        ),
                    ],
                  ),
                  style: AppTypography.bodySmall(
                    color: chosen
                        ? AppColors.primaryDark
                        : AppColors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// Search, and the button that opens the filters.
class CashSearchBar extends StatelessWidget {
  const CashSearchBar({
    super.key,
    required this.search,
    required this.activeFilters,
    required this.onQueryChanged,
    required this.onQueryCleared,
    required this.onFilters,
  });

  final TextEditingController search;

  /// How many filters of the sheet narrow or widen the list now.
  final int activeFilters;
  final ValueChanged<String> onQueryChanged;
  final VoidCallback onQueryCleared;
  final VoidCallback onFilters;

  @override
  Widget build(BuildContext context) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
      borderSide: const BorderSide(color: AppColors.borderLight),
    );
    final active = activeFilters > 0;
    return Row(
      children: [
        Expanded(
          child: TextField(
            key: const Key('cash-search'),
            controller: search,
            onChanged: onQueryChanged,
            // Else the keyboard comes back when a form opened from here closes.
            onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: 'ابحث باسم أو مبلغ',
              prefixIcon: const Icon(
                Icons.search_rounded,
                size: 20,
                color: AppColors.textSecondary,
              ),
              suffixIcon: ValueListenableBuilder(
                valueListenable: search,
                builder: (_, value, _) => value.text.isEmpty
                    ? const SizedBox.shrink()
                    : IconButton(
                        tooltip: 'مسح البحث',
                        icon: const Icon(Icons.close_rounded, size: 18),
                        onPressed: onQueryCleared,
                      ),
              ),
              filled: true,
              fillColor: AppColors.white,
              isDense: true,
              border: border,
              enabledBorder: border,
            ),
          ),
        ),
        const SizedBox(width: AppSpace.sm),
        Badge(
          isLabelVisible: active,
          backgroundColor: AppColors.accentGold,
          textColor: AppColors.goldInk,
          label: Text('$activeFilters'),
          child: IconButton(
            key: const Key('cash-filters-open'),
            tooltip: active ? 'التصفية، $activeFilters مفعّلة' : 'التصفية',
            style: IconButton.styleFrom(
              minimumSize: const Size.square(48),
              backgroundColor: active
                  ? AppColors.primary
                  : AppColors.primaryContainer,
              foregroundColor: active ? AppColors.white : AppColors.primary,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(
                  AppDecorations.radiusControl,
                ),
              ),
            ),
            onPressed: onFilters,
            icon: const Icon(Icons.tune_rounded),
          ),
        ),
      ],
    );
  }
}

/// The filters beyond the kind. Each choice applies at once.
class CashFilterSheet extends StatelessWidget {
  const CashFilterSheet({
    super.key,
    required this.filter,
    required this.onCategory,
    required this.onPaymentMethod,
    required this.onShowCancelled,
    required this.onClear,
  });

  final CashFilter filter;

  /// A category with its kind, or null for all of them.
  final ValueChanged<(CashEntryKind, String)?> onCategory;
  final ValueChanged<String?> onPaymentMethod;
  final ValueChanged<bool> onShowCancelled;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final kinds = [
      for (final kind in CashEntryKind.values)
        if (filter.kind == null || filter.kind == kind) kind,
    ];
    (CashEntryKind, String)? chosen;
    for (final kind in kinds) {
      if (chosen == null &&
          cashCategories[kind]!.any((c) => c.$1 == filter.category)) {
        chosen = (kind, filter.category!);
      }
    }
    return FormSheet(
      title: 'التصفية',
      icon: Icons.tune_rounded,
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('عرض النتائج'),
        ),
        OutlinedButton(onPressed: onClear, child: const Text('مسح')),
      ],
      children: [
        const SheetSectionLabel('طريقة الدفع'),
        ChoicePills<String?>(
          options: const [
            (null, 'كل الطرق', Icons.all_inclusive_rounded),
            ('cash', 'نقدًا', Icons.payments_outlined),
            ('bank_transfer', 'بنك أو محفظة', Icons.account_balance_outlined),
          ],
          selected: filter.paymentMethod,
          onSelected: onPaymentMethod,
        ),
        for (final kind in kinds) ...[
          const SizedBox(height: AppSpace.md),
          SheetSectionLabel(
            kind == CashEntryKind.expense ? 'نوع المصروف' : 'نوع الدخل',
          ),
          ChoicePills<(CashEntryKind, String)>(
            options: [
              for (final (code, label, icon) in cashCategories[kind]!)
                ((kind, code), label, icon),
            ],
            selected: chosen,
            onSelected: (value) => onCategory(value == chosen ? null : value),
          ),
        ],
        const SizedBox(height: AppSpace.sm),
        Material(
          type: MaterialType.transparency,
          child: SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(
              'إظهار الملغاة والمعدَّلة',
              style: AppTypography.bodyMedium(color: AppColors.textPrimary),
            ),
            value: filter.showCancelled,
            onChanged: onShowCancelled,
          ),
        ),
      ],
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
      child: MergeSemantics(
        child: Semantics(
          header: true,
          child: SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: AppSpace.md,
              children: [
                Text(
                  day,
                  style: AppTypography.titleSmall(color: AppColors.textPrimary),
                ),
                if (totals.isNotEmpty)
                  Text(
                    totals,
                    style: AppTypography.bodySmall(
                      color: AppColors.textSecondary,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
