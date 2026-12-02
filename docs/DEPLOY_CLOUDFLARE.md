# النشر على Cloudflare Workers + Static Assets

> **آخر مراجعة:** 2026-12-02

التطبيق الثابت يُبنى من `preview/` إلى `dist/` بواسطة `npm run build`. Worker يقدم Static Assets، والمتصفح يتصل بمشروع Supabase Production المعتمد باستخدام جلسة المستخدم وPublishable Key فقط.

## إعداد Wrangler

ملف `wrangler.jsonc` هو مصدر إعداد النشر:

- Worker الإنتاج الوحيد: `gfs`.
- Worker المعاينة الوحيد: `garment-factory-system-preview`.
- جميع Pull Requests وتحديثات `main` تستخدم Worker المعاينة المشترك نفسه؛ لا يتم إنشاء Worker لكل PR.
- عمليات نشر المعاينة متسلسلة، وتُرفض commits القديمة حتى لا تستبدل معاينة أحدث.
- مجلد الملفات: `./dist`.
- Workers.dev subdomain: `msfactory`.

## الروابط

- الإنتاج: `https://gfs.msfactory.workers.dev/`
- المعاينة المشتركة: `https://garment-factory-system-preview.msfactory.workers.dev/`

مشروع Cloudflare Pages القديم (`garment-factory`) لا يُحدّث مع Workers؛ لا تعتبره دليلاً على نشر النسخة الحالية.

## إعدادات GitHub Actions

من GitHub → Settings → Secrets and variables → Actions:

**Repository secrets**

- `CLOUDFLARE_API_TOKEN`: توكن بصلاحية Workers Scripts Edit المناسبة للحساب.
- `CLOUDFLARE_ACCOUNT_ID`: معرّف حساب Cloudflare.
- `SUPABASE_PRODUCTION_PUBLISHABLE_KEY`: مفتاح Publishable الخاص بمشروع Production المحدد أدناه.

لا توجد متغيرات تفعيل للنشر التلقائي.

## قاعدة البيانات في المعاينة والإنتاج

Worker المعاينة المشترك وWorker الإنتاج فقط يتصلان بقاعدة Supabase Production `xfttxitgwqvqztssbxra` نفسها باستخدام Publishable Key فقط.

- لا توجد قاعدة Testing بديلة لمعاينات Cloudflare حاليًا.
- Worker المعاينة مستقل عن Worker الإنتاج؛ مشاركة قاعدة البيانات لا تعني نشر كود المعاينة على `gfs`.
- لا يُستخدم Service Role Key في المتصفح أو ملفات البناء أو Git.
- تعامل مع أي كتابة من المعاينة باعتبارها كتابة على Production؛ لا تستخدم المعاينة لإنشاء أو تعديل أو حذف أو اعتماد بيانات مالية أو مخزنية أو تشغيلية.
- لا تنفذ المعاينة Migrations أو حذفاً أو تنظيفاً جماعياً أو تغييرات بنيوية على Production.
- Smoke Test لا ينفذ حركات تجارية: يختبر الملفات، ويرسل بيانات دخول وهمية مرفوضة إلى Auth، ويؤكد رفض قراءة جدول الصلاحيات دون جلسة.
- اختبارات SQL وRPC والسلوك والتزامن الآلية تعمل على PostgreSQL مؤقت داخل GitHub Actions، ولا تنفذ Migrations على Supabase Production.

## متى يتم النشر؟

| الحدث | النتيجة |
|---|---|
| فتح/تحديث Pull Request إلى `main` | اختبارات CI ثم تحديث Worker المعاينة المشترك؛ لا نشر Production |
| Push أو merge إلى `main` | اختبارات CI ثم تحديث Worker المعاينة المشترك فقط |
| `workflow_dispatch` مع `target=preview` | نشر المعاينة المشتركة فقط |
| `workflow_dispatch` مع `target=production` من `Mahmoudmongy` على `main` | يبدأ Job الإنتاج بعد نجاح CI، ثم ينتظر موافقة GitHub Environment `production` المحمية |

**لا يوجد نشر تلقائي إلى Production عند Push أو merge.** لا يكفي نجاح CI أو دمج PR للموافقة على النشر.

## بوابة Production الإلزامية

قبل السماح بأي نشر Production:

1. افتح Repository → Settings → Environments → `production`.
2. تأكد أن البيئة موجودة وأنها تتطلب Required reviewers وموافقة صريحة قبل تنفيذ Job.
3. لا تزل Required reviewers ولا تسمح بالموافقة الآلية أو تجاوز الحماية.
4. لا تشغّل Workflow باختيار `production` إلا بعد قرار صريح من مالك المشروع على الـCommit المقصود.
5. لا يعمل Job إلا إذا كان التشغيل من حساب `Mahmoudmongy` وعلى فرع `main` وباختيار `target=production`.
6. يعيد Workflow فحص SHA فرع `main` قبل النشر؛ إذا تغير Commit يتوقف Job.
7. إذا تعذر التحقق من إعداد الحماية، لا تنفذ نشر Production.

## Workflow

الملف: `.github/workflows/deploy-cloudflare.yml`.

يتضمن:

- Build وفحوص المصدر.
- Migrations/RPC واختبارات السلوك والتزامن على PostgreSQL مؤقت.
- فحوص توافق الواجهة مع قاعدة البيانات وميزانية الحزمة.
- نشر Preview إلى Worker مشترك واحد فقط مع تسلسل عمليات النشر ورفض commits القديمة.
- Job منفصل لنشر Production لا يعمل إلا من خلال dispatch صريح من المالك على `main`، ثم بوابة Environment المحمية، وإعادة التحقق من SHA وSmoke Test.

إذا غاب مفتاح Supabase أو بيانات Cloudflare يفشل Job بوضوح. لا يُسمح بنشر Worker دون Smoke Test يثبت عنوان Supabase المتوقع.

## سياسة عدد Workers

يجب أن يحتوي حساب المشروع على Workerين فقط:

- `garment-factory-system-preview` للمعاينة المشتركة.
- `gfs` للإنتاج.

كل PR يستخدم رابط المعاينة نفسه؛ نشر PR جديد يستبدل كود المعاينة السابقة. لذلك لا يمكن الاحتفاظ بمعاينات متزامنة مستقلة لعدة PRs. عند وجود أكثر من PR، افتح رابط المعاينة بعد آخر نشر ناجح لمعرفة أي نسخة معروضة.

## نشر معاينة محلياً

السكربت `tools/deploy-cloudflare.sh` مخصص للمعاينة المشتركة فقط، ويشترط:

- `BUILD_TARGET=preview`
- `SUPABASE_PRODUCTION_PUBLISHABLE_KEY`
- `CLOUDFLARE_API_TOKEN`
- `CLOUDFLARE_ACCOUNT_ID`

لا يحتوي السكربت على مسار نشر Production. لا تستخدم أوامر Wrangler محلية لنشر `gfs` أو تجاوز موافقة GitHub Environment.

## التراجع

احتفظ بنسخة Pages القديمة إلى أن يكتمل اختبار قبول Worker. لا توقف Pages ولا تغيّر DNS أو Supabase كجزء من إصلاحات التطبيق دون قرار منفصل. التراجع عن Worker الإنتاج يجب أن يتم عبر Workflow معتمد وبعد موافقة صريحة جديدة، وليس بتعديل ملفات الإنتاج يدوياً.
