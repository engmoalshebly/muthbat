# خطة تنفيذ «الأساس اليومي» لمصروفات المتجر

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** صفحة «المصروفات والدخل» في حساب التاجر تسمح بتعديل العملية، وتحمل المستفيد وصورة الفاتورة واسم المسجِّل، وفيها بحث وتصفية وملخص ومقارنة بالشهر السابق.

**Architecture:** الخادم يصحّح العملية في دالة ذرّية واحدة (قيد عكسي + بديل مربوط)، والصورة في مخزن المرفقات الموجود بنوع كيان جديد. التطبيق يكتب كل شيء في جدوله المحلي `store_cash_entries` أولًا ثم يرفع في `StoreCashRepository._flush`. الحساب (مجاميع، مقارنة، بحث) في ملف دوال خالصة تُختبر دون واجهة.

**Tech Stack:** Supabase (Postgres، pgTAP، Edge Functions بـDeno)، Flutter 3.38.9، sqflite_sqlcipher، Riverpod.

**Spec:** `docs/superpowers/specs/2026-12-28-store-expense-basics-design.md`. اقرأها كاملة قبل أي مهمة.

## Global Constraints

- الفرع `feat/store-expense-basics` في `D:\muthbat-wt\store-expenses`. لا دفع ولا PR ولا تطبيق هجرة ولا نشر دالة دون إذن صاحب المشروع لكل خطوة. لا كتابة تحت `debt-ledger-supabase/deploy/production`.
- لا Docker. اختبار الخادم بتشغيل يلغي نفسه على التجريبي (`begin; … raise exception; rollback`) بدور `authenticated` للدوال التي يناديها المستخدم، ثم CI.
- القيد المرحَّل لا يُعدَّل. كل تعديل، ولو نصيًّا، قيد عكسي وبديل.
- الكاشير لا يعدّل ولا يلغي ما وصل الخادم. يضيف صورة لعمليته التي لا صورة لها فقط.
- التطبيق القديم (0.2.29) يبقى يعمل بعد الهجرة، والتطبيق الجديد يبقى يعمل قبلها (كل شيء ينتظر على الجهاز).
- المبالغ `Money` بالوحدات الصغرى، لا `double` في الحساب.
- المستفيد حتى 80 حرفًا. السبب والملاحظة حتى 300. صورة واحدة لكل عملية.
- نصوص الواجهة عربية بأسلوب الصفحة الحالية. رسائل الإيداع (commit) إنجليزية.

## قرارات لم تحسمها الوثيقة

1. `record_store_cash_entry` القديمة تُحذف وتُنشأ بالتوقيع نفسه مع `p_payee text default null, p_has_receipt boolean default false` في آخره؛ نداء التطبيق القديم بالأسماء يبقى صالحًا.
2. `server_id` المحلي يُملأ من نتيجة دالة التسجيل والتعديل ومن `id` في القراءة.
3. اقتراحات المستفيد: أحدث 8 أسماء مختلفة من الجدول المحلي للمتجر نفسه والنوع (مصروف/دخل) نفسه، تبدأ بما كُتب.
4. نسبة المقارنة تُقرَّب لأقرب عدد صحيح؛ فوق 999% تُعرض «+999%».
5. الأصل المعدَّل يُخزَّن محليًا `voided=1` مع `amended=1`، فتبقى `counts` صحيحة دون تغيير.

## Review Focus

1. تعديل دون إنترنت ثم قراءة من الخادم قبل الرفع: البديل المعلّق والأصل المعلَّم يجب أن يبقيا (مهمة 4).
2. الخادم يرفض التعديل (فترة مقفلة، أو أُلغي الأصل من جهاز آخر): يعود الأصل إلى المجاميع ولا يُحسب المبلغ مرتين (مهمة 4).
3. صورة حُذف ملفها من الجهاز قبل الرفع: العملية تبقى مرفوعة والصورة «مرفوضة» بسبب واضح (مهمة 5).
4. إعادة نداء التعديل بعد انقطاع وسط الطلب: لا قيدان عكسيان ولا بديلان (مهمة 1).
5. بحث بأرقام عربية (١٥٠٠٠) أو بفواصل (15,000): يجد المبلغ 15000 (مهمة 6).

