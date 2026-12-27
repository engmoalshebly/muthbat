# خطة تنفيذ «مصروفاتي»

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** قسم للمصروفات الشخصية داخل الدفتر المحلي: مصروفات، والتزامات متكررة تُحجز وتُذكَّر، ودخل ورصيد اختياريان، دون إنترنت.

**Architecture:** نموذج نقي (`expense_book.dart`) يحسب كل شيء من سجل JSON واحد، ويُحفظ في جدول جديد داخل ملف الدفتر المشفر. `LocalLedgerStore` يضم السجل إلى النسخ والاستعادة وقواعد الملكية. التذكيرات قائمة محسوبة يجدولها `PushNotificationService`.

**Tech Stack:** Flutter 3.38.9، sqflite_sqlcipher، flutter_local_notifications 22.3.2، timezone، uuid. لا حزم جديدة.

**Spec:** `docs/superpowers/specs/2026-12-27-personal-budget-design.md`

## Global Constraints

- لا تغيير في الخادم، ولا اتصال بالشبكة من هذا القسم.
- المبالغ `int` بوحدات `Money.factor` (10000). لا `double` إلا عند العرض.
- العملات: `YER`، `SAR`، `USD`. لا جمع بين عملتين.
- لا تتغير `LocalLedgerStore.validate` ولا بنية الدفتر، ولا `transferFingerprint`.
- رقم إصدار قاعدة الدفتر يبقى 1؛ الجدول يُنشأ بـ `CREATE TABLE IF NOT EXISTS`.
- لا شيء من هذا في النقل إلى المتجر، ولا PDF، ولا تقارير الديون، ولا يتأثر بتسجيل دين أو دفعة.
- الالتزام لا يصبح مدفوعًا إلا بعد «دفعت»، والدخل الثابت لا يُحسب إلا بعد «استلمت».
- الإشعار يذكر الاسم ولا يذكر المبلغ.
- الاختبارات الحالية للدفتر والنسخ تمر **دون تعديل**.
- الأوامر من `mobile/`، و`FL=D:/muthbat/.local/flutter-3.38.9/bin/flutter`، و`DA=D:/muthbat/.local/flutter-3.38.9/bin/dart`. بعد `pub get` أرجع الملفات المولّدة: `git checkout -- linux macos windows`.
- يبدأ التنفيذ بعد إطلاق النسخة الأولى، من `main` محدّث في ذلك الوقت.

## Review Focus

1. إرسال النموذج مرتين بضغط سريع: تُسجَّل عملية واحدة (المهمة 6).
2. تغيير مبلغ الالتزام بعد أن حل موعده ولم يُفتح التطبيق شهرين: المتأخر يبقى بمبلغه القديم (المهمة 2).
3. الأيام المتبقية عند تغيير التوقيت الصيفي أو المنطقة الزمنية: لا يوم زائد أو ناقص (المهمة 1).
4. استعادة نسخة فيها سجل يخص حسابًا آخر: لا يُعرض محتواه ولا يُسأل عن استبداله (المهمة 4).
5. سجل تالف لا يُقرأ: القسم يعرض خطأ، ودفتر الديون يفتح كما هو (المهمة 3).

## الملفات

| الملف | المسؤولية |
|---|---|
| `lib/features/expenses/data/expense_book.dart` | السجل وقواعده وتعديلاته والتحقق منه. نقي، دون قاعدة بيانات أو Flutter |
| `lib/features/expenses/data/expense_summary.dart` | الأرقام المعروضة لشهر وعملة |
| `lib/features/expenses/data/expense_table.dart` | قراءة الجدول وكتابته بـ `DatabaseExecutor` |
| `lib/features/expenses/data/expense_store.dart` | ما تستخدمه الشاشات: تحميل، تعديل، إشعار بالتغيير |
| `lib/features/expenses/data/expense_reminders.dart` | حساب قائمة التذكيرات |
| `lib/features/expenses/presentation/expenses_screen.dart` | الشاشة الرئيسية للقسم |
| `lib/features/expenses/presentation/expense_sheets.dart` | نوافذ: عملية، رصيد، صرف عملة، دفع، تأجيل |
| `lib/features/expenses/presentation/recurring_screen.dart` | «إدارة» الالتزامات والدخل الثابت |
| `lib/features/expenses/presentation/expenses_card.dart` | بطاقة الدخول |
| تعديل `local_ledger_store.dart` | النسخ والاستعادة والملكية فقط |
| تعديل `local_ledger_screen.dart`، `workspaces_screen.dart` | البطاقة، وسؤال الاستبدال، ونص النقل |
| تعديل `push_notification_service.dart`، `push_open_handler.dart`، `main.dart`، `app_routes.dart`، `auth_route_guard.dart` | الجدولة والفتح والمسار |

