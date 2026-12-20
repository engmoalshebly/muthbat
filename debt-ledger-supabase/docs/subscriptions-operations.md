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