---

### Task 1: الخادم: الأعمدة والتسجيل والتعديل والصلاحيات

**Files:**
- Create: `debt-ledger-supabase/supabase/migrations/20261229110000_store_cash_basics.sql`
- Create: `debt-ledger-supabase/supabase/tests/database/077_store_cash_basics.sql`
- المرجع: `…/migrations/20261224140000_store_cash_entries.sql`، `…/20261226150000_payment_notices.sql` (السطور 58-60 وأعمدة الإيصال)، `…/20261222220000_rls_speed.sql:93` (`files_select_allowed`)، `…/202607120004_storage_realtime.sql` (~83).

**Interfaces (Produces):**
- أعمدة `store_cash_entries`: `payee text check (char_length(payee) <= 80)`, `created_by_name text`, `replaces_entry_id uuid references store_cash_entries(id)` (فهرس فريد جزئي حيث ليس فارغًا), `has_receipt boolean not null default false`, `receipt_file_id uuid references files(id)`, `amend_reason text check (char_length(amend_reason) <= 300)`.
- `public.record_store_cash_entry(p_business_id uuid, p_kind text, p_category text, p_amount numeric, p_currency_code text, p_payment_method text, p_note text, p_entry_date date, p_client_request_id uuid, p_payee text default null, p_has_receipt boolean default false) returns uuid`
- `public.amend_store_cash_entry(p_business_id uuid, p_client_request_id uuid, p_new_client_request_id uuid, p_category text, p_amount numeric, p_currency_code text, p_payment_method text, p_note text, p_payee text, p_entry_date date, p_receipt text, p_reason text default null) returns uuid` (معرّف البديل). `p_receipt` ∈ `keep|replace|none`.
- `public.clear_store_cash_receipt(p_business_id uuid, p_client_request_id uuid) returns void`
- أخطاء: أصل ملغى أو معدَّل → `P0001` (الرمز الافتراضي، لا `40001` حتى لا يُعاد الطلب) برسالة `Entry is already cancelled`؛ غير مسؤول → `42501` `Not authorized`؛ غير موجود → `P0002`.
- `upload_sessions_entity_type_check` يقبل `store_cash_entry`.

- [ ] **Step 1:** اكتب `077_store_cash_basics.sql` على نمط `067` (المتجر والأدوار نفسها) بهذه التأكيدات:
  - النداء القديم بتسعة وسائط مسمّاة ينجح، و`created_by_name` يُملأ من `invited_name` ثم `display_name`.
  - `p_payee` من 81 حرفًا يُرفض؛ من 80 يُقبل.
  - التعديل من المالك: الأصل `voided_at` غير فارغ، البديل `replaces_entry_id = الأصل`، مجموع قيود المتجر في حساب المصروف = مبلغ البديل فقط، والبديل يحمل `created_by_user_id` و`created_by_name` للأصل.
  - التعديل بتغيير النوع من `rent` إلى `goods` ينقل المبلغ بين الحسابين 5200 و5000.
  - إعادة النداء بالمعرّف الجديد نفسه تعيد المعرّف نفسه ولا تزيد عدد الصفوف ولا القيود.
  - تعديل أصل معدَّل أو ملغى → `P0001`. الكاشير → `42501`. عضو أُزيل → `42501`.
  - أصل في فترة مقفلة مع تاريخ غير متغير → يُرفض برسالة تحوي `period is closed` ولا يتغير الأصل؛ مع تاريخ في فترة مفتوحة → ينجح والقيد العكسي بتاريخ اليوم.
  - `p_receipt='keep'` ينسخ `receipt_file_id`؛ `'replace'` يترك `has_receipt=true` والملف فارغًا؛ `'none'` يجعل `has_receipt=false`؛ قيمة أخرى → `22023`.
  - `clear_store_cash_receipt`: من المسجِّل ينجح حين الملف فارغ؛ لا يفعل شيئًا حين الملف موجود؛ من كاشير آخر → `42501`.
  - الكاشير لا يقرأ صف `files` لعملية غيره، ويقرأ صف عمليته؛ المحاسب يقرأ الاثنين؛ ملف `ledger_entry` يبقى مقروءًا لكل عضو كما كان.