---

### Task 1: السجل والعمليات والرصيد

**Files:**
- Create: `mobile/lib/features/expenses/data/expense_book.dart`
- Create: `mobile/lib/features/expenses/data/expense_summary.dart`
- Test: `mobile/test/expense_book_test.dart`

**Interfaces:**
- Produces:

```dart
typedef BookMap = Map<String, dynamic>;

const expenseCategories = {
  'food': 'طعام', 'transport': 'مواصلات', 'home': 'بيت', 'health': 'صحة',
  'education': 'تعليم', 'phone': 'اتصالات', 'family': 'أسرة', 'other': 'آخر',
};
const incomeCategories = {
  'salary': 'راتب', 'daily_work': 'عمل يومي', 'family': 'تحويل من الأهل',
  'sale': 'بيع', 'other': 'آخر',
};

/// يوم دون وقت، دائمًا DateTime.utc(y, m, d)، حتى لا يغيّر التوقيت عدد الأيام.
DateTime dayOf(DateTime local);
String dayText(DateTime day);           // 2026-12-05
DateTime parseDay(String text);

class ExpenseBook {
  static BookMap create({required String currency, String? ownerId, DateTime? now});
  static void validate(BookMap book);   // FormatException
  static String fingerprint(BookMap book); // sha256 دون owner_id وupdated_at

  static String addExpense(BookMap b, {required String requestId, required int minor,
      required String currency, required String category, required DateTime day,
      required DateTime today, String note = ''});
  static String addIncome(BookMap b, {/* الحقول نفسها */});
  static String setBalance(BookMap b, {required String requestId, required int minor,
      required String currency, required DateTime today}); // يقبل صفرًا
  static String exchange(BookMap b, {required String requestId,
      required int fromMinor, required String fromCurrency,
      required int toMinor, required String toCurrency,
      required DateTime day, required DateTime today});
  static void editOp(BookMap b, String id, {required int minor, String? category,
      required DateTime day, required DateTime today, required String note,
      int? toMinor /* لصرف العملة فقط */});
  static void deleteOp(BookMap b, String id);
  static void setMonthStart(BookMap b, int day); // 1..28
}

({DateTime start, DateTime end}) monthOf(DateTime day, int startDay); // end غير شامل

class ExpenseSummary {
  factory ExpenseSummary.of(BookMap book, {required String currency,
      required DateTime month, required DateTime today});
  final int spent, income, reserved;
  final int? balance, available, perDay; // null دون رصيد؛ perDay null إن كان المتاح سالبًا
  final int daysLeft;
  final Map<String, int> byCategory;
}
Set<String> currenciesUsed(BookMap book);
```

- شكل السجل: `{version:1, id, owner_id, currency, created_at, updated_at, month_start_day, next_seq, ops:[], plans:[], dues:[]}`.
- شكل العملية: `{id, seq, kind, minor, currency, category?, day, note?, due_id?, to_minor?, to_currency?}`، و`kind` واحد من `expense|income|balance|exchange`. `id` هو `requestId`؛ تكراره يعيد العملية نفسها ولا يضيف.

- [ ] **Step 1: اكتب الاختبارات الفاشلة.** ثابت مشترك: `int m(int v) => v * 10000;` و`today = DateTime.utc(2026, 12, 12)`.

