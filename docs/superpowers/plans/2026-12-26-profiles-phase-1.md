# خطة تنفيذ البروفايلين (المرحلة الأولى)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** صفحة بروفايل للزبون عند التاجر، وصفحة بروفايل للمتجر عند الزبون، وطلب ربط أوضح، مع إذن الزبون قبل ظهور صورته ومدينته واسم حسابه.

**Architecture:** إذن الزبون محفوظ في جدول خاص على الخادم، ولا تُقرأ بياناته إلا عبر دالة تتحقق من الربط والإذن. أرقام بروفايل الزبون (المتأخر، آخر سداد، الاعتراضات) تُحسب على الجهاز من القيود المحفوظة، فتعمل دون إنترنت. كل صفحة جديدة في ملف مستقل، وتُفتح من الشاشات الحالية بتعديل صغير.

**Tech Stack:** Flutter 3.38.9، Riverpod، SQLCipher، Supabase (Postgres، RLS، Storage)، pgTAP.

**Spec:** `docs/superpowers/specs/2026-12-26-profiles-and-ratings-design.md`، القسم 4، والأجزاء المتعلقة به من 7 و9 و10.

## Global Constraints

- العمل في مجلد جديد من `origin/main` باسم الفرع `feat/profiles`. لا يُلمس `D:\muthbat` ولا `D:\muthbat-wt\assistant`.
- لا Docker على هذا الجهاز بأي شكل. اختبار الخادم بتشغيل تجريبي يلغي نفسه على بيئة الاختبار، ثم في CI.
- الخادم قبل التطبيق. النشر على بيئة الاختبار أو الإنتاج، والدفع، وفتح PR: بموافقة صاحب المشروع لكل خطوة.
- الصورة والمدينة واسم الحساب: **للمربوط الذي سمح بذلك فقط**، غير المؤرشف، والخادم هو من يطبق ذلك.
- المربوطون من قبل: مطفأ حتى يفعّلوه. الرفض لا يمنع استخدام التطبيق. الإعداد واحد لكل المتاجر.
- كل عملة على حدة، ولا تُجمع عملتان. الحقل الفارغ لا يظهر.
- لا تقييم من أي نوع في هذه المرحلة، ولا زر لإلغاء الربط.
- النصوص بالعربية وبمكونات التصميم الموجودة (`AppColors`, `AppTypography`, `AccountOption`, `TopNotice`).
- اختبارات Flutter بـ `D:\muthbat\.local\flutter-3.38.9\bin\flutter.bat`، من مجلد `mobile`. يُكتب أدناه `flutter`.

## قرارات تختلف عن نص التصميم

1. **المتأخر لكل عملة يُحسب على الجهاز** بدل إضافته إلى المزامنة. كل القيود وتواريخ استحقاقها موجودة محليًا. النتيجة نفسها، ويظهر أثر السداد فورًا دون إنترنت، ولا يلزم تغيير قاعدة بيانات الهاتف.
2. **صورة الزبون لا تُحفظ في هاتف التاجر**، بل تبقى في الذاكرة ما دام التطبيق مفتوحًا. دون إنترنت يظهر الحرف الأول. السبب: لا تبقى نسخة من الصورة بعد أن يسحب الزبون إذنه. الاسم والمدينة يُحفظان في القاعدة المشفرة ويُحذفان عند أول اتصال بعد السحب.

## Review Focus

1. دين بعملتين سُدد جزء منه: المتأخر هو الباقي من الديون المستحقة لكل عملة، والسداد يُطفئ الأقدم أولًا. (المهمة 3)
2. الزبون سحب إذنه وهاتف التاجر يحتفظ باسمه ومدينته: تختفي كلها عند أول قراءة ناجحة. (المهمتان 4 و6)
3. رقم تواصل المتجر نص حر، مثل «777 123 456 / 01 234567»: زر الاتصال يستخدم الرقم الأول، ويختفي إن لم يوجد رقم. (المهمة 5)
4. زبون مؤرشف، أو عاد ربطه إلى الانتظار: لا صورة ولا مدينة، والصفحة تفتح طبيعيًا. (المهمتان 1 و6)
5. اسم طويل مع أكبر خط على هاتف عرضه 320: لا يخرج شيء عن الشاشة. (المهمتان 6 و7)

## الملفات

