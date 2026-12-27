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

  static BookMap copy(BookMap book) => jsonDecode(jsonEncode(book)) as BookMap;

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
    // Received income stays received whatever the amount.
    if (kind == 'expense' && op['minor'] != minor) _reopen(b, op);
    op.addAll(changed);
  }

  static void deleteOp(BookMap b, String id) {
    final op = _op(b, id);
    _reopen(b, op);
    ops(b).remove(op);
  }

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

  // -------------------------------------------------------- Recurring plans

  /// How far ahead bills are written down, for the month and its reminders.
  static const daysAhead = 60;

  static List<BookMap> plans(BookMap book) =>
      (book['plans'] as List).cast<BookMap>();

  static List<BookMap> dues(BookMap book) =>
      (book['dues'] as List).cast<BookMap>();

  /// Adds a monthly bill or a regular income. When its day already passed
  /// this month, [paidThisMonth] leaves this month out.
  static String addPlan(
    BookMap b, {
    required String kind,
    required String name,
    required int minor,
    required String currency,
    required String category,
    required int day,
    required DateTime today,
    bool paidThisMonth = false,
  }) {
    final plan = <String, dynamic>{
      'id': _uuid.v4(),
      'kind': kind,
      'name': _name(name),
      'minor': _amount(minor, currency),
      'currency': currency,
      'category': _category(_opKind(kind), category),
      'day': _planDay(day),
      'active': true,
      'from_month': _monthText(
        DateTime.utc(today.year, today.month + (paidThisMonth ? 1 : 0)),
      ),
    };
    fillDues(b, today);
    plans(b).add(plan);
    fillDues(b, today);
    return plan['id'] as String;
  }

  /// Changes the plan from now on. A bill that is due, moved or partly paid
  /// stays as it was.
  static void editPlan(
    BookMap b,
    String id, {
    required String name,
    required int minor,
    required String category,
    required int day,
    required DateTime today,
  }) {
    final plan = _plan(b, id);
    final changed = {
      'name': _name(name),
      'minor': _amount(minor, plan['currency'] as String),
      'category': _category(_opKind(plan['kind'] as String), category),
      'day': _planDay(day),
    };
    fillDues(b, today);
    plan.addAll(changed);
    for (final due in _untouched(b, id, today)) {
      due
        ..['name'] = changed['name']
        ..['minor'] = changed['minor']
        ..['category'] = changed['category'];
      final month = parseDay('${due['month']}-01');
      final moved = dueDay(month, day);
      // A day that already passed this month applies from the next one.
      if (!moved.isBefore(today)) due['due_on'] = dayText(moved);
    }
    fillDues(b, today);
  }

  /// Stopping drops the bills still to come and keeps what is owed.
  /// Starting again counts from the next time its day comes.
  static void setPlanActive(
    BookMap b,
    String id,
    bool active, {
    required DateTime today,
  }) {
    final plan = _plan(b, id);
    fillDues(b, today);
    if (plan['active'] == active) return;
    plan['active'] = active;
    if (active) {
      final month = DateTime.utc(today.year, today.month);
      final passed = dueDay(month, plan['day'] as int).isBefore(today);
      plan['from_month'] = _monthText(
        passed ? DateTime.utc(month.year, month.month + 1) : month,
      );
      fillDues(b, today);
    } else {
      for (final due in _untouched(b, id, today)) {
        dues(b).remove(due);
      }
    }
  }

  /// Writes down every bill up to [daysAhead] days from [today]. Its amount
  /// is then fixed, whatever happens to the plan. Repeating it adds nothing.
  static void fillDues(BookMap b, DateTime today) {
    final last = today.add(const Duration(days: daysAhead));
    for (final plan in plans(b)) {
      if (plan['active'] != true) continue;
      final id = plan['id'] as String;
      final known = {
        for (final due in dues(b))
          if (due['plan_id'] == id) due['month'],
      };
      var month = parseDay('${plan['from_month']}-01');
      while (true) {
        final on = dueDay(month, plan['day'] as int);
        if (on.isAfter(last)) break;
        final text = _monthText(month);
        if (!known.contains(text)) {
          dues(b).add({
            'id': _uuid.v5(id, text),
            'plan_id': id,
            'kind': plan['kind'],
            'name': plan['name'],
            'minor': plan['minor'],
            'currency': plan['currency'],
            'category': plan['category'],
            'month': text,
            'due_on': dayText(on),
            'postponed': false,
            'settled': false,
            'cancelled': false,
          });
        }
        month = DateTime.utc(month.year, month.month + 1);
      }
    }
  }

  /// Records what was really paid (or received). [complete] closes it even
  /// when that is less than expected.
  static String settleDue(
    BookMap b,
    String dueId, {
    required String requestId,
    required int minor,
    required DateTime day,
    required DateTime today,
    bool complete = false,
  }) {
    if (ops(b).any((op) => op['id'] == requestId)) return requestId;
    fillDues(b, today);
    final due = _openDue(b, dueId);
    _add(b, requestId, {
      'kind': _opKind(due['kind'] as String),
      'minor': _amount(minor, due['currency'] as String),
      'currency': due['currency'],
      'category': due['category'],
      'day': _day(day, today),
      'note': '',
      'due_id': dueId,
    });
    if (complete) due['settled'] = true;
    return requestId;
  }

  static void postponeDue(
    BookMap b,
    String dueId,
    DateTime day, {
    required DateTime today,
  }) {
    fillDues(b, today);
    final due = _openDue(b, dueId);
    if (day.isBefore(today)) {
      throw const FormatException('اختر تاريخًا قادمًا');
    }
    if (day.isAfter(DateTime.utc(today.year + 1, today.month, today.day))) {
      throw const FormatException('اختر تاريخًا خلال سنة');
    }
    due
      ..['due_on'] = dayText(day)
      ..['postponed'] = true;
  }

  /// This month only; the plan goes on.
  static void cancelDue(BookMap b, String dueId) =>
      _openDue(b, dueId)['cancelled'] = true;

  static int paid(BookMap b, Map due) => ops(b)
      .where((op) => op['due_id'] == due['id'])
      .fold(0, (sum, op) => sum + (op['minor'] as int));

  static bool isOpen(BookMap b, Map due) => remaining(b, due) > 0;

  /// What is still owed; nothing once it is settled or cancelled.
  static int remaining(BookMap b, Map due) {
    if (due['cancelled'] == true || due['settled'] == true) return 0;
    final left = (due['minor'] as int) - paid(b, due);
    return left > 0 ? left : 0;
  }

  static BookMap _plan(BookMap b, String id) => plans(b).firstWhere(
    (plan) => plan['id'] == id,
    orElse: () => throw const FormatException('الالتزام غير موجود'),
  );

  static BookMap _openDue(BookMap b, String id) {
    final due = dues(b).firstWhere(
      (due) => due['id'] == id,
      orElse: () => throw const FormatException('الالتزام غير موجود'),
    );
    if (!isOpen(b, due)) {
      throw const FormatException('هذا الالتزام مغلق');
    }
    return due;
  }

  /// Bills of [planId] still to come that the person has not acted on.
  static List<BookMap> _untouched(BookMap b, String planId, DateTime today) => [
    for (final due in dues(b))
      if (due['plan_id'] == planId &&
          parseDay(due['due_on'] as String).isAfter(today) &&
          due['postponed'] != true &&
          due['settled'] != true &&
          due['cancelled'] != true &&
          paid(b, due) == 0)
        due,
  ];

  /// A payment that changed or went away is no longer the whole bill.
  static void _reopen(BookMap b, BookMap op) {
    for (final due in dues(b)) {
      if (due['id'] == op['due_id']) due['settled'] = false;
    }
  }

  static String _opKind(String planKind) => switch (planKind) {
    'bill' => 'expense',
    'income' => 'income',
    _ => throw const FormatException('نوع الالتزام غير صالح'),
  };

  static String _monthText(DateTime month) => dayText(month).substring(0, 7);

  /// The plan's day in [month], or its last day in a shorter one.
  static DateTime dueDay(DateTime month, int day) {
    final last = DateTime.utc(month.year, month.month + 1, 0).day;
    return DateTime.utc(month.year, month.month, day > last ? last : day);
  }

  // ----------------------------------------------------------------- Checks

  static int _planDay(int day) {
    if (day < 1 || day > 31) {
      throw const FormatException('اختر يومًا من 1 إلى 31');
    }
    return day;
  }

  static String _name(String name) {
    final text = name.trim();
    if (text.isEmpty) throw const FormatException('اكتب الاسم');
    if (text.length > 100) {
      throw const FormatException('الاسم أطول من 100 حرف');
    }
    return text;
  }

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

    final planIds = <String>{};
    for (final plan in plans(book)) {
      check(planIds.add(plan['id'] as String));
      check(Uuid.isValidUUID(fromString: plan['id'] as String));
      final kind = _opKind(plan['kind'] as String);
      _name(plan['name'] as String);
      _category(kind, plan['category'] as String);
      _planDay(plan['day'] as int);
      check(minor(plan['minor']) && currency(plan['currency']));
      check(plan['active'] is bool);
      parseDay('${plan['from_month']}-01');
    }
    final dueKinds = <String, String>{};
    for (final due in dues(book)) {
      final id = due['id'] as String;
      check(!dueKinds.containsKey(id));
      dueKinds[id] = _opKind(due['kind'] as String);
      check(planIds.contains(due['plan_id']));
      _name(due['name'] as String);
      _category(dueKinds[id]!, due['category'] as String);
      check(minor(due['minor']) && currency(due['currency']));
      parseDay('${due['month']}-01');
      parseDay(due['due_on'] as String);
      for (final flag in const ['postponed', 'settled', 'cancelled']) {
        check(due[flag] is bool);
      }
    }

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
      check(op['due_id'] == null || dueKinds[op['due_id']] == kind);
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