- [ ] **Step 2:** اكتب الهجرة: الأعمدة، ملء `created_by_name` للصفوف القديمة، حذف وإنشاء `record_store_cash_entry`، `amend_store_cash_entry` (قفل استشاري على المعرّف الجديد، ثم قفل صف الأصل `for update`، منطق الإلغاء من `void_store_cash_entry` والتحقق من `record_store_cash_entry`؛ استخرج المشترك في دالتين خاصتين `private.` إن لزم دون تغيير سلوك الدالتين الحاليتين)، `clear_store_cash_receipt`، قيد `upload_sessions`، وتضييق `files_select_allowed` وسياسة التخزين: ملف يشير إليه `store_cash_entries.receipt_file_id` يُقرأ فقط ممن تسمح له `store_cash_entries_select`. الصلاحيات: `revoke all … from public, anon, authenticated` ثم `grant execute … to authenticated`، كما في 20261224140000.
- [ ] **Step 3:** تحقق: تشغيل يلغي نفسه على التجريبي للهجرة مع `076` ثم `067` (طريقة `staging-access-method`: ملف واحد لكل طلب، النتائج في جدول مؤقت، `raise exception` في الآخر). المتوقع: صفر إخفاقات في الملفين. **هذا قراءة فقط على التجريبي ولا يطبّق شيئًا؛ إن تعذّر الوصول فسجّل ذلك ولا تدّعِ النجاح.**
- [ ] **Step 4:** Commit: `Add amendment, payee and receipt to store cash entries`

### Task 2: دالتا رفع المرفقات

**Files:**
- Modify: `debt-ledger-supabase/supabase/functions/signed-document-upload/index.ts` (السطر 8 النوع، `entityBusinessId`، `canAttachToEntity`، قائمة الأنواع ~83)
- Modify: `debt-ledger-supabase/supabase/functions/finalize-document-upload/index.ts` (`canAttachToEntity` ~42، البحث عن المتجر ~102، الربط ~127)
- Test: ملف اختبار جديد بجوار اختبارات الدوال الحالية تحت `debt-ledger-supabase/supabase/functions/tests/`، على نمط أقرب اختبار موجود.

**Interfaces:**
- Consumes: أعمدة `receipt_file_id`, `has_receipt`, `created_by_user_id`, `voided_at` من مهمة 1.
- Produces: `entityType: "store_cash_entry"`، و`entityId` = `store_cash_entries.id` (معرّف الخادم لا `client_request_id`).

- [ ] **Step 1:** اختبارات (تفشل أولًا): المسجِّل الكاشير يرفق لعمليته؛ مسؤول يرفق لعملية غيره؛ كاشير آخر → 403؛ عملية لها `receipt_file_id` → 403؛ عملية ملغاة → 403؛ الإتمام يكتب `receipt_file_id` ويجعل `has_receipt=true` حين الملف فارغ فقط، و`files.business_id` = متجر العملية و`customer_id` فارغ.
- [ ] **Step 2:** نفّذ الفرع الجديد في الدالتين. لا تغيّر سلوك الأنواع الثلاثة الحالية، والنوع المجهول يبقى مرفوضًا بـ422.
- [ ] **Step 3:** شغّل اختبارات الدوال كما تُشغَّل الحالية (README المجلد؛ Node المحلي في `D:\muthbat\.local\tools\node-v26.15.1-win-x64` إن كانت تعمل به، وإلا تُترك لـCI ويُذكر ذلك). المتوقع: كلها تنجح.
- [ ] **Step 4:** Commit: `Let store cash entries carry a receipt file`