| الملف | المسؤولية |
|---|---|
| `debt-ledger-supabase/supabase/migrations/20261227100000_profile_sharing.sql` (جديد) | الإذن، بروفايل الزبون، قراءة الصورة، التصدير، الحذف |
| `debt-ledger-supabase/supabase/migrations/20261227110000_store_profile_for_customers.sql` (جديد) | بيانات المتجر للزبون ولطلب الربط |
| `debt-ledger-supabase/supabase/tests/database/072_profile_sharing.sql`، `073_store_profile.sql` (جديدان) | اختبارات الخادم |
| `mobile/lib/features/merchant/data/customer_profile_facts.dart` (جديد) | حساب المتأخر وآخر سداد والاعتراضات |
| `mobile/lib/features/profiles/data/profile_sharing.dart` (جديد) | إذن الزبون على الجهاز |
| `mobile/lib/features/profiles/data/profiles_repository.dart` (جديد) | قراءة البروفايلين والصورة |
| `mobile/lib/core/services/contact_launcher.dart` (جديد) | الاتصال وواتساب |
| `mobile/lib/features/profiles/presentation/` (جديد) | `customer_profile_screen.dart`، `store_profile_screen.dart`، `profile_sharing_card.dart`، `profile_parts.dart` |
| `customer_ledger_screen.dart`، `customer_account_ledger_screen.dart`، `customer_home_screen.dart`، `merchant_home_screen.dart`، `customer_summary_model.dart`، `settings_sync.dart` | نقاط دخول صغيرة فقط |

---

### Task 1: إذن الزبون وبروفايله على الخادم

**Files:**
- Create: `debt-ledger-supabase/supabase/migrations/20261227100000_profile_sharing.sql`
- Test: `debt-ledger-supabase/supabase/tests/database/072_profile_sharing.sql`

**Interfaces:**
- Produces:
  - `public.my_profile_sharing() returns jsonb` ← `{"answered": bool, "shared": bool}`
  - `public.set_profile_sharing(p_shared boolean, p_text_version text, p_seconds_ago integer default 0) returns boolean` (بعد المراجعة: اختيار أقدم من المحفوظ لا يُطبَّق، والنتيجة هي ما يسري الآن)
  - `public.store_customer_profile(p_business_customer_id uuid) returns jsonb` ← `{"shared": false}` أو `{"shared": true, "account_name", "city", "avatar_path"}`

- [ ] **Step 1: إنشاء مجلد العمل**

```bash
git fetch origin && git worktree add D:/muthbat-wt/profiles -b feat/profiles origin/main
```

