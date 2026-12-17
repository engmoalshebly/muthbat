import 'dart:math' as math;

/// عنصر تفصيلي ضمن قيد دين (فاتورة مفصلة: الصنف، الكمية، سعر الوحدة).
class LedgerEntryItemModel {
  final int lineNo;
  final String itemName;
  final String? unit;
  final double quantity;
  final double unitPrice;
  final double lineTotal;

  const LedgerEntryItemModel({
    required this.lineNo,
    required this.itemName,
    this.unit,
    required this.quantity,
    required this.unitPrice,
    required this.lineTotal,
  });

  /// Decimal places the server keeps for quantity and unit price
  /// (`numeric(14,3)` / `numeric(20,4)`). [toRpcJson] sends exactly these
  /// digits, and every total below is computed from the same digits.
  static const int quantityDecimals = 3;
  static const int unitPriceDecimals = 4;

  /// [value] written with [decimals] digits, as an exact scaled integer
  /// (1.5 with 3 decimals -> 1500). Uses the decimal text, never binary
  /// floating-point multiplication.
  static BigInt _scaled(double value, int decimals) {
    final text = value.abs().toStringAsFixed(decimals).replaceFirst('.', '');
    final units = BigInt.parse(text);
    return value < 0 ? -units : units;
  }

  /// `quantity * unitPrice` in units of 10^-[decimalScale], rounded half away
  /// from zero exactly like Postgres `round(numeric, scale)`.
  static BigInt lineTotalUnits(
    double quantity,
    double unitPrice, {
    int decimalScale = 4,
  }) {
    final scale = decimalScale.clamp(0, 4);
    final product =
        _scaled(quantity, quantityDecimals) *
        _scaled(unitPrice, unitPriceDecimals);
    final divisor = BigInt.from(10).pow(
      quantityDecimals + unitPriceDecimals - scale,
    );
    final half = divisor ~/ BigInt.two;
    return product.isNegative
        ? -((-product + half) ~/ divisor)
        : (product + half) ~/ divisor;
  }

  /// Rounds `quantity * unitPrice` to [decimalScale] decimal places matching
  /// the server's `round(quantity * unit_price, currency.decimal_scale)`.
  static double computeLineTotal(
    double quantity,
    double unitPrice, {
    int decimalScale = 4,
  }) {
    final scale = decimalScale.clamp(0, 4);
    return lineTotalUnits(quantity, unitPrice, decimalScale: scale).toDouble() /
        math.pow(10, scale);
  }

  /// Sum of the rounded line totals, summed in exact units.
  static double sumLineTotals(
    Iterable<LedgerEntryItemModel> items, {
    int decimalScale = 4,
  }) {
    final scale = decimalScale.clamp(0, 4);
    return sumQuantityPrices(
      items.map((i) => (i.quantity, i.unitPrice)),
      decimalScale: scale,
    );
  }

  /// Exact total of (quantity, unitPrice) pairs, for item rows still being
  /// edited in a form.
  static double sumQuantityPrices(
    Iterable<(double, double)> lines, {
    int decimalScale = 4,
  }) {
    final scale = decimalScale.clamp(0, 4);
    var units = BigInt.zero;
    for (final (quantity, unitPrice) in lines) {
      units += lineTotalUnits(quantity, unitPrice, decimalScale: scale);
    }
    return units.toDouble() / math.pow(10, scale);
  }

  static String formatTrimmedDecimal(double value, int maxDecimals) {
    final fixed = value.toStringAsFixed(maxDecimals.clamp(0, 6));
    if (!fixed.contains('.')) return fixed;
    return fixed.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }

  /// Generates an Arabic summary matching `private.ledger_items_description`.
  static String summarizeItems(List<LedgerEntryItemModel> items) {
    if (items.isEmpty) return '';
    final parts = items.map((item) {
      final qty = formatTrimmedDecimal(item.quantity, 3);
      final name = item.itemName.trim();
      final unit = item.unit?.trim();
      if (unit != null && unit.isNotEmpty) {
        return '$name ×$qty $unit';
      }
      return '$name ×$qty';
    }).toList();
    final joined = parts.join('، ');
    if (joined.length <= 500) return joined;
    return joined.substring(0, 497).trimRight() + '...';
  }

  /// [decimalScale] is kept for call-site compatibility; the price is always
  /// sent with the server's 4 decimals so the server multiplies the same
  /// digits the client used for [computeLineTotal].
  Map<String, dynamic> toRpcJson({int decimalScale = 4}) {
    final trimmedUnit = unit?.trim();
    return {
      'name': itemName.trim(),
      if (trimmedUnit != null && trimmedUnit.isNotEmpty) 'unit': trimmedUnit,
      'quantity': formatTrimmedDecimal(quantity, quantityDecimals),
      'unit_price': formatTrimmedDecimal(unitPrice, unitPriceDecimals),
    };
  }

  Map<String, dynamic> toLocalMap(String entryId) => {
    'entry_id': entryId,
    'line_no': lineNo,
    'item_name': itemName.trim(),
    'unit': unit?.trim().isEmpty == true ? null : unit?.trim(),
    'quantity': quantity,
    'unit_price': unitPrice,
    'line_total': lineTotal,
  };

  factory LedgerEntryItemModel.fromMap(Map<String, dynamic> map) {
    return LedgerEntryItemModel(
      lineNo: (map['line_no'] as num?)?.toInt() ?? 1,
      itemName: (map['item_name'] ?? map['name'] ?? '').toString().trim(),
      unit: map['unit']?.toString().trim().isEmpty == true
          ? null
          : map['unit']?.toString().trim(),
      quantity: (map['quantity'] as num?)?.toDouble() ??
          double.tryParse('${map['quantity']}') ??
          0,
      unitPrice: (map['unit_price'] as num?)?.toDouble() ??
          double.tryParse('${map['unit_price']}') ??
          0,
      lineTotal: (map['line_total'] as num?)?.toDouble() ??
          computeLineTotal(
            (map['quantity'] as num?)?.toDouble() ?? 0,
            (map['unit_price'] as num?)?.toDouble() ?? 0,
          ),
    );
  }
}
