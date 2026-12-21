# تشغيل الاشتراكات: المحافظ وأكواد التفعيل

دليل للفريق الذي يراجع التحويلات ويصدر الأكواد. كل الأوامر هنا SQL تُشغَّل من
Supabase SQL Editor، أو عبر Management API بنفس طريقة الترحيلات. **لا تُشغَّل من التطبيق**:
كل الدوال التي تبدأ بـ `service_` مقصورة على service_role.

## 1. تفعيل المحافظ (مرة واحدة)

المحافظ الخمس مضافة لكنها مُطفأة، ولا تظهر في التطبيق حتى تُعبّأ وتُفعَّل:

```sql
update public.subscription_payment_methods
   set account_name = 'اسم صاحب الحساب كما يظهر في المحفظة',
       account_number = 'رقم المحفظة',
       instructions_ar = 'اكتب في ملاحظة التحويل: اشتراك مثبت',
       is_active = true,
       updated_at = now()
 where code = 'jaib';   -- jaib, jawali, kuraimi, onecash, floosak
```

لا تُفعَّل محفظة بدون اسم ورقم؛ قاعدة البيانات ترفض ذلك.

## 2. مراجعة التحويلات

الطلبات المنتظرة، الأقدم أولاً:

```sql
select r.id, r.created_at, u.phone, r.plan_code, r.billing_period,
       r.method_code, r.amount, r.currency_code, r.transfer_reference, r.payer_note
  from public.subscription_payment_requests r
  join auth.users u on u.id = r.user_id
 where r.status = 'pending'
 order by r.created_at;
```

1. افتح كشف المحفظة وتأكد من وصول المبلغ برقم العملية نفسه.
2. قارن المبلغ بسعر الخطة بسعر الصرف اليوم (الأسعار المرجعية بالدولار في `subscription_plans.prices`).
3. وافق أو ارفض:

```sql
-- موافقة: يمدد الاشتراك 30 يومًا للشهر، 91 للربع، 365 للسنة
select public.service_review_subscription_payment('<id>', true, 'تم التحقق');

-- رفض: اكتب السبب، فهو يظهر للتاجر في «خطتي»
select public.service_review_subscription_payment('<id>', false, 'لم يصل مبلغ بهذا الرقم');
```

الطلب يُراجَع مرة واحدة فقط. ورقم العملية لا يُقبل مرتين لنفس المحفظة ما دام معلقًا أو مقبولًا.

- عمود `expected_usd` في الطلب هو سعر الخطة بالدولار وقت الإرسال، فقارن المبلغ المحوّل به.
- بعد المراجعة يصل التاجر إشعار تلقائي بالقبول أو بالرفض مع السبب.
- إذا كان لدى التاجر الآن خطة أعلى سارية (رقّى بكود مثلًا بعد إرسال الطلب) فالموافقة تفشل بـ `higher_plan_active`؛ ارفض الطلب حينها واذكر السبب.

### عند الترقية والنزول

- الترقية إلى خطة أعلى قبل انتهاء الحالية تحوّل الأيام المتبقية إلى أيام في الخطة الجديدة بنسبة السعر الشهري (90 يومًا من «تاجر» بدولار = 30 يومًا من «محترف» بثلاثة)، وتُضاف إلى مدة الخطة الجديدة. يُسجَّل عدد الأيام المحوّلة في `private.subscription_events.note` (`upgrade_credit_days=`).
- لا تقبل الخطة الأقل (كودًا أو طلب دفع) ما دامت الخطة الأعلى سارية؛ يرى التاجر رسالة توضح ذلك. المنح اليدوي بـ `service_grant_subscription` غير مقيد بذلك.

### أداة سطر الأوامر

الأوامر السابقة متاحة أيضًا من `scripts/subscription-admin.mjs` (Node 18 أو أحدث) بمفتاح service_role. لا تحفظ المفتاح في ملف داخل المستودع:

```bash
export SUPABASE_URL=https://<ref>.supabase.co
export SUPABASE_SERVICE_ROLE_KEY=...   # من لوحة Supabase
node scripts/subscription-admin.mjs pending-payments
node scripts/subscription-admin.mjs approve <requestId> تم التحقق
node scripts/subscription-admin.mjs reject <requestId> لم يصل مبلغ بهذا الرقم
node scripts/subscription-admin.mjs create-codes merchant 30 50 "صرافة النجم" الدفعة الأولى
node scripts/subscription-admin.mjs revoke-code MTB-XXXX-XXXX-XXXX
node scripts/subscription-admin.mjs grant <userId> pro 2027-06-30T00:00:00Z هدية
node scripts/subscription-admin.mjs set-wallet jaib "مثبت" 777000111 true "اكتب رقم جوالك في الملاحظة"
```

## 3. إصدار أكواد للوكلاء

```sql
-- 50 كود لخطة «تاجر» مدة كل كود 30 يومًا، لوكيل محدد، صالحة للبيع حتى نهاية يونيو
select * from public.service_create_activation_codes(
  'merchant', 30, 50, 'صرافة النجم - صنعاء', 'الدفعة الأولى', '2027-06-30');
```

- **الأكواد تظهر مرة واحدة فقط** في نتيجة هذا الأمر. احفظها فورًا في ملف للوكيل؛ قاعدة البيانات تحفظ بصمتها (hash) فقط ولا يمكن استرجاعها.
- الشكل: `MTB-XXXX-XXXX-XXXX` بدون الحروف المتشابهة (0/O، 1/I/L).
- الخطط المسموحة: `merchant`، `pro`، `wholesale`. المدة من 1 إلى 1100 يوم.

إلغاء كود ضائع أو مسروق قبل استخدامه:

```sql
select public.service_revoke_activation_code('MTB-XXXX-XXXX-XXXX');
```

متابعة دفعة:

```sql
select b.agent_name, b.plan_code, b.duration_days, c.status, count(*)
  from private.activation_codes c
  join private.activation_code_batches b on b.id = c.batch_id
 group by 1, 2, 3, 4
 order by 1, 4;
```

## 4. قواعد التمديد

- كود أو دفعة **لنفس الخطة الجارية** يُضاف إلى نهايتها (لا تضيع الأيام المتبقية).
- كود أو دفعة **لخطة مختلفة** يبدأ الخطة الجديدة من اليوم. الأيام المتبقية من الخطة القديمة لا تُنقل؛ إن طلب التاجر ذلك فعدّل يدويًا بـ `service_grant_subscription`.
- صاحب خطة «المؤسسون» بلا تاريخ انتهاء لا يستطيع الدفع ولا استخدام كود، ويبقى الكود متاحًا.
- محاولات الكود محدودة بـ 10 في الساعة لكل حساب.
- الدفع محدود بـ 3 طلبات معلقة و5 طلبات في اليوم لكل حساب.

## 5. منح أو تعديل اشتراك يدويًا

```sql
select public.service_grant_subscription(
  '<user_id>', 'pro', now() + interval '30 days', 'manual', 'تعويض عن عطل');
```

كل تغيير يُسجَّل في `private.subscription_events`.