| الاختبار | التحقق |
|---|---|
| `works without any income or balance` | مصروفان 22,000 طعام و13,000 مواصلات: `spent == m(35000)`، و`balance`، `available`، `perDay` كلها `null` |
| `a balance starts the count from that moment` | رصيد 150,000 بتاريخ 1 ديسمبر ثم مصروف 75,000: `balance == m(75000)` |
| `an entry dated before the balance changes only its month` | رصيد اليوم 100,000 ثم مصروف 5,000 بتاريخ 3 ديسمبر: `spent == m(5000)`، `balance == m(100000)` |
| `on the balance day only later entries count` | مصروف 1,000 ثم رصيد 50,000 ثم مصروف 2,000، كلها اليوم: `balance == m(48000)` |
| `a second balance replaces the first` | 100,000 ثم 60,000: `m(60000)`، وحذف الثاني يعيد `m(100000)` |
| `each currency has its own numbers` | رصيد YER فقط، ومصروف 10 SAR: رصيد SAR `null` ورصيد YER لم يتغير |
| `an exchange is neither spending nor income` | رصيد 1,000 SAR، صرف 100 SAR إلى 14,000 YER: رصيد SAR ‏900، `spent` و`income` صفر في العملتين، ورصيد YER يبقى `null` |
| `the same request id is saved once` | نداءان بـ `requestId` واحد: `ops` طولها 1 |
| `editing an old entry changes its month and the balance` | تعديل مبلغ مصروف بعد الرصيد وتعديل طرفي صرف عملة: الأرقام تُعاد |
| `dates are limited` | غدًا مرفوض، وقبل سنتين ويوم مرفوض، وقبل سنتين مقبول. `FormatException` |
| `amounts are limited` | 0 للمصروف مرفوض، و1.5 YER مرفوض (كسور)، وأكبر من `LocalLedgerStore.maxMinor` مرفوض |
| `a month can start on another day` | بداية 25: `monthOf(12 ديسمبر)` هي من 25 نوفمبر إلى 25 ديسمبر |
| `days are counted without clock changes` | `dayOf` لوقت 23:30 و00:30 محليين يعطي يومين متتاليين فرقهما 1 بالضبط |

- [ ] **Step 2: تأكد من الفشل.** `$FL test --no-pub test/expense_book_test.dart`. المتوقع: فشل بسبب ملف غير موجود.
- [ ] **Step 3: اكتب `expense_book.dart` و`expense_summary.dart`.** `reserved` صفر الآن. ترتيب الرصيد: آخر عملية `balance` للعملة بحسب `(day, seq)`، ثم كل ما هو بعدها بالترتيب نفسه. `perDay = available ~/ daysLeft` مقرّبًا للأسفل إلى `decimalScale` العملة، و`daysLeft = end - today` بالأيام. ضع `maxMinor` ثابتًا محليًا بالقيمة `999999999999999` حتى لا يستورد النموذج ملف القاعدة.
- [ ] **Step 4: شغّل الاختبار.** المتوقع: نجاح الكل.
- [ ] **Step 5: Commit** `Add the personal expense book and its numbers`.

### Task 2: الالتزامات والدخل الثابت

**Files:**
- Modify: `mobile/lib/features/expenses/data/expense_book.dart`، `expense_summary.dart`
- Test: `mobile/test/expense_recurring_test.dart`

**Interfaces:**
- Consumes: Task 1.
- Produces (داخل `ExpenseBook`):

```dart
static String addPlan(BookMap b, {required String kind /* bill|income */,
    required String name, required int minor, required String currency,
    required String category, required int day /* 1..31 */,
    required DateTime today, bool paidThisMonth = false});
static void editPlan(BookMap b, String id, {required String name, required int minor,
    required String category, required int day, required DateTime today});
static void setPlanActive(BookMap b, String id, bool active, {required DateTime today});
static void fillDues(BookMap b, DateTime today); // حتى today + 60 يومًا
static String settleDue(BookMap b, String dueId, {required String requestId,
    required int minor, required DateTime day, required DateTime today,
    bool complete = false});
static void postponeDue(BookMap b, String dueId, DateTime day, {required DateTime today});
static void cancelDue(BookMap b, String dueId);
static int remaining(BookMap b, Map due);
static bool isOpen(BookMap b, Map due);
/// في ExpenseSummary:
final List<Map> dues; // التزامات الشهر والمتأخر، الأقدم أولًا
```

- شكل الخطة: `{id, kind, name, minor, currency, category, day, active, from_month}`.
- شكل الاستحقاق: `{id, plan_id, kind, name, minor, currency, category, month, due_on, postponed, settled, cancelled}`. `id = Uuid().v5(plan_id, month)`، فتكرار التوليد لا يضاعف.
- الاستحقاق مفتوح إذا لم يُلغَ، ولم يكن `settled`، وكان مجموع عملياته (`due_id`) أقل من `minor`.
- كل تعديل على الخطط أو الاستحقاقات يبدأ بـ `fillDues(today)`، فيثبت ما حل موعده قبل أن يتغير شيء.

- [ ] **Step 1: اكتب الاختبارات الفاشلة.**