### Task 3: التطبيق: الأعمدة المحلية والنموذج والتسجيل والقراءة

**Files:**
- Modify: `mobile/lib/features/store_cash/data/store_cash_entry.dart`
- Modify: `mobile/lib/features/store_cash/data/store_cash_repository.dart`
- Test: `mobile/test/store_cash_test.dart`

**Interfaces (Produces):**
- أعمدة محلية تُضاف في `StoreCashRepository.createTable` إن لم توجد (`PRAGMA table_info`): `payee TEXT`, `created_by_name TEXT`, `server_id TEXT`, `replaces_request_id TEXT`, `amend_reason TEXT`, `amended INTEGER NOT NULL DEFAULT 0`, `amend_pending INTEGER NOT NULL DEFAULT 0`, `has_receipt INTEGER NOT NULL DEFAULT 0`, `receipt_file_id TEXT`, `receipt_path TEXT`, `receipt_state TEXT NOT NULL DEFAULT 'none'`, `receipt_error TEXT`.
- `enum ReceiptState { none, pending, uploaded, refused }`
- `StoreCashEntry` يزيد: `String payee`, `String? createdByName`, `String? serverId`, `String? replacesRequestId`, `String? amendReason`, `bool amended`, `bool amendPending`, `bool hasReceipt`, `String? receiptFileId`, `String? receiptPath`, `ReceiptState receiptState`, `String? receiptError`.
  - `counts` = غير ملغاة، لا إلغاء معلّق، لا تعديل معلّق، غير مرفوضة.
  - `unsent` يشمل `amendPending` و`receiptState == pending || refused`.
- `StoreCashRepository.add(...)` يزيد `String payee = ''` و`String? receiptPath` (مسار دائم سبق حفظه).
- `Future<List<String>> payees(String owner, String businessId, CashEntryKind kind, {String prefix = ''})`
- `_send` يرسل `p_payee` و`p_has_receipt` ويحفظ `server_id` من نتيجة الدالة.

- [ ] **Step 1:** اختبارات تفشل:
  - `a table from an older version gains the new columns and keeps its rows`
  - `payee and receipt flag are sent with the entry, and the server id is kept`
  - `reading from the server keeps a waiting receipt path and its state`
  - `the recorder's name and the payee are read from the server`
  - `payees are suggested newest first, without repeats, for the same kind`
- [ ] **Step 2:** نفّذ. في `pull`: أضف `payee,created_by_name,replaces_entry_id,has_receipt,receipt_file_id,amend_reason` إلى `select`، واحمل من الصف المحلي `receipt_path`, `receipt_state`, `receipt_error`, `amend_pending` كما يُحمل `void_pending`. `replaces_entry_id` (معرّف خادم) يُحوَّل إلى `replaces_request_id` بالبحث عن `server_id` محليًا؛ الأصل الذي يشير إليه بديل يُعلَّم `amended=1`. خادم بلا الأعمدة الجديدة (`42703`/`PGRST204`) يُعامل كـ`_notOnServerYet`: يُعاد الطلب بأعمدة النسخة القديمة.
- [ ] **Step 3:** `flutter test test/store_cash_test.dart test/store_roles_test.dart` من `mobile/`. المتوقع: الكل ينجح، القديم والجديد.
- [ ] **Step 4:** Commit: `Keep payee, recorder and receipt state of cash entries on the device`

### Task 4: التطبيق: التعديل محليًا ورفعه

**Files:**
- Modify: `mobile/lib/features/store_cash/data/store_cash_repository.dart`
- Test: `mobile/test/store_cash_test.dart`