انسخ إليه وثيقة التصميم وهذه الخطة من `D:\muthbat\docs\superpowers\` في المسارين نفسيهما، واجعلهما أول commit: `Add the profiles design and plan`.

- [ ] **Step 2: كتابة الاختبار**

بالأسلوب نفسه في `071_customer_directory_merge.sql`: مالك، وزميل بدور `viewer`، ومالك متجر آخر، وزبون له `customer_display_name='محمد'` و`customer_city='صنعاء'` و`avatar_path='<user>/avatar-1.jpg'`، مع صف مطابق في `storage.objects`. كل قراءة بـ `set local role authenticated`. التأكيدات:

```sql
select is(public.my_profile_sharing(), '{"answered":false,"shared":false}'::jsonb, 'Nothing is shared before an answer');
select is(public.store_customer_profile(:bc), '{"shared":false}'::jsonb, 'A linked store sees nothing before permission');
-- after set_profile_sharing(true,'2026-12-26')
select is(public.store_customer_profile(:bc)->>'city', 'صنعاء', 'The store sees the city once allowed');
select is((select count(*)::int from storage.objects where bucket_id='avatars'), 1, 'and can read the photo');
select throws_ok($$select public.store_customer_profile(...)$$, '42501', null, 'Another store is refused');
select is((select count(*)::int from storage.objects where bucket_id='avatars'), 0, 'and cannot read the photo');
-- each of these returns {"shared":false} and hides the photo:
--   link_status 'pending' / is_archived true / store status 'closed' / set_profile_sharing(false,...)
select throws_ok($$select public.set_profile_sharing(null,'2026-12-26')$$, '22023', null, 'An answer is required');
select is(public.export_my_data()->'profile_sharing'->>'shared', 'true', 'The export has the permission');
-- after service_close_user_account(customer)
select is((select count(*)::int from private.customer_profile_sharing where user_id=:customer), 0, 'Closing the account removes it');
select ok(not has_function_privilege('anon','public.store_customer_profile(uuid)','execute'), 'Visitors cannot call it');
```

- [ ] **Step 3: تشغيله ليفشل**

تشغيل تجريبي يلغي نفسه على بيئة الاختبار: `begin; create extension pgtap with schema extensions; <الاختبار>; raise exception` بالنتيجة، عبر `supabase.exe db query --remote=sgnbtrcbllnffcyzsjei --yes --file`.
Expected: FAIL، `function public.my_profile_sharing() does not exist`.

- [ ] **Step 4: كتابة الترحيل**

- `private.customer_profile_sharing(user_id uuid primary key references auth.users(id) on delete cascade, shared boolean not null, granted_at timestamptz, withdrawn_at timestamptz, text_version text not null check (char_length(text_version) between 1 and 20), updated_at timestamptz not null default now())`، مع RLS مفعّل ودون أي صلاحية لأي دور.
- `set_profile_sharing`: لحساب نشط له سجل زبون، وإلا `42501`. التفعيل يضبط `granted_at` ويمسح `withdrawn_at`. الإيقاف يضبط `withdrawn_at` إن كان مفعّلًا قبله. تكرار القيمة نفسها لا يغيّر التواريخ.
- `private.shared_customer_user(p_business_customer_id uuid) returns uuid`: صاحب الحساب فقط إن كان `link_status='linked'`، وغير مؤرشف، والمتجر `active`، وسجل الزبون وحسابه `active`، و`shared`. وإلا null.
- `store_customer_profile`: `42501` لمن ليس عضوًا في المتجر. الاسم من `coalesce(customer_display_name, display_name)`، والمدينة من `customer_city` فقط.
- `private.can_view_shared_avatar(p_name text) returns boolean`، وسياسة `avatars_linked_store_select` للقراءة على `storage.objects`: الاسم يساوي `avatar_path` الحالي لصاحب الحساب، والمستخدم عضو في متجر يعيد له `shared_customer_user` هذا الحساب. لا تُعدَّل سياسات الصور الموجودة.
- `trigger` بعد الإضافة إلى `private.account_deletions` يحذف صف الإذن. هكذا لا تُعاد كتابة دالة إغلاق الحساب.
- `export_my_data`: انسخ النص الكامل من `20261222180000_admin_cases_access_broadcast_settings.sql:613` وأضف مفتاحًا واحدًا، `'profile_sharing'`، فيه `shared, granted_at, withdrawn_at`.
- كل الدوال `security definer set search_path=''`. تُسحب من `public, anon`، وتُمنح العامة منها و`can_view_shared_avatar` لـ `authenticated`.

- [ ] **Step 5: التشغيل التجريبي بالترحيل والاختبار معًا**

Expected: كل التأكيدات ناجحة، ثم الإلغاء. وشغّل معه `016`, `041`, `071` لأنها تمس الدوال نفسها.

- [ ] **Step 6: Commit**

```bash
git add debt-ledger-supabase/supabase
git commit -m "Let linked stores see a customer's profile with permission"
```

### Task 2: بيانات المتجر للزبون ولطلب الربط

**Files:**
- Create: `debt-ledger-supabase/supabase/migrations/20261227110000_store_profile_for_customers.sql`
- Test: `debt-ledger-supabase/supabase/tests/database/073_store_profile.sql`

**Interfaces:**
- Produces:
  - `public.customer_store_profile(p_business_customer_id uuid) returns jsonb` ← `{name, business_type, city, address, contact_phone, logo_path, since, disputes_waiting_store, disputes_waiting_me}`
  - `public.customer_pending_link_requests()` بعمودين إضافيين في آخرها: `business_type text, business_logo_path text`

- [ ] **Step 1: كتابة الاختبار**

```sql
select is(public.customer_store_profile(:bc)->>'contact_phone', '777123456', 'A linked customer sees the store phone');
select is((public.customer_store_profile(:bc)->>'disputes_waiting_store')::int, 1, 'An open dispute waits for the store');
select is((public.customer_store_profile(:bc)->>'disputes_waiting_me')::int, 0, 'and none waits for the customer');
select ok(not (public.customer_store_profile(:bc) ?| array['local_note','credit_limit']), 'The internal note and limit are never sent');
-- pending link, archived, closed store, another person: each
select throws_ok($$select public.customer_store_profile(...)$$, '42501', null, 'Refused');
select is((select business_logo_path from public.customer_pending_link_requests()), 'logo.png', 'The request shows the logo');
select ok((select to_jsonb(r) from public.customer_pending_link_requests() r) ?& array['id','status','created_at','business_name','business_city'], 'The fields older apps read are still there');
select ok(not (select to_jsonb(r) from public.customer_pending_link_requests() r) ?| array['address','contact_phone'], 'No phone or address before accepting');
```

- [ ] **Step 2: تشغيله ليفشل** بالطريقة في المهمة 1. Expected: `function public.customer_store_profile(uuid) does not exist`.

- [ ] **Step 3: كتابة الترحيل**

`since` هو `business_customers.created_at`. الاعتراضات عبر `disputes.entry_id` ثم `ledger_entries.business_customer_id`: الحالات `awaiting_merchant, open, escalated` تنتظر المتجر، و`awaiting_customer` تنتظر الزبون. دالة طلبات الربط تُحذف وتُنشأ لأن نوع الإرجاع تغيّر، مع الشروط والصلاحيات نفسها. لقطة الزبون تستخدم `to_jsonb(r)`، فتحمل الحقلين دون تعديل.

- [ ] **Step 4: التشغيل التجريبي** مع `016` و`030`. Expected: كلها ناجحة.

- [ ] **Step 5: Commit** بالرسالة `Give customers their store's profile and clearer link requests`.