| الاختبار | التحقق |
|---|---|
| `the example in the design` | رصيد 150,000 في 1 ديسمبر، طعام 22,000، مواصلات 13,000، إيجار 40,000 دُفع، كهرباء 10,000 يوم 18، قسط 15,000 يوم 10 لم يُدفع. في 12 ديسمبر: spent 75,000، reserved 25,000، balance 75,000، available 50,000، daysLeft 20، perDay 2,500 |
| `without a balance bills are still shown` | المثال دون رصيد: reserved 25,000 وavailable `null` |
| `day 31 falls on the last day` | خطة يوم 31: استحقاق فبراير 2027 في 28 |
| `a passed day asks about this month` | إضافة يوم 1 في 12 ديسمبر: `paidThisMonth:false` ينشئ متأخرًا، و`true` أول استحقاقه 1 يناير |
| `filling twice adds nothing` | عدد `dues` ثابت بعد نداءين |
| `partly paid keeps the rest reserved` | قسط 15,000 دُفع منه 5,000: المتبقي 10,000. ومع `complete:true`: صفر |
| `paying more counts what was paid` | كهرباء 10,000 دُفع 12,000: spent يزيد 12,000 والاستحقاق مغلق |
| `postponing to next month frees this month` | reserved ينقص بمبلغه، ويعود في يناير |
| `an old unpaid bill stays reserved` | غير مدفوع في نوفمبر يظهر في ديسمبر |
| `more reserved than money` | رصيد 20,000 ومحجوز 25,000: available ‏−5,000 وperDay `null` |
| `editing leaves touched bills alone` | بعد تغيير المبلغ: المتأخر والمؤجل والمدفوع جزئيًا بمبلغها القديم، والقادم بالجديد |
| `editing after two closed months keeps old amounts` | لا فتح من نوفمبر حتى يناير ثم تعديل: متأخرات الشهرين بالمبلغ القديم |
| `moving the day to a passed one` | من 20 إلى 5 في 10 ديسمبر: ديسمبر يبقى 20، ويناير 5 |
| `stopping keeps what is owed` | المتأخر والمؤجل والجزئي تبقى، والقادم يُحذف |
| `starting again adds no missed months` | إيقاف نوفمبر وتشغيل يناير: لا استحقاق لديسمبر |
| `deleting a payment opens the bill again` | حتى لو كان `complete:true` |
| `regular income counts only when received` | راتب يوم 1 غير مستلم: لا يدخل في balance ولا reserved. بعد `settleDue` يدخل بالمبلغ المكتوب |

- [ ] **Step 2: تأكد من الفشل.** `$FL test --no-pub test/expense_recurring_test.dart`.
- [ ] **Step 3: نفّذ الدوال أعلاه.** `settleDue` يضيف عملية `expense` أو `income` فيها `due_id` ونوع الخطة. `editOp` و`deleteOp` على عملية لها `due_id` يجعلان `settled=false`.
- [ ] **Step 4: شغّل ملفي الاختبار.** المتوقع: نجاح الكل.
- [ ] **Step 5: Commit** `Add recurring bills and regular income`.

### Task 3: الحفظ والملكية

**Files:**
- Create: `mobile/lib/features/expenses/data/expense_table.dart`، `expense_store.dart`
- Modify: `mobile/lib/features/local_ledger/local_ledger_store.dart` (`_edit`، `completeTransfer`، `releaseDeletedAccount`)
- Test: `mobile/test/expense_store_test.dart`

**Interfaces:**
- Consumes: Task 1 و2.
- Produces:

```dart
// expense_table.dart: جدول expense_books(id TEXT PRIMARY KEY, document TEXT NOT NULL)
Future<void> ensureExpenseTable(DatabaseExecutor db);
Future<List<BookMap>> readExpenseBooks(DatabaseExecutor db); // كلها، دون ترشيح
Future<void> writeExpenseBook(DatabaseExecutor db, BookMap book);
Future<void> removeExpenseBook(DatabaseExecutor db, String id);

// LocalLedgerStore
Future<List<BookMap>> expenseBooks(); // الظاهرة للمستخدم الحالي فقط، سجله أولًا ثم الأحدث تعديلًا

// expense_store.dart
class ExpenseStore {
  ExpenseStore({LocalLedgerStore? ledger, DateTime Function()? clock});
  static final instance = ExpenseStore();
  static final changes = ValueNotifier<int>(0);
  DateTime get today;
  Future<List<BookMap>> books();
  Future<T> edit<T>(T Function(BookMap book, DateTime today) action,
      {String? bookId}); // ينشئ السجل عند أول تعديل
  Future<void> delete(String bookId);
}
```

