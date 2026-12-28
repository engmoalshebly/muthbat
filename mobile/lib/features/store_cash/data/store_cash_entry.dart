import 'package:flutter/material.dart';

import '../../../core/finance/money.dart';

enum CashEntryKind { expense, income }

/// Server names of the categories, with how each one is shown.
const cashCategories = <CashEntryKind, List<(String, String, IconData)>>{
  CashEntryKind.expense: [
    ('goods', 'شراء بضاعة', Icons.inventory_2_outlined),
    ('rent', 'إيجار', Icons.home_work_outlined),
    ('salaries', 'رواتب وأجور', Icons.badge_outlined),
    ('utilities', 'كهرباء وماء واتصالات', Icons.bolt_outlined),
    ('transport', 'نقل ومواصلات', Icons.local_shipping_outlined),
    ('maintenance', 'صيانة', Icons.build_outlined),
    ('marketing', 'دعاية وتسويق', Icons.campaign_outlined),
    ('fees', 'رسوم وضرائب', Icons.receipt_long_outlined),
    ('other', 'مصروف آخر', Icons.more_horiz_rounded),
  ],
  CashEntryKind.income: [
    ('sales', 'مبيعات نقدية', Icons.point_of_sale_outlined),
    ('service', 'خدمات', Icons.handyman_outlined),
    ('other', 'دخل آخر', Icons.more_horiz_rounded),
  ],
};

(String, String, IconData) cashCategory(CashEntryKind kind, String code) =>
    cashCategories[kind]!.firstWhere(
      (c) => c.$1 == code,
      orElse: () => cashCategories[kind]!.last,
    );

enum CashEntryStatus {
  /// On this device, waiting to be sent.
  pending,
  synced,

  /// The server refused it; [StoreCashEntry.error] says why.
  refused,
}

/// Where the photo of an entry's receipt stands.
enum ReceiptState {
  /// Nothing waits to be uploaded from this device.
  none,
  pending,
  uploaded,

  /// The upload was refused; [StoreCashEntry.receiptError] says why. With a
  /// [StoreCashEntry.receiptFileId] the entry has another photo, the server's.
  refused,
}

/// One expense or cash income of a store.
class StoreCashEntry {
  const StoreCashEntry({
    required this.requestId,
    required this.businessId,
    required this.kind,
    required this.category,
    required this.amountMinor,
    required this.currency,
    required this.paymentMethod,
    required this.date,
    this.note = '',
    this.createdBy,
    this.status = CashEntryStatus.synced,
    this.error,
    this.dispatched = true,
    this.voided = false,
    this.voidReason,
    this.voidPending = false,
    this.voidError,
    this.payee = '',
    this.createdByName,
    this.serverId,
    this.replacesRequestId,
    this.amendReason,
    this.amended = false,
    this.amendPending = false,
    this.hasReceipt = false,
    this.receiptFileId,
    this.receiptPath,
    this.receiptState = ReceiptState.none,
    this.receiptError,
    this.receiptClearPending = false,
  });

  factory StoreCashEntry.fromRow(Map<String, Object?> row) => StoreCashEntry(
    requestId: row['request_id'] as String,
    businessId: row['business_id'] as String,
    kind: row['kind'] == 'income'
        ? CashEntryKind.income
        : CashEntryKind.expense,
    category: row['category'] as String,
    amountMinor: row['amount_minor'] as int,
    currency: row['currency_code'] as String,
    paymentMethod: row['payment_method'] as String,
    date: DateTime.parse(row['entry_date'] as String),
    note: row['note'] as String? ?? '',
    createdBy: row['created_by'] as String?,
    status: CashEntryStatus.values.byName(row['status'] as String),
    error: row['error'] as String?,
    dispatched: row['dispatched'] == 1,
    voided: row['voided'] == 1,
    voidReason: row['void_reason'] as String?,
    voidPending: row['void_pending'] == 1,
    voidError: row['void_error'] as String?,
    payee: row['payee'] as String? ?? '',
    createdByName: row['created_by_name'] as String?,
    serverId: row['server_id'] as String?,
    replacesRequestId: row['replaces_request_id'] as String?,
    amendReason: row['amend_reason'] as String?,
    amended: row['amended'] == 1,
    amendPending: row['amend_pending'] == 1,
    hasReceipt: row['has_receipt'] == 1,
    receiptFileId: row['receipt_file_id'] as String?,
    receiptPath: row['receipt_path'] as String?,
    receiptState: ReceiptState.values.byName(
      row['receipt_state'] as String? ?? 'none',
    ),
    receiptError: row['receipt_error'] as String?,
    receiptClearPending: row['receipt_clear_pending'] == 1,
  );

  /// The id given on this device; the server never stores one twice.
  final String requestId;
  final String businessId;
  final CashEntryKind kind;
  final String category;

  /// In [Money.factor] units.
  final int amountMinor;
  final String currency, paymentMethod, note;

  /// The day of the entry, without a time.
  final DateTime date;
  final String? createdBy;
  final CashEntryStatus status;
  final String? error;

  /// A try was made to send it, so the server may already have it.
  final bool dispatched;
  final bool voided;
  final String? voidReason;

  /// Cancelled on this device; the server does not know yet.
  final bool voidPending;
  final String? voidError;

  /// Who was paid, or who paid. Empty when not said.
  final String payee;

  /// The recorder's name; the server fills it.
  final String? createdByName;

  /// The server's id of the entry, which an upload asks for.
  final String? serverId;

  /// On a replacement: the entry it corrects.
  final String? replacesRequestId;
  final String? amendReason;

  /// Corrected by another entry.
  final bool amended;

  /// Corrected on this device; the server does not know yet.
  final bool amendPending;

  final bool hasReceipt;
  final String? receiptFileId;

  /// The copy of the photo on this device.
  final String? receiptPath;
  final ReceiptState receiptState;
  final String? receiptError;

  /// A photo was given up here; the server still expects it.
  final bool receiptClearPending;

  double get amount => Money.fromMinorUnits(amountMinor).toDouble();
  bool get isExpense => kind == CashEntryKind.expense;
  String get categoryLabel => cashCategory(kind, category).$2;

  /// Counts in totals: not cancelled, not being corrected and not refused.
  bool get counts =>
      !voided &&
      !voidPending &&
      !amendPending &&
      status != CashEntryStatus.refused;

  /// Something about it still waits for the server or for a decision.
  bool get unsent =>
      status != CashEntryStatus.synced ||
      voidPending ||
      voidError != null ||
      amendPending ||
      receiptState == ReceiptState.pending ||
      receiptState == ReceiptState.refused ||
      receiptClearPending;

  /// Can be dropped from this device without telling the server.
  bool get removable =>
      status == CashEntryStatus.refused ||
      (status == CashEntryStatus.pending && !dispatched);
}

String cashDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
