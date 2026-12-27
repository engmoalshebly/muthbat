import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

import '../../../core/finance/currency_info.dart';
import '../../../core/finance/money.dart';

typedef BookMap = Map<String, dynamic>;

const expenseCategories = {
  'food': 'طعام',
  'transport': 'مواصلات',
  'home': 'بيت',
  'health': 'صحة',
  'education': 'تعليم',
  'phone': 'اتصالات',
  'family': 'أسرة',
  'other': 'آخر',
};

const incomeCategories = {
  'salary': 'راتب',
  'daily_work': 'عمل يومي',
  'family': 'تحويل من الأهل',
  'sale': 'بيع',
  'other': 'آخر',
};

/// The calendar day of [local], without a time. Always UTC midnight, so a
/// clock change never adds or drops a day when days are counted.
DateTime dayOf(DateTime local) =>
    DateTime.utc(local.year, local.month, local.day);

String dayText(DateTime day) =>
    '${day.year.toString().padLeft(4, '0')}-'
    '${day.month.toString().padLeft(2, '0')}-'
    '${day.day.toString().padLeft(2, '0')}';

DateTime parseDay(String text) {
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(text);
  if (match == null) throw const FormatException('التاريخ غير صالح');
  final day = DateTime.utc(
    int.parse(match[1]!),
    int.parse(match[2]!),
    int.parse(match[3]!),
  );
  if (dayText(day) != text) throw const FormatException('التاريخ غير صالح');
  return day;
}

/// The month holding [day] when months start on [startDay]; [end] is the
/// first day of the next one.
({DateTime start, DateTime end}) monthOf(DateTime day, int startDay) {
  final first = day.day >= startDay ? day.month : day.month - 1;
  return (
    start: DateTime.utc(day.year, first, startDay),
    end: DateTime.utc(day.year, first + 1, startDay),
  );
}

/// One person's own spending, kept as one document.
///
/// Every change goes through these functions, which check it first and
/// throw a [FormatException] with a reason the person can read.
class ExpenseBook {
  ExpenseBook._();

  static const maxMinor = 999999999999999;
  static const _uuid = Uuid();
  static const _opKinds = {'expense', 'income', 'balance', 'exchange'};

  static BookMap create({
    required String currency,
    String? ownerId,
    DateTime? now,
  }) {
    final at = (now ?? DateTime.now()).toUtc().toIso8601String();
    return {
      'version': 1,
      'id': _uuid.v4(),
      'owner_id': ownerId,
      'currency': currency,
      'created_at': at,
      'updated_at': at,
      'month_start_day': 1,
      'next_seq': 1,
      'ops': <BookMap>[],
      'plans': <BookMap>[],
      'dues': <BookMap>[],
    };
  }

  /// What the person recorded, whoever the book belongs to now.
  static String fingerprint(BookMap book) => sha256
      .convert(
        utf8.encode(
          jsonEncode({
            for (final key in const [
              'id',
              'currency',
              'month_start_day',
              'ops',
              'plans',
              'dues',
            ])
              key: book[key],
          }),
        ),
      )
      .toString();

  // ---------------------------------------------------------------- Entries

  static List<BookMap> ops(BookMap book) =>
      (book['ops'] as List).cast<BookMap>();

  static String addExpense(
    BookMap b, {
    required String requestId,
    required int minor,
    required String currency,
    required String category,
    required DateTime day,
    required DateTime today,
    String note = '',
  }) => _add(b, requestId, {
    'kind': 'expense',
    'minor': _amount(minor, currency),
    'currency': currency,
    'category': _category('expense', category),
    'day': _day(day, today),
    'note': _note(note),
  });

  static String addIncome(
    BookMap b, {
    required String requestId,
    required int minor,
    required String currency,
    required String category,
    required DateTime day,
    required DateTime today,
    String note = '',
  }) => _add(b, requestId, {
    'kind': 'income',
    'minor': _amount(minor, currency),
    'currency': currency,
    'category': _category('income', category),
    'day': _day(day, today),
    'note': _note(note),
  });

  /// What the person has at this moment; later entries count from it.
  static String setBalance(
    BookMap b, {
    required String requestId,
    required int minor,
    required String currency,
    required DateTime today,
  }) => _add(b, requestId, {
    'kind': 'balance',
    'minor': _amount(minor, currency, zero: true),
    'currency': currency,
    'day': dayText(today),
  });

  static String exchange(
    BookMap b, {
    required String requestId,
    required int fromMinor,
    required String fromCurrency,
    required int toMinor,
    required String toCurrency,
    required DateTime day,
    required DateTime today,
  }) {
    if (fromCurrency == toCurrency) {
      throw const FormatException('اختر عملتين مختلفتين');
    }
    return _add(b, requestId, {
      'kind': 'exchange',
      'minor': _amount(fromMinor, fromCurrency),
      'currency': fromCurrency,
      'to_minor': _amount(toMinor, toCurrency),
      'to_currency': toCurrency,
      'day': _day(day, today),
    });
  }