### Task 3: أرقام بروفايل الزبون

**Files:**
- Create: `mobile/lib/features/merchant/data/customer_profile_facts.dart`
- Test: `mobile/test/customer_profile_facts_test.dart`

**Interfaces:**
- Consumes: `LedgerEntryModel`, `DisputeModel`, `Money`, `LocalStatementTotals.countsInStatement` (موجودة)
- Produces:

```dart
class CustomerProfileFacts {
  final Map<String, Money> overdue;      // by currency, only amounts above zero
  final LedgerEntryModel? lastPayment;
  final int openDisputes, closedDisputes;
  factory CustomerProfileFacts.from({
    required Iterable<LedgerEntryModel> entries,
    required Iterable<DisputeModel> disputes,   // the whole store's
    required DateTime today,
  });
}
```

- [ ] **Step 1: كتابة الاختبار**، بدالة `entry(...)` مساعدة و`today = DateTime(2026, 12, 26)`:

```dart
test('a payment settles the oldest debt first, per currency', () {
  final facts = from([
    debt(1000, 'YER', at: '2026-10-01', due: '2026-11-01'),
    debt(500, 'YER', at: '2026-11-01', due: '2026-12-01'),
    debt(50, 'SAR', at: '2026-11-01', due: '2026-12-01'),
    payment(1200, 'YER', at: '2026-12-10'),
  ]);
  expect(facts.overdue, {'YER': Money.fromNum(300), 'SAR': Money.fromNum(50)});
});
test('a debt due today, or without a due date, is not overdue', () => expect(..., isEmpty));
test('a payment covers an older debt without a due date before a dated one', () {
  // 100 no due date (Oct), 100 due Nov 1 (Nov), payment 100 -> overdue 100
});
test('reversed, reversal and rejected (dead_letter) entries do not count', () {});
test('an opening balance past its due date counts', () {});
test('the last payment skips a reversed one and a discount', () {});
test('counts only disputes on this customer\'s entries', () {
  expect((facts.openDisputes, facts.closedDisputes), (1, 2));
});
```

- [ ] **Step 2: تشغيله ليفشل**: `flutter test test/customer_profile_facts_test.dart`. Expected: خطأ ترجمة، الملف غير موجود.

- [ ] **Step 3: كتابة الحساب** ليطابق `business_customer_balances` في `202609010001_reversal_balance_correctness.sql`: القيود السارية وحدها، وكل الدائن يُطفئ الديون والأرصدة الافتتاحية بترتيب `occurredAt` ثم `id`، ويُجمع الباقي مما استحق قبل `today`. المتبقي بوحدات `Money` لا بـ `double`. المفتوح `DisputeModel.isOpen` وما عداه مغلق.

- [ ] **Step 4: تشغيله لينجح.** Expected: `All tests passed!`

