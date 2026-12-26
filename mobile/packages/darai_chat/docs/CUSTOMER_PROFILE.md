# بيانات العميل (الاسم، الصورة، الحقول المخصصة)

خادم تطبيقك، وليس تطبيق Flutter، يرسل بيانات المستخدم المسجّل إلى داري. تظهر في صندوق الوارد وملف العميل، ويستخدمها الذكاء الاصطناعي في الرد.

- **المتطلبات:** هوية موثّقة ([IDENTITY.md](IDENTITY.md)) وسر القناة نفسه.
- **ربط البيانات:** `external_id` هو نفس `sub` في identity_token.

```
BASE=https://<عنوان الاتصال>/ws/embed/v1/appchat/channels/<cId>/customers
Authorization: Bearer <سر القناة>
```

| الطلب | الوظيفة |
|---|---|
| `PUT $BASE/{external_id}` | إنشاء الملف أو استبداله (JSON) |
| `GET $BASE/{external_id}` | قراءة الملف |
| `PUT $BASE/{external_id}/avatar` | رفع الصورة: PNG أو JPEG أو WebP حتى 2MB، وتُعاد معالجتها إلى JPEG |
| `GET` / `DELETE $BASE/{external_id}/avatar` | قراءة الصورة أو حذفها |

```json
{ "name": "سارة أحمد", "email": "sara@example.com", "phone": "+967777777777",
  "language": "ar", "country": "YE", "custom_fields": { "plan": "gold", "orders_count": 12 } }
```

**قواعد الحقول:**
- كل الحقول اختيارية.
- `phone` بصيغة E.164.
- `country` رمز من حرفين.
- `custom_fields`: حتى 30 حقلًا، والاسم يبدأ بحرف ويحتوي حروفًا إنجليزية وأرقامًا و`_`، والحجم الكلي حتى 8KB.
- الطلب `PUT` يستبدل الملف بالكامل.
- ارفع الصورة بعد إنشاء الملف.

```bash
curl -X PUT "$BASE/user_123" -H "Authorization: Bearer $DARAI_CHANNEL_SECRET" \
     -H "Content-Type: application/json" -d '{"name":"سارة","custom_fields":{"plan":"gold"}}'
curl -X PUT "$BASE/user_123/avatar" -H "Authorization: Bearer $DARAI_CHANNEL_SECRET" --data-binary @photo.jpg
```

## متى تظهر

- **`"inbox": {"applied": true}`:** طُبّقت فورًا على محادثة المستخدم.
- **`"inbox": {"applied": false, "reason": "not_linked_yet"}`:** المستخدم لم يفتح الدردشة بعد. تُطبَّق مع أول رسالة.
- **الحقول المخصصة:**
  - تظهر في «حقول جهة الاتصال» إذا عرّفت حقلًا بنفس الاسم في إعدادات جهات الاتصال.
  - وإلا تظهر للقراءة فقط تحت «بيانات إضافية».
- **التعديل اليدوي:** إذا عدّل موظف الاسم أو الصورة يدويًا، لا يغيّرهما التطبيق بعدها.

## الأخطاء

| الرد | السبب |
|---|---|
| `401` | السر خاطئ أو ينقص `Bearer ` |
| `404` | القناة غير موجودة أو غير مفعّلة |
| `422` | حقل غير صالح، أو صورة غير مدعومة |
| `503` | توثيق الهوية غير مفعّل على خادم داري، أو تعذر التخزين؛ أعد المحاولة |