  static void editOp(
    BookMap b,
    String id, {
    required int minor,
    String? category,
    required DateTime day,
    required DateTime today,
    required String note,
    int? toMinor,
  }) {
    final op = _op(b, id);
    final kind = op['kind'] as String;
    final changed = {
      'minor': _amount(
        minor,
        op['currency'] as String,
        zero: kind == 'balance',
      ),
      'day': _day(day, today),
      if (kind != 'balance' && kind != 'exchange') ...{
        'category': _category(kind, category ?? op['category'] as String),
        'note': _note(note),
      },
      if (kind == 'exchange' && toMinor != null)
        'to_minor': _amount(toMinor, op['to_currency'] as String),
    };
    op.addAll(changed);
  }

  static void deleteOp(BookMap b, String id) => ops(b).remove(_op(b, id));

  static void setMonthStart(BookMap b, int day) {
    if (day < 1 || day > 28) {
      throw const FormatException('اختر يومًا من 1 إلى 28');
    }
    b['month_start_day'] = day;
  }

  /// The order things happened in: by day, then as they were entered.
  static int compareOps(Map a, Map b) {
    final byDay = (a['day'] as String).compareTo(b['day'] as String);
    return byDay != 0 ? byDay : (a['seq'] as int).compareTo(b['seq'] as int);
  }

  static String _add(BookMap b, String requestId, BookMap fields) {
    if (!ops(b).any((op) => op['id'] == requestId)) {
      final seq = b['next_seq'] as int;
      ops(b).add({'id': requestId, 'seq': seq, ...fields});
      b['next_seq'] = seq + 1;
    }
    return requestId;
  }

  static BookMap _op(BookMap b, String id) => ops(b).firstWhere(
    (op) => op['id'] == id,
    orElse: () => throw const FormatException('العملية غير موجودة'),
  );

  // ----------------------------------------------------------------- Checks

  static int _amount(int minor, String currency, {bool zero = false}) {
    if (!CurrencyCatalog.allowedCodes.contains(currency)) {
      throw const FormatException('العملة غير مدعومة');
    }
    if (minor < 0 || (minor == 0 && !zero) || minor > maxMinor) {
      throw const FormatException('أدخل مبلغًا موجبًا صالحًا ضمن الحد المسموح');
    }
    final scale = CurrencyCatalog.forCode(currency).decimalScale;
    if (!Money.fromMinorUnits(minor).fitsScale(scale)) {
      throw FormatException(
        scale == 0
            ? 'أدخل مبلغًا بدون كسور لهذه العملة'
            : 'أدخل مبلغًا بحد أقصى $scale منازل عشرية',
      );
    }
    return minor;
  }

  static String _category(String kind, String category) {
    final known = kind == 'income' ? incomeCategories : expenseCategories;
    if (!known.containsKey(category)) {
      throw const FormatException('اختر النوع');
    }
    return category;
  }

  static DateTime firstDay(DateTime today) =>
      DateTime.utc(today.year - 2, today.month, today.day);

  static String _day(DateTime day, DateTime today) {
    if (day.isAfter(today)) {
      throw const FormatException('لا يمكن اختيار تاريخ قادم');
    }
    if (day.isBefore(firstDay(today))) {
      throw const FormatException('اختر تاريخًا خلال آخر سنتين');
    }
    return dayText(day);
  }

  static String _note(String note) {
    final text = note.trim();
    if (text.length > 300) {
      throw const FormatException('الملاحظة أطول من 300 حرف');
    }
    return text;
  }

  /// Refuses a document this version cannot calculate with.
  static void validate(BookMap book) {
    try {
      _validate(book);
    } on FormatException {
      rethrow;
    } catch (_) {
      // A wrong type somewhere in a file that was not written by the app.
      throw const FormatException('بيانات المصروفات غير صالحة');
    }
  }

  static void _validate(BookMap book) {
    void check(bool valid) {
      if (!valid) throw const FormatException('بيانات المصروفات غير صالحة');
    }

    bool currency(Object? code) => CurrencyCatalog.allowedCodes.contains(code);
    bool minor(Object? value, {bool zero = false}) =>
        value is int && value >= (zero ? 0 : 1) && value <= maxMinor;

    check(book['version'] == 1);
    check(Uuid.isValidUUID(fromString: book['id'] as String));
    final owner = book['owner_id'] as String?;
    check(owner == null || Uuid.isValidUUID(fromString: owner));
    check(currency(book['currency']));
    check(DateTime.tryParse(book['created_at'] as String) != null);
    check(DateTime.tryParse(book['updated_at'] as String) != null);
    final start = book['month_start_day'] as int;
    check(start >= 1 && start <= 28);

    final ids = <String>{};
    final seqs = <int>{};
    for (final op in ops(book)) {
      final kind = op['kind'];
      check(_opKinds.contains(kind));
      check((op['id'] as String).isNotEmpty && ids.add(op['id'] as String));
      final seq = op['seq'] as int;
      check(seq < (book['next_seq'] as int) && seqs.add(seq));
      check(minor(op['minor'], zero: kind == 'balance'));
      check(currency(op['currency']));
      parseDay(op['day'] as String);
      if (kind == 'expense' || kind == 'income') {
        _category(kind as String, op['category'] as String);
        check((op['note'] as String).length <= 300);
      }
      if (kind == 'exchange') {
        check(minor(op['to_minor']) && currency(op['to_currency']));
        check(op['to_currency'] != op['currency']);
      }
    }
  }
}
