# النشر على Cloudflare Workers + Static Assets

التطبيق ملفات ثابتة بالكامل: `preview/` بيتحوّل إلى `dist/` بواسطة
`npm run build`، والمتصفح بيتصل بـ Supabase مباشرة. مفيش API runtime داخل Worker
حاليًا، لذلك نستخدم Worker من غير كود خادمي مع Static Assets فقط. ده أبسط مسار
وأقل عرضة لأخطاء التشغيل، مع الاحتفاظ بإمكانية إضافة Worker handler لاحقًا.

## إعداد Wrangler

ملف `wrangler.jsonc` هو مصدر إعداد النشر:

- اسم Worker الإنتاج: `garment-factory-system` (نشر يدوي فقط).
- اسم Worker الإنتاج بعد الدمج إلى `main`: `garment-factory-system`.
- اسم Worker مستقل لكل Pull Request: `garment-factory-system-pr-<رقم PR>`.
- مجلد الملفات: `./dist`
- Workers.dev مفعّل.
- لا توجد bindings أو أسرار مطلوبة في Cloudflare؛ مفتاح Supabase الموجود في
  `preview/config.js` هو Publishable Key مخصص للمتصفح، وليس Service Role.

## عنوان الموقع

حساب Cloudflare الحالي يستخدم workers.dev subdomain باسم `msfactory`، وبالتالي
رابط المعاينة الثابت الذي يتحدث تلقائيًا بعد كل دمج على `main` هو:

`https://garment-factory-system-preview.msfactory.workers.dev`

رابط Worker الإنتاج (لا يتغير تلقائيًا عند الدمج):

`https://garment-factory-system.msfactory.workers.dev`

عنوان Pages القديم `https://garment-factory.pages.dev` لا ينتقل تلقائيًا إلى Worker؛
سيظل متاحًا كنسخة رجوع إلى أن يتم التحقق من Worker. لو مطلوب الاحتفاظ بنفس اسم النطاق
للمستخدمين، يلزم نطاق مملوك لك ومضاف إلى Cloudflare DNS ثم ربطه كـ Custom Domain
بالـ Worker.

## إعداد GitHub Actions

من GitHub → المستودع → Settings → Secrets and variables → Actions، تأكد من وجود:

| الاسم | القيمة |
|---|---|
| `CLOUDFLARE_API_TOKEN` | API Token بصلاحية Account → Workers Scripts → Edit |
| `CLOUDFLARE_ACCOUNT_ID` | `d6d9e923e57e3b039156162fc231617e` |

التوكن يحتاج صلاحية قراءة/كتابة Workers Scripts. لا تستخدم توكن Pages فقط؛
التوكن القديم الذي يحمل Cloudflare Pages: Edit وحدها لن يكفي للنشر الجديد.
لا تضع التوكن داخل ملفات المشروع أو في Git.

## مسار النشر والاختبار

عند فتح Pull Request إلى `main`:

1. `npm ci` ثم `npm run build`.
2. تشغيل اختبارات SQL/RPC والسلوك ومطابقة الواجهة وفحوصات JavaScript.
3. فحص حجم الملفات الناتجة.
4. فحص إعداد Wrangler والـ Static Assets باستخدام `wrangler deploy --dry-run`.
5. نشر معاينة مستقلة باسم `garment-factory-system-pr-<رقم PR>`.
6. تشغيل `tools/smoke_test.py` على رابط المعاينة، ويختبر الملفات الأساسية واتصال Supabase.

عند الدمج إلى `main`، تنفذ الخطوات نفسها وتنشر تلقائيًا ملفات التطبيق الثابتة مباشرة
إلى Worker الإنتاج `garment-factory-system` ثم تختبر رابط الإنتاج. لذلك لا تدمج إلى
`main` إلا بعد نجاح مراجعة PR ومعاينته؛ كل دمج ناجح يصبح إصدار الإنتاج.

### نشر الإنتاج بعد اعتماد المعاينة

من GitHub → Actions → Deploy to Cloudflare Workers → Run workflow:
1. اختر فرع `main`.
2. في `Deployment target` اختر `production` للنشر اليدوي، أو `preview` لإنشاء نسخة مراجعة منفصلة.
3. شغّل الـ workflow وانتظر نجاح اختبارات البناء والنشر والفحص. الدمج إلى `main` ينشر الإنتاج تلقائيًا.

اختيار `preview` هو الافتراضي والآمن. لا تختَر `production` إلا بعد اعتماد النسخة.

## نشر يدوي اختياري

بعد ضبط متغيري البيئة أعلاه:

```bash
npm ci
bash tools/deploy-cloudflare.sh
```

## التراجع الآمن

لا تحذف مشروع Pages ولا توقفه بمجرد نجاح رفع Worker. اختبر تسجيل الدخول،
إدارة المستخدمين، الشاشات، والـ PWA على رابط Workers أولًا. Pages يظل متاحًا
للرجوع إليه حتى اعتماد Worker. لا يحتاج هذا النقل إلى أي تعديل في Supabase
أو migrations أو Edge Functions.

## الرؤوس والكاش

ملف `preview/_headers` ينتقل إلى `dist/_headers` مع البناء، وWorkers Static Assets
يدعم ملف `_headers` مباشرة. ملفات HTML وJavaScript تظل قابلة لإعادة التحقق،
والـ Service Worker يحدّث نسخة الواجهة بناءً على بصمة المحتوى التي ينشئها build script.

المراجع الرسمية:
- https://developers.cloudflare.com/workers/static-assets/
- https://developers.cloudflare.com/workers/static-assets/migration-guides/migrate-from-pages/
