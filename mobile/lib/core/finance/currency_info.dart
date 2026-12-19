import 'package:intl/intl.dart' show NumberFormat;

class CurrencyInfo {
  final String code;
  final String name;
  final String symbol;
  final int decimalScale;
  final bool isActive;

  const CurrencyInfo({
    required this.code,
    required this.name,
    required this.symbol,
    this.decimalScale = 4,
    this.isActive = true,
  });

  factory CurrencyInfo.fromMap(Map<String, dynamic> map) {
    final code = (map['code'] as String).toUpperCase();
    final fallback = CurrencyCatalog.forCode(code);
    final rawName = map['name'] as String?;
    final rawSymbol = map['symbol'] as String?;

    return CurrencyInfo(
      code: code,
      name: CurrencyCatalog.isCorruptedLabel(rawName)
          ? fallback.name
          : (rawName ?? code),
      symbol: CurrencyCatalog.isCorruptedLabel(rawSymbol)
          ? fallback.symbol
          : (rawSymbol ?? code),
      decimalScale: (map['decimal_scale'] as num?)?.toInt() ?? 4,
      isActive: map['is_active'] is bool
          ? map['is_active'] as bool
          : (map['is_active'] as num?)?.toInt() != 0,
    );
  }

  Map<String, dynamic> toMap() => {
    'code': code,
    'name': name,
    'symbol': symbol,
    'decimal_scale': decimalScale,
    'is_active': isActive ? 1 : 0,
  };
}

class CurrencyCatalog {
  CurrencyCatalog._();

  static const allowedCodes = {'YER', 'SAR', 'USD'};

  /// Arabic name of [code], or the code itself when it is not in the catalog.
  static String nameOf(String code) {
    final upper = code.toUpperCase();
    for (final currency in defaults) {
      if (currency.code == upper) return currency.name;
    }
    return upper;
  }

  static const defaults = <CurrencyInfo>[
    CurrencyInfo(
      code: 'YER',
      name: 'ريال يمني',
      symbol: 'ر.ي',
      decimalScale: 2,
    ),
    CurrencyInfo(
      code: 'SAR',
      name: 'ريال سعودي',
      symbol: 'ر.س',
      decimalScale: 2,
    ),
    CurrencyInfo(
      code: 'USD',
      name: 'دولار أمريكي',
      symbol: r'$',
      decimalScale: 2,
    ),
    CurrencyInfo(code: 'EUR', name: 'يورو', symbol: '€', decimalScale: 2),
    CurrencyInfo(
      code: 'AED',
      name: 'درهم إماراتي',
      symbol: 'د.إ',
      decimalScale: 2,
    ),
    CurrencyInfo(
      code: 'KWD',
      name: 'دينار كويتي',
      symbol: 'د.ك',
      decimalScale: 3,
    ),
    CurrencyInfo(
      code: 'QAR',
      name: 'ريال قطري',
      symbol: 'ر.ق',
      decimalScale: 2,
    ),
    CurrencyInfo(
      code: 'BHD',
      name: 'دينار بحريني',
      symbol: 'د.ب',
      decimalScale: 3,
    ),
    CurrencyInfo(
      code: 'OMR',
      name: 'ريال عماني',
      symbol: 'ر.ع',
      decimalScale: 3,
    ),
    CurrencyInfo(
      code: 'GBP',
      name: 'جنيه إسترليني',
      symbol: '£',
      decimalScale: 2,
    ),
    CurrencyInfo(code: 'JPY', name: 'ين ياباني', symbol: '¥', decimalScale: 0),
  ];

  // Historical entries remain readable with their original precision.
  // These currencies are not available for new merchant operations.
  static const legacy = <CurrencyInfo>[];

  static CurrencyInfo forCode(
    String code, [
    Iterable<CurrencyInfo> source = defaults,
  ]) {
    final upper = code.toUpperCase();
    final candidate = source.cast<CurrencyInfo?>().firstWhere(
      (currency) => currency?.code == upper,
      orElse: () => null,
    );
    if (candidate != null &&
        !isCorruptedLabel(candidate.name) &&
        !isCorruptedLabel(candidate.symbol)) {
      return candidate;
    }

    return [...defaults, ...legacy].cast<CurrencyInfo?>().firstWhere(
          (currency) => currency?.code == upper,
          orElse: () => null,
        ) ??
        CurrencyInfo(code: upper, name: upper, symbol: upper);
  }

  /// Protects the UI from legacy rows that were stored as mojibake or literal
  /// question marks before the official currency catalog was introduced.
  static bool isCorruptedLabel(String? value) {
    if (value == null || value.trim().isEmpty) return true;
    return value.contains('?') ||
        value.contains('\uFFFD') ||
        value.contains('Ø') ||
        value.contains('Ù') ||
        value.contains('Â') ||
        value.contains('Ã') ||
        value.contains('â');
  }
}

/// Grouped digits with no more decimals than the currency has: two for the
/// riyal, three for the Kuwaiti dinar, so 0.001 KWD never shows as 0.
String formatAmountNumber(num value, String currencyCode) {
  final scale = CurrencyCatalog.forCode(currencyCode).decimalScale.clamp(0, 4);
  return NumberFormat(
    scale == 0 ? '#,##0' : '#,##0.${'#' * scale}',
  ).format(value);
}

/// The one way to show money on screen: the number kept left-to-right
/// inside Arabic text, then the currency symbol (ر.ي rather than YER).
String formatMoneyAmount(num value, String currencyCode) =>
    '\u2066${formatAmountNumber(value, currencyCode)}\u2069 '
    '${CurrencyCatalog.forCode(currencyCode).symbol}';