- قواعد الملكية:
  - سجل جديد: `owner_id` هو `owner_id` الدفتر المفتوح إن كان ظاهرًا، وإلا `null`. عملته عملة الدفتر المفتوح، وإلا `YER`.
  - `completeTransfer`: في المعاملة نفسها، إذا كان الدفتر المنقول هو المفتوح وللجهاز سجل، يصبح `owner_id` السجل هو الحساب. إذا كان للحساب سجل أصلًا، يبقى سجل الجهاز كما هو.
  - `releaseDeletedAccount`: سجل الحساب يصبح `owner_id: null`، ويبقى أي سجل آخر.
  - أضف إلى `_edit` المعامل `Future<void> Function(Transaction txn, JsonMap doc)? after`، ويُستدعى داخل المعاملة بعد الحفظ.

- [ ] **Step 1: اكتب الاختبارات الفاشلة** بأسلوب `local_backup_all_test.dart` (`databaseFactoryFfi` وملف مؤقت و`viewer` متغير).

| الاختبار | التحقق |
|---|---|
| `the first expense creates the book` | `books()` فارغة، ثم بعد `edit` طولها 1 والقيمة تبقى بعد إعادة فتح الملف |
| `an older notebook file opens and is unchanged` | ملف بلا الجدول: نص `document` للدفتر مطابق قبل أول مصروف وبعده |
| `moving the notebook makes the book private` | بعد النقل إلى alice: تراه alice، ولا يراه bob ولا من خرج من حسابه |
| `a reserved transfer changes nothing yet` | بعد `reserveTransfer` فقط ثم `cancelTransfer`: يبقى للجهاز |
| `deleting the account returns the book` | بعد `releaseDeletedAccount(alice)`: يظهر للجهاز |
| `an account that has a book keeps its own` | النقل الثاني لا يغير سجل alice ولا يحذف سجل الجهاز |
| `deleting a notebook keeps the book` | بعد `deleteNotebook`: `books()` طولها 1 |
| `a failed edit saves nothing` | `edit` يرمي بعد التغيير: السجل كما كان |
| `a damaged book does not stop the notebook` | صف نصه `x`: `books()` ترمي `FormatException`، و`current()` و`record()` يعملان |

- [ ] **Step 2: تأكد من الفشل.** `$FL test --no-pub test/expense_store_test.dart`.
- [ ] **Step 3: نفّذ.** كل `edit` داخل معاملة: قراءة، `fillDues`، `action`، `updated_at`، `validate`، كتابة، ثم `changes.value++` بعد نجاحها. في `completeTransfer` و`releaseDeletedAccount` تُقرأ السجلات بتجاهل التالف منها.
- [ ] **Step 4: شغّل** الاختبار الجديد مع `local_ledger_store_test.dart` و`local_notebook_settings_test.dart`. المتوقع: نجاح الكل دون تعديل الموجود.
- [ ] **Step 5: Commit** `Keep the expense book in the notebook file`.

### Task 4: النسخ والاستعادة

**Files:**
- Modify: `mobile/lib/features/local_ledger/local_ledger_store.dart`، `notebook_cloud_backup.dart`، `local_ledger_screen.dart`، `notebook_cloud_backup_screen.dart`
- Test: `mobile/test/expense_backup_test.dart`

**Interfaces:**
- Consumes: Task 3.
- Produces:

```dart
static List<BookMap> LocalLedgerStore.decodeBackupExpenses(String text); // [] لملف قديم
// LocalRestoreResult
final int expensesAdded;                 // افتراضي 0
final List<BookMap> expenseConflicts;    // افتراضي const []
Future<void> LocalLedgerStore.replaceExpenseBook(BookMap fromBackup);
```

- غلاف النسخة: يبقى `version: 1`، ويضاف `'expenses': [{'payload', 'sha256'}]` **فقط** إذا وُجد سجل ظاهر.
- `_contentFingerprint(docs, books)`: دون سجلات تعيد القيمة الحالية حرفيًا. ومعها: `sha256('<القيمة الحالية>|<بصمات السجلات مفصولة بفاصلة>')`.
- `hasData` صحيحة أيضًا إذا وُجد سجل.
- الاستعادة لكل سجل: لا سجل لصاحبه: يُضاف. البصمة نفسها: لا شيء. مختلف: إلى `expenseConflicts` إن كان الموجود ظاهرًا للمستخدم الحالي، وإلا يُترك مع سبب في `skippedReasons` دون محتواه.
- `replaceExpenseBook` يحذف سجل الصاحب نفسه ويكتب ما في النسخة، في معاملة واحدة.

- [ ] **Step 1: اكتب الاختبارات الفاشلة.**

