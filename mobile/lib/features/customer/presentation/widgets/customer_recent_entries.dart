import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_decorations.dart';
import '../../../../core/formatting/arabic_elapsed.dart';
import '../../../../core/formatting/date_display.dart';
import '../../../../shared/widgets/home_components.dart';
import '../../data/customer_local_store.dart';
import '../../data/models/customer_summary_model.dart';
import 'customer_entry_row.dart';

/// The customer's newest entries across every store, read from the statements
/// kept on the device, so they show at once and without a connection.
class CustomerRecentEntries extends StatefulWidget {
  const CustomerRecentEntries({
    super.key,
    required this.owner,
    required this.summaries,
    required this.onOpen,
    this.load,
  });

  final String owner;
  final List<CustomerBusinessSummary> summaries;

  /// Opens the store's page at the entry.
  final void Function(CustomerBusinessSummary store, Map<String, dynamic> entry)
  onOpen;

  /// Replaces [CustomerLocalStore.recent] in tests.
  final Future<List<Map<String, dynamic>>> Function(int limit)? load;

  static const _short = 5, _long = 15;

  @override
  State<CustomerRecentEntries> createState() => _CustomerRecentEntriesState();
}

class _CustomerRecentEntriesState extends State<CustomerRecentEntries> {
  var _rows = const <Map<String, dynamic>>[];
  var _expanded = false;
  var _version = 0;

  @override
  void initState() {
    super.initState();
    CustomerLocalStore.changes.addListener(_reload);
    CustomerLocalStore.ledgerChanges.addListener(_reload);
    _reload();
  }

  void _reload() => unawaited(_load());

  Future<void> _load() async {
    final version = ++_version;
    try {
      // One more than is shown tells whether there is more to show.
      const limit = CustomerRecentEntries._long + 1;
      final rows =
          await (widget.load?.call(limit) ??
              CustomerLocalStore().recent(widget.owner, limit: limit));
      if (mounted && version == _version) setState(() => _rows = rows);
    } catch (_) {
      /* The next saved statement reads again. */
    }
  }

  @override
  void didUpdateWidget(CustomerRecentEntries oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.owner != widget.owner) {
      _rows = const [];
      _expanded = false;
      _reload();
    }
  }

  @override
  void dispose() {
    CustomerLocalStore.changes.removeListener(_reload);
    CustomerLocalStore.ledgerChanges.removeListener(_reload);
    super.dispose();
  }

  CustomerBusinessSummary? _store(Map<String, dynamic> row) {
    for (final summary in widget.summaries) {
      if (summary.businessCustomerId == row['business_customer_id'] &&
          summary.currencyCode ==
              '${row['currency_code'] ?? ''}'.toUpperCase()) {
        return summary;
      }
    }
    return null;
  }

  String _when(Map<String, dynamic> row) {
    final date = DateTime.tryParse('${row['occurred_at'] ?? ''}')?.toLocal();
    if (date == null) return '';
    final elapsed = DateTime.now().difference(date);
    if (elapsed.isNegative) return formatDayHeading(date);
    return elapsed.inDays < 7 ? arabicSince(elapsed) : formatDayHeading(date);
  }

  @override
  Widget build(BuildContext context) {
    // An entry of a store that is no longer linked is not shown.
    final known = [
      for (final row in _rows)
        if (_store(row) != null) row,
    ];
    if (known.isEmpty) return const SizedBox.shrink();
    final count = _expanded
        ? CustomerRecentEntries._long
        : CustomerRecentEntries._short;
    final shown = known.take(count).toList();
    final canToggle = known.length > CustomerRecentEntries._short;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 2),
          child: HomeSectionTitle(
            'آخر العمليات',
            action: canToggle
                ? TextButton(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () => setState(() => _expanded = !_expanded),
                    child: Text(_expanded ? 'عرض أقل' : 'عرض المزيد'),
                  )
                : null,
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: AppColors.white,
              borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
              border: Border.all(color: AppColors.borderLight),
            ),
            child: Column(
              children: [
                for (var i = 0; i < shown.length; i++)
                  CustomerEntryRow(
                    row: shown[i],
                    subtitle: [
                      _store(shown[i])!.businessName.trim(),
                      _when(shown[i]),
                    ].where((part) => part.isNotEmpty).join(' • '),
                    last: i == shown.length - 1,
                    onTap: () => widget.onOpen(_store(shown[i])!, shown[i]),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