- [ ] **Step 5: Commit** بالرسالة `Work out overdue amounts and last payment per customer`.

### Task 4: الإذن والبروفايلات في التطبيق

**Files:**
- Create: `mobile/lib/features/profiles/data/profile_sharing.dart`، `mobile/lib/features/profiles/data/profiles_repository.dart`
- Modify: `mobile/lib/core/sync/settings_sync.dart` (`_send` و`_remember`)
- Test: `mobile/test/profile_sharing_test.dart`، `mobile/test/profiles_repository_test.dart`

**Interfaces:**
- Consumes: دوال المهمتين 1 و2، و`SettingsSync.saveAndSend`، و`SavedPages`
- Produces:

```dart
class ProfileSharing {
  static const textVersion = '2026-12-26';
  final bool answered, shared;
  final String? refusal;
  static Future<ProfileSharing?> saved();        // null: never read from the server
  static Future<void> refresh(SupabaseClient c); // my_profile_sharing
  static Future<String?> set(bool shared);       // refusal reason or null
}
// SettingsSync.sharingKey = 'profile-sharing'
class SharedCustomerProfile { final String? accountName, city, avatarPath; }
class StoreProfile {
  final String name; final String? businessType, city, address, contactPhone, logoPath;
  final DateTime? since; final int disputesWaitingStore, disputesWaitingMe;
}
class ProfilesRepository {
  ProfilesRepository({SupabaseClient? client});
  Future<SharedCustomerProfile?> savedCustomer(String businessCustomerId);
  Future<SharedCustomerProfile?> fetchCustomer(String businessCustomerId);
  Future<Uint8List?> customerPhoto(String avatarPath); // memory only
  Future<StoreProfile?> savedStore(String businessCustomerId);
  Future<StoreProfile> fetchStore(String businessCustomerId);
}
final profilesRepositoryProvider = Provider((_) => ProfilesRepository());
```

- [ ] **Step 1: كتابة الاختبارات**، بإعداد `settings_sync_test.dart` نفسه (`MockClient` وقاعدة مؤقتة):

```dart
test('turning it on offline is shown at once and sent later', ...);
  // saved().shared == true; after flush: one rpc set_profile_sharing
  // with {'p_shared': true, 'p_text_version': '2026-12-26'}
test('a refused change goes back to the server value and keeps the reason', ...);
test('only the last of two offline choices is sent', ...);
test('withdrawn permission removes the saved name and city', ...);
  // fetchCustomer: shared:true -> savedCustomer not null; then shared:false -> null
test('withdrawn permission drops the photo from memory', ...);
test('losing the link (42501) removes the saved store profile', ...);
test('no connection keeps the saved profile', ...);
test('another account on the phone does not see it', ...);
test('a customer not sent to the server yet makes no request', ...); // id 'cust-…'
```

- [ ] **Step 2: تشغيلها لتفشل**: `flutter test test/profile_sharing_test.dart test/profiles_repository_test.dart`.

- [ ] **Step 3: الكتابة**

- `_send` لمفتاح `sharingKey` يستدعي `set_profile_sharing`. `_remember` يكتب الصفحة المحفوظة `profile-sharing` بالقيمة المقبولة و`answered: true`. `saved()` يضع التغيير المنتظر غير المرفوض فوقها.
- الصفحات المحفوظة: `customer-profile:<id>` و`store-profile:<id>`، بعد تحويل المعرّف المحلي بـ `AppDatabase.instance.getServerId`.
- `{"shared": false}` و`42501` يكتبان صفحة فارغة ويمسحان الصورة من الذاكرة. انقطاع الاتصال لا يمسح شيئًا.
- الصورة برابط موقّع مدته 60 ثانية، ولا تُكتب في ملف. الذاكرة مرتبطة بـ `accountId`.

- [ ] **Step 4: تشغيلها لتنجح** مع `test/settings_sync_test.dart`. Expected: `All tests passed!`

- [ ] **Step 5: Commit** بالرسالة `Read profiles and keep the sharing choice offline`.

### Task 5: إذن الزبون وطلب الربط في الواجهة