| الاختبار | التحقق |
|---|---|
| `a phone without expenses keeps its old fingerprint` | انسخ حساب البصمة الحالي إلى الاختبار: القيمة مطابقة، ونص الغلاف بلا مفتاح `expenses` |
| `an old backup restores as before` | غلاف بلا `expenses`: الدفاتر تعود، `expensesAdded == 0` |
| `expenses come back on a new phone` | مع كلمة مرور ودونها: البصمة نفسها |
| `restoring twice changes nothing` | الثانية: `expensesAdded == 0` ولا تعارض |
| `a different book is never replaced by itself` | `expenseConflicts` طولها 1 والموجود لم يتغير، ثم `replaceExpenseBook` يستبدله |
| `another account's book is not shown` | الحساب bob يستعيد ملفًا فيه سجل alice المختلف عن الموجود: `expenseConflicts` فارغة و`skippedReasons` غير فارغة |
| `a file with expenses only` | دون دفاتر: `backupAll` تنجح والاستعادة تعيد السجل، ولا دفتر مفتوح |
| `conflicting notebooks do not stop the expenses` | كل الدفاتر متعارضة: السجل يُستعاد ولا يُرمى خطأ |
| `a damaged expenses part is refused whole` | `sha256` خاطئ: `FormatException` ولا يتغير شيء |
| `a new expense needs a new backup` | بعد `markBackedUp` ثم مصروف: `hasUnbackedChanges` صحيحة |
| `cloud copy without a notebook says why` | `backUp()` ترمي `StateError` بالنص أدناه، ولا ينادى الخادم |
| `moving to a store does not carry expenses` | `reserveTransfer` بعد وجود سجل: الناتج لا يحوي أي مفتاح من السجل |

- [ ] **Step 2: تأكد من الفشل.** `$FL test --no-pub test/expense_backup_test.dart`.
- [ ] **Step 3: نفّذ التخزين.** نص السحابة: `النسخ السحابي يحتاج دفترًا على الجهاز. احفظ مصروفاتك بخيار «حفظ نسخة على الجهاز».`
- [ ] **Step 4: نفّذ الواجهة.**
  - في الإعدادات، خيارا الحفظ والمشاركة يعملان إذا وُجد دفتر **أو** سجل مصروفات.
  - `showRestored` تذكر «وعادت مصروفاتك» عند `expensesAdded > 0`.
  - لكل تعارض نافذة: العنوان `مصروفاتك على الجهاز تختلف عن النسخة`، والنص يذكر عدد العمليات وآخر تاريخ في كل منهما، والزران `أبقِ الموجود` (الافتراضي) و`استبدله بما في النسخة`.
- [ ] **Step 5: شغّل** الاختبار الجديد مع `local_backup_all_test.dart` و`notebook_cloud_backup_test.dart` و`local_transfer_backup_test.dart` و`local_ledger_store_test.dart`. المتوقع: نجاح الكل.
- [ ] **Step 6: Commit** `Back up and restore personal expenses`.

### Task 5: التذكيرات

**Files:**
- Create: `mobile/lib/features/expenses/data/expense_reminders.dart`
- Modify: `mobile/lib/core/services/push_notification_service.dart`، `mobile/lib/features/notifications/push_open_handler.dart`، `mobile/lib/main.dart`، `mobile/lib/app/router/app_routes.dart`، `auth_route_guard.dart`
- Test: `mobile/test/expense_reminders_test.dart`

**Interfaces:**
- Consumes: `ExpenseStore.books`، `ExpenseStore.changes`.
- Produces:

```dart
class ExpenseReminder {
  const ExpenseReminder(this.at, this.title, this.body);
  final DateTime at; // محلي، 09:00
  final String title, body;
}
List<ExpenseReminder> expenseReminders(List<BookMap> books, DateTime now);

// PushNotificationService
Future<List<ExpenseReminder>> Function()? expenseReminderSource;
final expensesOpened = ValueNotifier<bool>(false);
Future<void> syncExpenseReminders({bool askPermission = false});

// AppRoutes
static const String expenses = '/expenses';
```

- النصوص:

| الحالة | العنوان | النص |
|---|---|---|
| قبل الموعد بيوم | `التزام غدًا` | الأسماء، مفصولة بـ `، ` |
| يوم الموعد | `التزام اليوم` | الأسماء |
| دخل ثابت | `هل استلمت {الاسم}؟` | `سجّله ليُضاف إلى ما معك.` |

