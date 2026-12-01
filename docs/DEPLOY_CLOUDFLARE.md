# النشر على Cloudflare Workers + Static Assets

> **آخر مراجعة:** 2026-12-01

التطبيق الثابت يُبنى من `preview/` إلى `dist/` بواسطة `npm run build`. Worker يقدم Static Assets، والمتصفح يتصل بمشروع Supabase Production المعتمد باستخدام جلسة المستخدم وPublishable Key فقط.

## إعداد Wrangler

ملف `wrangler.jsonc` هو مصدر إعداد النشر:
- Worker الإنتاج الوحيد: `gfs`.
- Worker المعاينة الوحيد: `garment-factory-system-preview`.
- جميع Pull Requests وتحديثات `main` تنشر على Worker المعاينة نفسه؛ لا يتم إنشاء Worker لكل PR.
- عمليات النشر للمعاينة متسلسلة، وتُرفض commits القديمة حتى لا تستبدل معاينة أحدث.
- مجلد الملفات: `./dist`.
- Workers.dev subdomain: `msfactory`.

## الروابط

- الإنتاج: `https://gfs.msfactory.workers.dev/`
- المعاينة الوحيدة (لكل الفروع وطلبات الدمج): `https://garment-factory-system-preview.msfactory.workers.dev/`

مشروع Cloudflare Pages القديم (`garment-factory`) لا يُحدّث مع Workers؛ لا تعتبره دليلاً على نشر النسخة الحالية.

## إعدادات GitHub Actions

من GitHub → Settings → Secrets and variables → Actions:

**Repository secrets**
- `CLOUDFLARE_API_TOKEN`: توكن بصلاحية Workers Scripts Edit المناسبة للحساب.
- `CLOUDFLARE_ACCOUNT_ID`: معرّف حساب Cloudflare.
- `SUPABASE_PRODUCTION_PUBLISHABLE_KEY`: مفتاح Publishable الخاص بمشروع Production المحدد أدناه.

**Repository variable**
- `PRODUCTION_AUTO_DEPLOY_ENABLED=true`: يفعّل Job نشر Production تلقائياً عند كل Push إلى `main` (بما في ذلك دمج PR).

عنوان Supabase ثابت: `https://xfttxitgwqvqztssbxra.supabase.co`.

## قاعدة البيانات في المعاينة والإنتاج

Worker المعاينة المشترك وWorker الإنتاج فقط يتصلان بقاعدة Supabase Production نفسها باستخدام Publishable Key فقط. لا تنشئ معاينات PR Workers إضافية.

- لا توجد قاعدة Testing بديلة لمعاينات Cloudflare.
- Worker المعاينة مستقل تماماً عن Worker الإنتاج؛ مشاركة قاعدة البيانات لا تعني نشر كود المعاينة على `gfs`.
- لا يُستخدم Service Role Key في المتصفح أو ملفات البناء أو Git.
- لا تنفذ المعاينة حذفاً أو تنظيفاً جماعياً أو تغييرات بنيوية أو Migrations على Production.
- أي كتابة اختبارية على البيانات الحية يجب أن تكون محدودة، مصرحاً بها، قابلة للعكس، ولا تفسد بيانات التشغيل. الافتراضي هو القراءة أولاً.
- اختبارات SQL وRPC الآلية تعمل على PostgreSQL مؤقت داخل GitHub Actions، ولا تنفذ Migrations على Supabase Production.

## متى يتم النشر؟

| الحدث | النتيجة |
|---|---|
| فتح/تحديث Pull Request إلى `main` | اختبارات CI ثم تحديث Worker المعاينة المشترك نفسه؛ رابط المعاينة ثابت ويعرض آخر نسخة نُشرت |
| Push أو merge إلى `main` | اختبارات CI ثم تحديث Worker المعاينة المشترك نفسه |
| Push أو merge إلى `main` مع تفعيل `PRODUCTION_AUTO_DEPLOY_ENABLED=true` وبعد نجاح الاختبارات | ينشر Workflow تلقائياً إلى `gfs` ثم ينفذ Smoke Test والتحقق من Supabase |

**لا يوجد `workflow_dispatch` للنشر ولا اختيار يدوي لهدف Production.** لا يؤدي نجاح CI أو دمج PR وحده إلى نشر Production؛ يجب أن تمر وظيفة النشر ببوابة Environment.

## إعداد بيئة Production للنشر التلقائي

1. افتح Repository → Settings → Environments → `production`.
2. احتفظ بالبيئة باسم `production` لأنها نقطة ربط أسرار الإنتاج.
3. أزل Required reviewers وأي Deployment protection rule تتطلب موافقة يدوية؛ وجودها سيوقف النشر التلقائي بعد الدمج.
4. تأكد أن Repository variable `PRODUCTION_AUTO_DEPLOY_ENABLED` قيمته `true`.

**مهم:** إعداد Required reviewers مستقل عن ملف Workflow ولا يمكن إلغاؤه بتعديل YAML. يجب إزالة شرط المراجعة من إعدادات GitHub Environment نفسها.

## Workflow

الملف: `.github/workflows/deploy-cloudflare.yml`.

يتضمن:
- Build وفحوص المصدر.
- Migrations/RPC واختبارات السلوك والتزامن على PostgreSQL مؤقت.
- فحوص توافق الواجهة مع قاعدة البيانات وميزانية الحزمة.
- نشر Preview إلى Worker مشترك واحد فقط (`garment-factory-system-preview`) مع تسلسل عمليات النشر ورفض commits القديمة، والتحقق من عنوان Supabase Production الفعلي.
- Job منفصل لنشر Production تلقائياً عند Push إلى `main` بعد نجاح الاختبارات، مع إعادة التحقق من SHA ونشر `gfs` وSmoke Test.

إذا غاب مفتاح Supabase أو بيانات Cloudflare يفشل Job بوضوح. لا يُسمح بنشر Worker دون Smoke Test يثبت عنوان Supabase المتوقع.

## سياسة عدد Workers

يجب أن يحتوي حساب المشروع على Workerين فقط:
- `garment-factory-system-preview` للمعاينة المشتركة.
- `gfs` للإنتاج.

كل PR يستخدم رابط المعاينة نفسه؛ نشر PR جديد يستبدل كود المعاينة السابقة. لذلك لا يمكن الاحتفاظ بمعاينات متزامنة مستقلة لعدة PRs. عند وجود أكثر من PR، افتح رابط المعاينة بعد آخر نشر ناجح لمعرفة أي نسخة معروضة. Workflow يضع كل عمليات النشر في مجموعة concurrency واحدة ويرفض Commit لم يعد أحدث Commit في مصدره.

## نشر معاينة محلياً

السكربت `tools/deploy-cloudflare.sh` مخصص للمعاينة المشتركة فقط، ويشترط:
- `BUILD_TARGET=preview`
- `SUPABASE_PRODUCTION_PUBLISHABLE_KEY`
- `CLOUDFLARE_API_TOKEN`
- `CLOUDFLARE_ACCOUNT_ID`

لا يحتوي السكربت على مسار نشر Production. لا تستخدم أوامر Wrangler محلية لنشر `gfs` أو تجاوز موافقة GitHub Environment.

## التراجع

احتفظ بنسخة Pages القديمة إلى أن يكتمل اختبار قبول Worker. لا توقف Pages ولا تغيّر DNS أو Supabase كجزء من إصلاحات التطبيق دون قرار منفصل. التراجع عن Worker الإنتاج يجب أن يتم عبر Workflow معتمد وبعد موافقة صريحة جديدة، وليس بتعديل ملفات الإنتاج يدوياً.