**Files:**
- Create: `mobile/lib/features/profiles/presentation/profile_sharing_card.dart`، `mobile/lib/core/services/contact_launcher.dart`
- Modify: `customer_summary_model.dart` (`CustomerLinkRequestModel`)، `customer_home_screen.dart` (الرئيسية، الإعدادات، `_buildLinkRequestsSection`)
- Test: `mobile/test/profile_sharing_ui_test.dart`، `mobile/test/contact_launcher_test.dart`

**Interfaces:**
- Consumes: `ProfileSharing` من المهمة 4
- Produces: `ProfileSharingCard()`، و`ProfileSharingOption()`، و`LinkRequestCard({required CustomerLinkRequestModel request, required bool busy, required void Function(bool accept) onAnswer})`، و`ContactLauncher.dialable(String? raw) -> String?`، و`ContactLauncher.call(String raw) -> Future<bool>`، و`ContactLauncher.whatsApp(String phone) -> Future<bool>`، و`CustomerLinkRequestModel.businessType / businessLogoPath`

- [ ] **Step 1: كتابة الاختبارات**

```dart
expect(ContactLauncher.dialable('777 123 456 / 01 234567'), '777123456');
expect(ContactLauncher.dialable('+967 777-123-456'), '+967777123456');
expect(ContactLauncher.dialable('٧٧٧١٢٣٤٥٦'), '777123456');
expect(ContactLauncher.dialable('اتصل بنا'), isNull);

testWidgets('the card asks once: «ليس الآن» saves a no and hides it', ...);
testWidgets('the card is hidden until the answer was read from the server', ...);
testWidgets('the settings switch is off for an unanswered customer', ...);
testWidgets('accepting a request saves the ticked choice, then the answer', ...);
testWidgets('unticking before accepting saves a no', ...);
testWidgets('a customer who said no before finds the box unticked', ...);
testWidgets('rejecting a request changes no permission', ...);
testWidgets('a request saved by an older version, without logo or type, opens', ...);
```

- [ ] **Step 2: تشغيلها لتفشل.**

- [ ] **Step 3: الكتابة، بهذه النصوص حرفيًا**

- الإعداد، في مجموعة «حسابي والحماية»: «إظهار بياناتي للمتاجر المربوطة»، وتحته «اسمك وصورتك ومدينتك. لا يؤثر في حساباتك».
- البطاقة في الرئيسية، فقط لمن له متجر مربوط ولم يجب: «هل تريد أن تعرفك متاجرك؟» / «عند الموافقة ترى المتاجر المربوطة بك اسمك وصورتك ومدينتك. يمكنك إيقاف ذلك في أي وقت من الإعدادات.» / «موافق» / «ليس الآن».
- طلب الربط: شعار المتجر بـ `BusinessLogoAvatar`، والاسم، والنشاط والمدينة، والنص الحالي عن الربط، ثم مربع اختيار: «سيرى المتجر اسمك وصورتك ومدينتك»، وتحته «يسري هذا الاختيار على كل متاجرك المربوطة».
- المربع مفعّل لمن لم يجب، وإلا يأخذ إجابته السابقة. يُحفظ الاختيار بـ `ProfileSharing.set` عند القبول فقط، إن تغيّر أو كان أول إجابة. لا يُغيَّر طلب القبول المرسل إلى الخادم.
- `toMap` و`fromMap` في `CustomerLinkRequestModel` يحملان الحقلين الجديدين، لتظهر البطاقة كاملة دون إنترنت.

- [ ] **Step 4: تشغيلها لتنجح** مع `customer_controller_test.dart` و`customer_offline_test.dart` و`customer_read_snapshot_test.dart`.

- [ ] **Step 5: Commit** بالرسالة `Ask customers before showing their profile to stores`.

### Task 6: بروفايل الزبون عند التاجر

**Files:**
- Create: `mobile/lib/features/profiles/presentation/customer_profile_screen.dart`، `mobile/lib/features/profiles/presentation/profile_parts.dart`
- Modify: `customer_ledger_screen.dart` (العنوان في `AppBar` فقط)
- Test: `mobile/test/customer_profile_screen_test.dart`

**Interfaces:**
- Consumes: `CustomerProfileFacts` (3)، `ProfilesRepository` (4)، `ContactLauncher` (5)
- Produces: `CustomerProfileScreen({required BusinessCustomerModel customer, required Future<void> Function() onEdit, required VoidCallback onMessages})`، ومن `profile_parts.dart`: `ProfileHeader({required Widget avatar, required String name, String? note, String? line, required List<ProfileAction> actions})`، و`ProfileAction(IconData icon, String label, VoidCallback onTap)`، و`ProfileFacts(List<(String, String)> rows)`