- [ ] **Step 1: اكتب الاختبارات الفاشلة.** `one notice for the bills of a day` (التزامان في يوم واحد: تذكيران لا أربعة)، `nothing for paid, cancelled or stopped bills`، `a postponed bill moves its notice`، `past times are left out` (الآن 10:00 يوم الموعد: لا شيء له)، `only the next 60 days`، `never an amount` (لا رقم من المبلغ في أي نص)، `at most 100, nearest first`، وللمسار: الاختبار الموجود `every guarded route is known to the route guard` يغطي المسار الجديد دون تعديل، والفتح دون حساب يُجرَّب في المهمة 8.
- [ ] **Step 2: تأكد من الفشل.** `$FL test --no-pub test/expense_reminders_test.dart`.
- [ ] **Step 3: نفّذ الحساب والجدولة.**
  - المعرّفات من `0x4d500000` إلى `0x4d500000 + 99`، والقناة `muthbat_expenses` باسم `تذكير الالتزامات`، والحمولة `{'type': 'expense_reminder'}`.
  - المزامنة: إلغاء كل المعلّق الذي معرّفه في هذا المدى، ثم جدولة القائمة بـ `inexactAllowWhileIdle`. النداءات متتابعة لا متوازية، ولا ترمي خطأ.
  - `askPermission` صحيحة فقط بعد إضافة خطة.
- [ ] **Step 4: اربط المواضع.**
  - `main.dart`: عيّن `expenseReminderSource`، وزامن بعد `init`، وعند كل `ExpenseStore.changes`.
  - زامن عند `signedIn` وعند `resumed`، وبعد كل واحد من موضعي `cancelAll()`.
  - `_open`: حمولة `expense_reminder` تجعل `expensesOpened` صحيحة. لا تمر بشرط رقم الإشعار والمستخدم.
  - `PushOpenHandler`: مستمع مستقل ينتظر حتى لا يكون المسار `null` أو `splash`، ثم يدفع `AppRoutes.expenses`. لا يشترط `cloudReady` ولا حسابًا. إن كان القسم مفتوحًا فلا يفتحه ثانية.
  - أضف `AppRoutes.expenses` إلى `publicRoutes`. يفتح مؤقتًا شاشة فيها عنوان `مصروفاتي` تُستكمل في المهمة 6.
- [ ] **Step 5: شغّل** الاختبار الجديد مع `route_guard_coverage_test.dart` و`notification_local_sync_test.dart`. المتوقع: نجاح الكل.
- [ ] **Step 6: Commit** `Remind about bills from the device`.

### Task 6: الشاشات

**Files:**
- Create: `expenses_screen.dart`، `expense_sheets.dart`، `recurring_screen.dart` في `mobile/lib/features/expenses/presentation/`
- Test: `mobile/test/expenses_screen_test.dart`

**Interfaces:**
- Consumes: `ExpenseStore`، `ExpenseSummary`، `FormSheet`، `ChoicePills`، `FormNote`، `HeroCard`، `EmptyStateInline`.
- Produces: `class ExpensesScreen extends StatefulWidget { const ExpensesScreen({super.key, ExpenseStore? store}); }`

- الترتيب كما في رسم التصميم: بطاقة، ثلاثة أزرار، التزاماتي، أين صرفت، العمليات.
- مفاتيح للاختبار: `expense-amount`، `expenses-available`، `expenses-spent`، `due-<id>`.

- [ ] **Step 1: اكتب الاختبارات الفاشلة** على 390×844.

| الاختبار | التحقق |
|---|---|
| `the first expense needs no setup` | فتح، `مصروف`، مبلغ، `حفظ`: يظهر `صرفت هذا الشهر` والمبلغ، ولا يظهر `المتاح للصرف` |
| `writing what you have shows what is left` | بعد الرصيد تظهر `expenses-available` بالقيمة الصحيحة |
| `the first income asks what you have now` | تظهر نافذة `كم معك الآن؟` مع `اكتبه شاملًا هذا الدخل`، وتخطيها يحفظ الدخل دون رصيد |
| `paying a bill` | `دفعت` ثم `حفظ`: علامة مدفوع وتاريخه، والمحجوز ينقص |
| `paying less asks if it is done` | يظهر `هل اكتمل الالتزام؟` |
| `a bill whose day passed asks about this month` | يظهر `هل دفعت التزام هذا الشهر؟` |
| `two quick taps save once` | ضغطتان على `حفظ` قبل `pump`: عملية واحدة |
| `the currency switch shows only when needed` | عملة واحدة: لا مبدّل. اثنتان: يظهر |
| `a past month shows only spent and income` | السهم السابق: لا متاح ولا محجوز |
| `two books can both be opened` | سجلان للجهاز: قائمة اختيار، وكل اختيار يعرض أرقامه |
| `a damaged book says so` | رسالة `تعذر فتح مصروفاتك. دفتر الديون لم يتأثر.` وزر إعادة |
| `large text does not overflow` | `textScaler` 1.5: `takeException()` هو `null` |