**Interfaces:**
- Consumes: أعمدة ونموذج مهمة 3، دالة `amend_store_cash_entry` من مهمة 1.
- Produces:
  - `enum ReceiptChange { keep, replace, none }`
  - `Future<String> amend(String owner, String requestId, {required String category, required Money amount, required String currency, required String paymentMethod, required DateTime date, String note = '', String payee = '', ReceiptChange receipt = ReceiptChange.keep, String? receiptPath, String reason = ''})`: يعيد معرّف الصف الساري بعد التعديل (نفسه إن عُدّل في مكانه، وإلا معرّف البديل). يرمي `StateError('not_amendable')` لأصل ملغى، أو له إلغاء أو تعديل معلّق.
  - `Future<StoreCashEntry?> replacementOf(String owner, String requestId)` و`Future<StoreCashEntry?> originalOf(String owner, String requestId)`.
  - `cashErrorText` يزيد: `'Entry is already cancelled'` → «أُلغيت هذه العملية أو عُدّلت من جهاز آخر. حدّث الصفحة.»

- [ ] **Step 1:** اختبارات تفشل:
  - `an unsent entry is corrected in place` (صف واحد، لا بديل)
  - `a refused entry is corrected in place and waits to be sent again`
  - `correcting a sent entry counts the replacement at once and not the original`
  - `the correction is sent once, and the original becomes amended` (يُنادى `amend_store_cash_entry` مرة بـ`p_new_client_request_id` = معرّف البديل)
  - `a refused correction brings the original back and keeps the replacement with its reason`
  - `reading from the server before the correction is sent keeps both rows as they are`
  - `a correction that was cut off is sent again with the same ids`
  - `an entry with a waiting cancellation cannot be corrected`
  - `removing a refused replacement leaves the original in force`
- [ ] **Step 2:** نفّذ. البديل المعلّق صف `status='pending'` مع `replaces_request_id`؛ الأصل `amend_pending=1`. في `_flush` البديل الذي له `replaces_request_id` يُرسل بدالة التعديل لا التسجيل. عند النجاح: الأصل `voided=1, amended=1, amend_pending=0`، والبديل `synced` مع `server_id`. عند رفض دائم: الأصل `amend_pending=0`، والبديل `refused` بسببه. `remove` لبديل مرفوض أو لم يُرسل يعيد `amend_pending=0` للأصل. `unsentCount` يعدّ `amend_pending=1`.
- [ ] **Step 3:** `flutter test test/store_cash_test.dart`. المتوقع: الكل ينجح.
- [ ] **Step 4:** Commit: `Correct a store cash entry offline and send it as one amendment`

### Task 5: التطبيق: صورة الفاتورة

**Files:**
- Modify: `mobile/lib/features/store_cash/data/store_cash_repository.dart`
- Modify: `mobile/lib/core/database/app_database.dart` (`pruneOrphanAttachments` ~3825)
- Create: `mobile/lib/features/store_cash/data/cash_receipt_repository.dart`
- Test: `mobile/test/store_cash_test.dart`، و`mobile/test/store_cash_receipt_test.dart` (جديد، على نمط `payment_notice_outbox_test.dart` في تزييف دالتي الرفع)

**Interfaces:**
- Consumes: `uploadDocument(client, {entityType, entityId, path, …})` من `core/sync/document_upload.dart`؛ `persistAttachment` / `deleteStoredAttachment` / `saveDownloadedAttachment` من `AppDatabase`؛ `server_id` من مهمة 3.
- Produces:
  - `Future<void> attachReceipt(String owner, String requestId, String path)`: لعملية بلا صورة فقط؛ يحفظ نسخة دائمة ويجعل `receipt_state='pending'`.
  - `Future<void> dropReceipt(String owner, String requestId)`: لصورة `pending` أو `refused` لم تُرفع؛ يحذف الملف المحلي، وإن كانت العملية مرفوعة يضع علامة تُنادى بها `clear_store_cash_receipt` في الرفع التالي.
  - `Future<void> retryReceipt(String owner, String requestId)`
  - `CashReceiptRepository.load(StoreCashEntry entry) -> Future<File?>`: الملف المحلي، وإلا تنزيل عبر `files` + رابط موقّع ثم حفظه.
  - أسباب الرفض بالعربية: 402 «امتلأت مساحة التخزين في خطة المتجر.»، 413/422 «الصورة أكبر من 10 ميغابايت أو نوعها غير مدعوم.»، ملف مفقود «لم تعد الصورة موجودة على هذا الجهاز. اختر صورة أخرى.»، 403 «لا يُسمح بإرفاق صورة لهذه العملية.»

