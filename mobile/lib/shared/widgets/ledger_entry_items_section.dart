import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:muthbat/app/theme/app_colors.dart';
import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/app/theme/app_typography.dart';
import 'package:muthbat/core/config/supabase_config.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/finance/currency_info.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_item_model.dart';

/// جدول عرض الأصناف التفصيلية لقيد دين (من الكاش المحلي أو الخادم).
class LedgerEntryItemsSection extends StatefulWidget {
  const LedgerEntryItemsSection({
    super.key,
    required this.entryId,
    required this.entryType,
    required this.currencyCode,
    this.isSynced = true,
  });

  final String entryId;
  final String entryType;
  final String currencyCode;
  final bool isSynced;

  @override
  State<LedgerEntryItemsSection> createState() =>
      _LedgerEntryItemsSectionState();
}

class _LedgerEntryItemsSectionState extends State<LedgerEntryItemsSection> {
  List<LedgerEntryItemModel> _items = const [];
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant LedgerEntryItemsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entryId != widget.entryId ||
        oldWidget.entryType != widget.entryType) {
      _load();
    }
  }

  Future<void> _load() async {
    if (widget.entryType != 'debt') {
      if (mounted) {
        setState(() {
          _items = const [];
          _loaded = true;
        });
      }
      return;
    }
    try {
      List<Map<String, dynamic>> localRows = const [];
      if (AppDatabase.instance.accountId != null) {
        localRows = await AppDatabase.instance.getLedgerEntryItems(
          widget.entryId,
        );
      }
      if (localRows.isNotEmpty) {
        if (!mounted) return;
        setState(() {
          _items = localRows.map(LedgerEntryItemModel.fromMap).toList();
          _loaded = true;
        });
        return;
      }

      if (widget.isSynced && SupabaseConfig.cloudReady) {
        final client = Supabase.instance.client;
        if (client.auth.currentUser != null) {
          final serverId = AppDatabase.instance.accountId != null
              ? (await AppDatabase.instance.getServerId(widget.entryId) ??
                    widget.entryId)
              : widget.entryId;
          final remoteRows = await client
              .from('ledger_entry_items')
              .select(
                'entry_id, line_no, item_name, unit, quantity, unit_price, line_total',
              )
              .eq('entry_id', serverId)
              .order('line_no')
              .timeout(const Duration(seconds: 12));
          if (remoteRows.isNotEmpty) {
            final parsed = remoteRows
                .map(LedgerEntryItemModel.fromMap)
                .toList();
            if (AppDatabase.instance.accountId != null) {
              await AppDatabase.instance.saveLedgerEntryItems(
                serverId,
                parsed.map((e) => e.toLocalMap(serverId)).toList(),
              );
            }
            if (!mounted) return;
            setState(() {
              _items = parsed;
              _loaded = true;
            });
            return;
          }
        }
      }
    } catch (_) {
      // Missing connectivity or local cache fallback keeps details viewable.
    }
    if (mounted) setState(() => _loaded = true);
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded || _items.isEmpty) return const SizedBox.shrink();
    final numFmt = NumberFormat('#,##0.####');
    final symbol = CurrencyCatalog.forCode(widget.currencyCode).symbol;
    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        border: Border.all(color: AppColors.borderLight),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(
                Icons.receipt_long_outlined,
                size: 18,
                color: AppColors.primary,
              ),
              const SizedBox(width: 8),
              Text(
                'تفصيل الأصناف (${_items.length})',
                style: AppTypography.titleSmall(
                  color: AppColors.textPrimary,
                ).copyWith(fontWeight: FontWeight.w700),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (var i = 0; i < _items.length; i++) ...[
            if (i > 0) const Divider(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _items[i].itemName,
                        style: AppTypography.bodySmall(
                          color: AppColors.textPrimary,
                        ).copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${LedgerEntryItemModel.formatTrimmedDecimal(_items[i].quantity, 3)}'
                        '${_items[i].unit != null ? ' ${_items[i].unit}' : ''}'
                        ' × ${numFmt.format(_items[i].unitPrice)} $symbol',
                        style: AppTypography.caption(
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '\u2066${numFmt.format(_items[i].lineTotal)}\u2069 $symbol',
                  style: AppTypography.bodySmall(
                    color: AppColors.primaryDark,
                  ).copyWith(fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
