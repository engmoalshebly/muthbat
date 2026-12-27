# بناء إصدار الإنتاج

```powershell
powershell -ExecutionPolicy Bypass -File mobile\tool\build-release.ps1 -CheckOnly
```

ثم بدون `-CheckOnly` للبناء. الناتج في `.local\release-<الإصدار>-<الرقم>\`.

## ما يحتاجه (كلها خارج git)

| الملف | ما هو |
|---|---|
| `mobile\config\sentry.dsn` | مفتاح Sentry (سطر واحد)، أو متغير البيئة `SENTRY_DSN` |
| `mobile\android\key.properties` ومخزن المفاتيح | توقيع الإصدار |
| `mobile\android\app\google-services.json` | إشعارات الإنتاج |
| `mobile\android\gradlew.bat` و`gradle\wrapper\gradle-wrapper.jar` و`local.properties` | أدوات البناء |
| `JAVA_HOME` يشير إلى JDK 17 | يحتاجه Gradle |

يرفض السكربت البناء دون مفتاح Sentry، أو على مشروع التجربة، أو مع تغييرات غير محفوظة في git،
أو فوق مجلد إصدار موجود.

للبناء بلا تقارير أعطال أضف `-NoCrashReports`. لا يصلك حينها أي خبر عن تعطل التطبيق عند
المستخدمين، ويُكتب `crash_reports=off` في `BUILD.txt`.

## احتفظ بالمجلد كاملًا

`symbols-*` و`mapping-*.txt` هما الطريقة الوحيدة لقراءة تقرير عطل من هذا الإصدار بعينه؛
لا يمكن توليدهما لاحقًا. لفك تقرير:

```powershell
flutter symbolize -i <stack.txt> -d symbols-arm64\app.android-arm64.symbols
```

## ما يُرسل في تقرير العطل

نوع العطل ومساره البرمجي فقط. لا يُرسل نص الخطأ (قد يحمل أسماء العملاء ومبالغهم)، ولا
المستخدم، ولا الطلبات، ولا لقطة الشاشة (`lib/core/telemetry/crash_reporting.dart`).
أعطال أندرويد الأصلية (خارج Dart) ترسلها مكتبة Sentry مباشرة ولا تمر بهذا التنقيح.