- [ ] **Step 1:** اختبارات تفشل:
  - `the receipt is uploaded after the entry is accepted, in the same run`
  - `a failed upload leaves the entry sent and the receipt waiting`
  - `a refused receipt says why, and can be tried again or dropped`
  - `dropping a refused receipt tells the server not to expect one`
  - `a receipt whose file is gone is refused, and the entry stays`
  - `a correction with a new photo uploads it to the replacement`
  - `a correction that keeps the photo uploads nothing`
  - `cleaning up attachments keeps a cash receipt that waits or is shown` (يستدعي `pruneOrphanAttachments`)
  - `cleaning up works when the cash table does not exist yet`
  - `a waiting receipt counts as unsent`
  - `a photo can be added later to a sent entry without one`
- [ ] **Step 2:** نفّذ. الرفع في `_send` بعد نجاح التسجيل/التعديل وبعد أي إلغاء؛ عملية `synced` لها `receipt_state='pending'` تدخل استعلام `_flush`. أخطاء الاتصال تُبقي `pending` دون زيادة محاولات.
- [ ] **Step 3:** `flutter test test/store_cash_test.dart test/store_cash_receipt_test.dart`. المتوقع: الكل ينجح.
- [ ] **Step 4:** Commit: `Attach a receipt photo to a store cash entry`

### Task 6: الحساب: المجاميع والمقارنة والبحث

**Files:**
- Create: `mobile/lib/features/store_cash/data/store_cash_summary.dart`
- Test: `mobile/test/store_cash_summary_test.dart`

**Interfaces (Produces):** دوال خالصة، لا قاعدة بيانات ولا واجهة.
- `class CashFilter { final DateTime month; final String currency; final CashEntryKind? kind; final String? category; final String? paymentMethod; final String query; final bool showCancelled; }`
- `class CashMonthSummary { final int expenses, income; final int? expensesChangePercent, incomeChangePercent; final List<(String category, int minor, int percent)> expenseCategories; }`
- `CashMonthSummary summarizeMonth(Iterable<StoreCashEntry> all, DateTime month, String currency)`: من العمليات التي `counts` فقط؛ النسبة `null` حين الشهر السابق صفر؛ تُقرَّب لعدد صحيح وتُحدّ عند ±999.
- `List<StoreCashEntry> filterEntries(Iterable<StoreCashEntry> all, CashFilter filter)`: الملغاة والمعدَّلة تُحذف ما لم يكن `showCancelled`، إلا ما كان `unsent`.
- `bool matchesQuery(StoreCashEntry e, String query)`: في الملاحظة والمستفيد واسم النوع العربي والمبلغ؛ يتجاهل حالة الأحرف والتشكيل، ويحوّل الأرقام العربية-الهندية إلى لاتينية ويحذف الفواصل والمسافات من الطرفين عند مقارنة المبلغ.
- `List<(DateTime day, int expenses, int income, List<StoreCashEntry> entries)> groupByDay(List<StoreCashEntry> shown)`: الأحدث أولًا؛ المجاميع مما `counts` فقط.

- [ ] **Step 1:** اختبارات تفشل، بقيم ثابتة:
  - مصروفات ديسمبر 185000 ونوفمبر 165179 → `+12`؛ دخل 240000 مقابل 252632 → `-5`.
  - الشهر السابق صفر → `null`. من 1 إلى 100000 → `999`.
  - يناير يقارن بديسمبر السنة السابقة.
  - عملات مختلفة لا تختلط.
  - الأنواع مرتبة بالحجم ومجموع النسب 100 (الباقي من التقريب للأكبر).
  - عملية ملغاة أو لها تعديل معلّق لا تدخل المجموع؛ بديلها يدخل.
  - `matchesQuery`: `١٥٠٠٠` و`15,000` و`15000` تجد 15000؛ «كهربا» تجد نوع «كهرباء وماء واتصالات»؛ «مؤسسة» تجد المستفيد؛ نص فارغ يجد الكل.
  - التصفية بالنوع وطريقة الدفع والنوعية معًا.
  - `groupByDay`: مجموع اليوم لا يشمل الملغاة حتى حين تُعرض.
