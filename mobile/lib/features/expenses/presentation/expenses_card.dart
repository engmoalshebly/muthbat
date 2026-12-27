import 'package:flutter/material.dart';

import '../../../app/router/app_routes.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_decorations.dart';
import '../../../app/theme/app_typography.dart';
import '../data/expense_store.dart';
import '../data/expense_summary.dart';
import 'expense_sheets.dart';
import 'expenses_screen.dart';

/// The way into «مصروفاتي», with its one number. Never fails: whatever is
/// wrong with the expenses is told inside the section, not on the debts.
class ExpensesCard extends StatefulWidget {
  const ExpensesCard({super.key, this.store});
  final ExpenseStore? store;

  @override
  State<ExpensesCard> createState() => _ExpensesCardState();
}

class _ExpensesCardState extends State<ExpensesCard>
    with WidgetsBindingObserver {
  static const _invite = 'سجّل مصروفاتك والتزاماتك الشهرية';

  late final ExpenseStore _store = widget.store ?? ExpenseStore.instance;
  String _line = _invite;
  String? _amount;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ExpenseStore.changes.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ExpenseStore.changes.removeListener(_load);
    super.dispose();
  }

  /// A new month may have begun while the app was in the background.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  Future<void> _load() async {
    var line = _invite;
    String? amount;
    try {
      final book = (await _store.books()).firstOrNull;
      if (book != null) {
        final currency = mainCurrency(book);
        final today = _store.today;
        final summary = ExpenseSummary.of(
          book,
          currency: currency,
          month: today,
          today: today,
        );
        final available = summary.available;
        line = available == null ? 'صرفت هذا الشهر' : 'المتاح للصرف';
        amount = expenseMoney(available ?? summary.spent, currency);
      }
    } catch (_) {
      line = 'افتحها لمعرفة حالتها';
    }
    if (mounted) {
      setState(() {
        _line = line;
        _amount = amount;
      });
    }
  }

  Future<void> _open() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        settings: const RouteSettings(name: AppRoutes.expenses),
        builder: (_) => ExpensesScreen(store: _store),
      ),
    );
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) => Material(
    color: AppColors.white,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
      side: const BorderSide(color: AppColors.borderLight),
    ),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: _open,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: AppColors.primaryContainer,
                borderRadius: BorderRadius.circular(
                  AppDecorations.radiusControl,
                ),
              ),
              child: const Icon(
                Icons.account_balance_wallet_outlined,
                color: AppColors.primaryDark,
                size: 20,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'مصروفاتي',
                    style: AppTypography.bodyMedium(
                      color: AppColors.textPrimary,
                    ).copyWith(fontWeight: FontWeight.w500),
                  ),
                  const SizedBox(height: 2),
                  Text(_line, style: AppTypography.caption()),
                ],
              ),
            ),
            if (_amount != null) ...[
              const SizedBox(width: 8),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    _amount!,
                    style: AppTypography.bodyMedium(
                      color: AppColors.textPrimary,
                    ).copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ],
            const Icon(Icons.chevron_right_rounded, color: AppColors.textMuted),
          ],
        ),
      ),
    ),
  );
}