- [ ] **Step 1: كتابة الاختبارات**، بإعداد `customer_ledger_archive_test.dart` مع `ProfilesRepository` بديل:

```dart
testWidgets('tapping the name in the ledger opens the profile', ...);
testWidgets('each currency has its own balance and overdue line', ...);
testWidgets('no overdue line when nothing is overdue', ...);
testWidgets('a shared profile shows the city and «الاسم في حسابه: محمد صالح»', ...);
testWidgets('the account name is not repeated when it is the same', ...);
testWidgets('an unlinked customer shows the initial and the store\'s own data', ...);
testWidgets('withdrawn permission removes the city while the page is open', ...);
testWidgets('an archived customer opens without photo or city', ...);
testWidgets('only the owner sees «تعديل البيانات»', ...);
testWidgets('without a phone there is no call or WhatsApp button', ...);
testWidgets('offline shows the saved name and no error', ...);
testWidgets('a long name at text scale 2 on a 320 wide phone does not overflow', ...);
```

- [ ] **Step 2: تشغيلها لتفشل.**

- [ ] **Step 3: الكتابة**

- الترتيب والنصوص كما في القسم 4.1 من التصميم: الأزرار، ثم الأرصدة («المستحق لك» / «رصيد لصالح العميل» / «الحساب مسدد»)، ثم «المتأخر»، ثم «الحد الائتماني»، ثم «زبون منذ» و«آخر سداد» و«الاعتراضات»، ثم «ملاحظة داخلية (لا يراها الزبون)».
- القيود والاعتراضات من `getLedgerEntries` و`getCachedDisputes`. تُعاد القراءة عند انتهاء مزامنة، كما في الدفتر.
- المحفوظ يظهر أولًا، ثم قراءة الخادم لغير المؤرشف المربوط فقط. فشل القراءة صامت.
- الواتساب يفتح محادثة فارغة. «مشاركة الملخص» تبقى في قائمة الدفتر. التعديل والمراسلة يستخدمان الدوال الموجودة في الدفتر عبر `onEdit` و`onMessages`، ثم يُعاد تحميل الزبون.
- في الدفتر: العنوان يصبح `InkWell` بتلميح «بروفايل الزبون»، والفتح بـ `AppRoutes.accountPage`.

- [ ] **Step 4: تشغيلها لتنجح** مع `customer_ledger_archive_test.dart` و`credit_limit_test.dart` و`archive_customer_test.dart`.

- [ ] **Step 5: Commit** بالرسالة `Add the customer profile page for stores`.

### Task 7: بروفايل المتجر عند الزبون

**Files:**
- Create: `mobile/lib/features/profiles/presentation/store_profile_screen.dart`
- Modify: `customer_account_ledger_screen.dart` (العنوان وزر الإبلاغ)، `merchant_home_screen.dart` (سطر «بيانات المتجر»)
- Test: `mobile/test/store_profile_screen_test.dart`

**Interfaces:**
- Consumes: `ProfilesRepository.savedStore/fetchStore` (4)، `ContactLauncher` (5)، `profile_parts.dart` (6)، `CustomerHomeState.summaries`
- Produces: `StoreProfileScreen({required CustomerBusinessSummary summary})`، و`missingStoreFields(MerchantDashboardState) -> List<String>`

- [ ] **Step 1: كتابة الاختبارات**

```dart
testWidgets('tapping the store name in the statement opens its profile', ...);
testWidgets('shows one balance per currency of this store only', ...);
testWidgets('empty address, city and phone leave no blank rows or call button', ...);
testWidgets('disputes read «1 بانتظار رد المتجر • 2 بانتظار ردك»', ...);
testWidgets('no dispute row when there are none', ...);
testWidgets('never opened before and offline: name and balances from the phone', ...);
testWidgets('reporting the store still works from the profile', ...);
testWidgets('a long name at text scale 2 on a 320 wide phone does not overflow', ...);
test('missingStoreFields lists المدينة، العنوان، رقم التواصل، الشعار when empty', ...);
```

- [ ] **Step 2: تشغيلها لتفشل.**