- [ ] **Step 2: تأكد من الفشل.** `$FL test --no-pub test/expenses_screen_test.dart`.
- [ ] **Step 3: نفّذ الشاشات.** `requestId` يُولَّد مرة عند فتح النافذة. الحفظ يعطّل الزر. الشاشة تستمع إلى `ExpenseStore.changes`، وتعيد حساب «اليوم» عند العودة إلى التطبيق. الحذف وحذف البيانات بتأكيد. «المزيد»: `صرف عملة`، `ضبط ما معك`، `بداية الشهر`، `حذف بيانات مصروفاتي`. إذا رُفضت الإشعارات ووُجد التزام تظهر `FormNote`: `الإشعارات مغلقة، فلن يصلك تذكير. فعّلها من إعدادات الهاتف.`
- [ ] **Step 4: شغّل الاختبار.** المتوقع: نجاح الكل.
- [ ] **Step 5: Commit** `Add the personal expenses screens`.

### Task 7: الدخول من الدفتر ومساحاتي

**Files:**
- Create: `mobile/lib/features/expenses/presentation/expenses_card.dart`
- Modify: `local_ledger_screen.dart`، `workspaces_screen.dart`
- Test: `mobile/test/expenses_entry_test.dart`

**Interfaces:**
- Produces: `class ExpensesCard extends StatefulWidget { const ExpensesCard({super.key, ExpenseStore? store}); }`

- [ ] **Step 1: اكتب الاختبارات الفاشلة.** البطاقة تظهر في: دفتر محلي، ودفتر منقول، وحالة عدم وجود دفتر، ومساحاتي. دون سجل: `سجّل مصروفاتك والتزاماتك الشهرية`. مع سجل دون رصيد: `صرفت هذا الشهر`. مع رصيد: `المتاح للصرف`. سجل تالف: البطاقة بلا رقم ولا يتأثر الدفتر. وتسجيل دين لا يغيّر أي رقم فيها.
- [ ] **Step 2: تأكد من الفشل.** `$FL test --no-pub test/expenses_entry_test.dart`.
- [ ] **Step 3: نفّذ.** مكانها في الدفتر بعد `ServiceGrid` وقبل بطاقة النقل. في نافذة «تفعيل الحفظ السحابي»، إذا وُجد سجل للجهاز، أضف: `مصروفاتك الشخصية لا تنتقل إلى المتجر. ستبقى على هذا الهاتف وتظهر لك وأنت داخل بحسابك فقط.` إذا كان للحساب سجل أصلًا فالنص: `مصروفاتك الشخصية لا تنتقل إلى المتجر، وتبقى على هذا الهاتف كما هي.`
- [ ] **Step 4: شغّل** الاختبار مع `local_ledger_ui_test.dart` و`workspace_local_access_test.dart`. المتوقع: نجاح الكل.
- [ ] **Step 5: Commit** `Open personal expenses from the notebook`.

### Task 8: الفحص الكامل والتجربة

- [ ] **Step 1:** `$DA analyze lib test` دون ملاحظات، و`$DA format --output=none --set-exit-if-changed` على الملفات المضافة والمعدلة.
- [ ] **Step 2:** كل اختبارات التطبيق على نصفين متوازيين. ما يفشل بمهلة زمنية (`login_latency_test`، نسخة كلمة المرور) يُعاد وحده قبل الحكم عليه.
- [ ] **Step 3:** على الجوال، في نسخة الاختبار: تحديث فوق نسخة قديمة فيها ديون، ثم التأكد أن الأرصدة كما هي وأن تذكير النسخ لم يظهر بسبب التحديث وحده.
- [ ] **Step 4:** على الجوال: تذكير يصل فعلًا، ويفتح القسم والتطبيق مغلق، ومع قفل التطبيق، ودون حساب، وبعد إعادة تشغيل الهاتف، وبعد تسجيل الخروج. لا مبلغ على شاشة القفل.
- [ ] **Step 5:** نسخة من هاتف واستعادتها على آخر، ثم استعادتها على إصدار قديم من التطبيق: الديون تعود ولا يظهر خطأ.
- [ ] **Step 6:** حدّث `D:\muthbat\docs\muthbat-support-knowledge-ar.txt` (ملف محلي خارج Git) وصفحة الخصوصية لتذكر المصروفات والنسخ السحابي لها. اعرض النصين على المالك قبل النشر.
- [ ] **Step 7:** افتح طلب الدمج، واذكر فيه ما جُرّب وما لم يُجرّب.