- [ ] **Step 2:** نفّذ.
- [ ] **Step 3:** `flutter test test/store_cash_summary_test.dart`. المتوقع: الكل ينجح.
- [ ] **Step 4:** Commit: `Work out month totals, comparison and search for store cash`

### Task 7: الواجهة: نموذج التسجيل والتعديل

**Files:**
- Modify: `mobile/lib/features/store_cash/presentation/cash_entry_sheet.dart`
- Modify (إن لزم لعرض صورة موجودة): `mobile/lib/features/merchant/presentation/widgets/attachment_picker_widget.dart`
- Test: `mobile/test/store_cash_test.dart` (اختبارات الواجهة الموجودة فيه)

**Interfaces:**
- Consumes: `add`, `amend`, `payees`, `ReceiptChange`, `persistAttachment`.
- Produces: `CashEntrySheet({…, StoreCashEntry? editing})`. يعيد معرّف الصف الساري كما اليوم، و`null` عند الإلغاء أو الحفظ دون تغيير.

- [ ] **Step 1:** اختبارات واجهة تفشل:
  - `the form takes a payee and suggests earlier ones`
  - `income asks «من (اختياري)» instead of «المستفيد (اختياري)»`
  - `editing opens filled, hides the kind switch and asks for a reason`
  - `saving an edit with nothing changed closes without a new row`
  - `removing the photo while editing sends ReceiptChange.none`
- [ ] **Step 2:** نفّذ. العناوين: «تعديل مصروف» / «تعديل دخل نقدي»؛ حقل «سبب التعديل (اختياري)» بحد 300؛ «صورة الفاتورة (اختياري)» بالمكوّن الموجود. عملية مرفوعة تاريخها أقدم من حدّ منتقي التاريخ تفتح بتاريخها.
- [ ] **Step 3:** `flutter test test/store_cash_test.dart`. المتوقع: الكل ينجح.
- [ ] **Step 4:** Commit: `Take a payee and a receipt photo in the cash entry form, and edit with it`

### Task 8: الواجهة: تفاصيل العملية

**Files:**
- Modify: `mobile/lib/features/store_cash/presentation/store_cash_screen.dart` (`_EntryDetails`, `_open`, `_EntryAction`)
- Create: `mobile/lib/shared/widgets/photo_viewer.dart` (العارض ملء الشاشة، مستخرج من `entry_attachment_section.dart` ~232 ويستعمله الملفان)
- Modify: `mobile/lib/features/merchant/presentation/widgets/entry_attachment_section.dart`
- Test: `mobile/test/store_cash_test.dart`

**Interfaces:**
- Consumes: `CashReceiptRepository.load`, `attachReceipt`, `retryReceipt`, `dropReceipt`, `replacementOf`, `originalOf`, `CashEntrySheet(editing:)`.
- Produces: `PhotoViewer.open(BuildContext, File)`.

- [ ] **Step 1:** اختبارات واجهة تفشل:
  - `a keeper is offered to edit a sent entry, a cashier is not`
  - `a cashier can edit and delete an entry that was not sent`
  - `the details name who recorded it for a keeper, and «أنت» for one's own`
  - `an amended entry says «عُدّلت» and opens its replacement`
  - `a replacement shows what changed and the reason`
  - `a sent entry without a photo offers «إضافة صورة الفاتورة» to its recorder`
  - `a refused photo shows why, with «إعادة المحاولة» and «إزالة الصورة»`