- [ ] **Step 3: الكتابة** حسب القسم 4.2 من التصميم. الأرصدة وآخر حركة من `summaries` لكل عملات المتجر نفسه. زر الإبلاغ ينتقل من شريط الكشف إلى أسفل البروفايل بالدالة نفسها `showAbuseReportSheet`. في إعدادات المتجر، لمن يدير المتجر: إن نقص حقل، يصبح السطر تحت «بيانات المتجر»: «أكمل بيانات متجرك ليراها زبائنك: المدينة، الشعار».

- [ ] **Step 4: تشغيلها لتنجح** مع `customer_account_contract_test.dart` و`platform_review_test.dart` و`settings_screens_test.dart`.

- [ ] **Step 5: Commit** بالرسالة `Add the store profile page for customers`.

### Task 8: نص الخصوصية

**Files:**
- Modify: `web/privacy/index.html` (القسم 1 والملخص الإنجليزي)، `mobile/lib/shared/widgets/legal_support_sheets.dart` (`_privacySections`، القسم 1)
- Test: `mobile/test/legal_support_test.dart`

- [ ] **Step 1: اختبار** أن صفحة الخصوصية داخل التطبيق تحوي «إذا وافقت»، وتشغيله ليفشل.

- [ ] **Step 2: إضافة النص حرفيًا في الموضعين**

> إذا وافقت، ترى المتاجر المربوطة بحسابك اسمك وصورتك ومدينتك. يمكنك إيقاف ذلك في أي وقت من الإعدادات، ولا يؤثر الرفض في استخدامك للتطبيق. ويرى الزبون المربوط بمتجرك اسم المتجر ونشاطه ومدينته وعنوانه ورقم تواصله وشعاره.

الإنجليزي: `With your permission, stores linked to your account see your name, photo and city. You can turn this off at any time in Settings.`

لا يُرفع إصدار الوثائق القانونية: الإذن مستقل، والرافض لا يُمنع من التطبيق.

- [ ] **Step 3: تشغيله لينجح، ثم Commit** بالرسالة `Describe profile sharing in the privacy policy`.

### Task 9: التحقق الكامل والنشر

- [ ] **Step 1: الفحص المحلي.** `flutter analyze --no-fatal-infos`، ومعه اختبارات التطبيق مقسومة نصفين في الوقت نفسه. Expected: لا أخطاء، وكل الاختبارات ناجحة. إن تجاوز `login_latency_test` أو `local_ledger_store_test` المهلة، يُعاد وحده قبل الحكم.
- [ ] **Step 2: كل اختبارات pgTAP** بالتشغيل التجريبي، ثلاثة ملفات في الوقت نفسه. Expected: لا فشل.
- [ ] **Step 3: مراجعة الفرع كاملًا** مقابل القسم 4 من التصميم.
- [ ] **Step 4: بموافقة صاحب المشروع:** تطبيق الترحيلين على بيئة الاختبار وتسجيلهما في `supabase_migrations.schema_migrations`.
- [ ] **Step 5: تجربة على الهاتف** بنسخة الاختبار، بحساب تاجر وحساب زبون: طلب ربط ← قبول مع الإذن ← ظهور الصورة والمدينة ← إيقاف الإذن ← اختفاؤهما ← أرشفة ← فتح البروفايلين دون إنترنت. وتجربة النسخة المنشورة الحالية مع الخادم الجديد: طلب الربط يعمل كالسابق.
- [ ] **Step 6: بموافقته:** الدفع وفتح PR، وانتظار نجاح CI، ثم الدمج.
- [ ] **Step 7: بموافقته، وبهذا الترتيب:** الترحيلان على الإنتاج، ثم نشر صفحة الخصوصية، ثم إصدار التطبيق.

## تغطية التصميم

| القسم | المهمة |
|---|---|
| 4.1 بروفايل الزبون | 3، 4، 6 |
| 4.2 بروفايل المتجر وتنبيه الحقول الناقصة | 2، 4، 7 |
| 4.3 طلب الربط | 2، 5 |
| 4.4 الخصوصية والإذن | 1، 4، 5، 8 |
| 4.5 الأرشفة والانتظار وحذف الحساب | 1، 6 |
| 7 الحذف والتصدير لهذه المرحلة | 1 |
| 9 الاختبارات لهذه المرحلة | كل مهمة، و9 |

الأقسام 5 و6، وما يخص التقييم من 7 و9، تُخطَّط لاحقًا.