- [ ] **Step 2:** نفّذ. «قبل ← بعد» لكل حقل تغيّر فقط (المبلغ، النوع، التاريخ، طريقة الدفع، المستفيد، الملاحظة، الصورة). زر «تعديل» لمن `canCancel` في عملية سارية بلا إلغاء أو تعديل معلّق. بعد الحفظ `_tell(id, done: 'عُدّلت العملية.')`. ملاحظة الكاشير الحالية تبقى.
- [ ] **Step 3:** `flutter test test/store_cash_test.dart` ثم اختبارات شاشة قيود العميل التي تستعمل عارض المرفقات. المتوقع: الكل ينجح.
- [ ] **Step 4:** Commit: `Show payee, recorder, photo and corrections in cash entry details`

### Task 9: الواجهة: صفحة «المصروفات والدخل»

**Files:**
- Modify: `mobile/lib/features/store_cash/presentation/store_cash_screen.dart` (`_list`, `_tile`)
- Test: `mobile/test/store_cash_test.dart`

**Interfaces:**
- Consumes: `summarizeMonth`, `filterEntries`, `groupByDay`, `CashFilter` من مهمة 6.

- [ ] **Step 1:** اختبارات واجهة تفشل:
  - `the month shows its change against the month before` («▲ 12% عن نوفمبر» بلون `debtRed` للمصروف، و«▼ 5%» للدخل)
  - `no comparison is shown when the month before is empty`
  - `searching narrows the list and says when nothing matches` («لا توجد عمليات مطابقة» مع زر «مسح البحث»)
  - `tapping a category in the summary filters by it, and tapping again clears`
  - `each day shows its total`
  - `a row shows the payee, the payment method and a mark for a photo`
  - `cancelled and amended entries are hidden until asked for` («إظهار الملغاة والمعدَّلة»)
  - `a cashier sees the summary of their own entries only`
- [ ] **Step 2:** نفّذ. حقل البحث على نمط `merchant_home_screen.dart` ~1445 (تأخير 300 مللي ثانية، زر مسح). التصفية: «النوع» و«طريقة الدفع» بقائمتين منسدلتين بجوار البحث، مع `SegmentedPills` الحالية. بطاقة «أين ذهبت المصروفات» قابلة للطي، تظهر حين يوجد مصروف في الشهر. تغيير الشهر أو العملة يمسح تصفية النوع ولا يمسح البحث. مجموعة «تحتاج انتباهك من فترات أخرى» تبقى.
- [ ] **Step 3:** `flutter test test/store_cash_test.dart`. المتوقع: الكل ينجح.
- [ ] **Step 4:** Commit: `Add search, filters, a category summary and day totals to store cash`

### Task 10: التحقق الكامل والتسليم

**Files:**
- Modify: `docs/muthbat-support-knowledge-ar.txt` (فقرات المصروفات: التعديل، المستفيد، صورة الفاتورة، البحث؛ سطر فارغ واحد بين الفقرات)

- [ ] **Step 1:** من `mobile/`: `flutter analyze` (المتوقع: لا مشاكل جديدة) ثم `flutter test` كاملًا (المتوقع: الكل ينجح؛ سجّل العدد).
- [ ] **Step 2:** أعد التشغيل الذي يلغي نفسه على التجريبي للهجرة مع `067` و`076` وأي ملف pgTAP يذكر `files` أو `upload_sessions` أو `journal_entries`. المتوقع: صفر إخفاقات.
- [ ] **Step 3:** حدّث نص الدعم. Commit: `Describe the new store cash features for support`
- [ ] **Step 4:** مراجعة الفرع كله مقابل الوثيقة و«ما يُعد فشلًا» فيها، ثم تقرير لصاحب المشروع: ما اكتمل، ما لم يُتحقق منه، وما ينتظر إذنه (الدفع، PR، الهجرة والدالتان على التجريبي ثم الإنتاج، تجربة على الهاتف، الإصدار، نشر نص الدعم في Darai).
