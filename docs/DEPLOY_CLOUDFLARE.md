# النشر على Cloudflare Workers + Static Assets

> **آخر مراجعة:** 2026-12-01

التطبيق الثابت يُبنى من `preview/` إلى `dist/` بواسطة `npm run build`. Worker الحالي يقدم Static Assets؛ المتصفح يتصل بـ Supabase مباشرة باستخدام جلسة المستخدم وpublishable key.

## إعداد Wrangler

ملف `wrangler.jsonc` هو مصدر إعداد النشر:
- Worker الإنتاج الحالي: `gfs`.
- Worker معاينة PR: `garment-factory-system-pr-<رقم PR>`.
- Push أو merge إلى `main` يحدّث Worker معاينة مشتركًا: `garment-factory-system-preview`.
- النشر اليدوي إلى preview يستخدم Worker المعاينة المشترك نفسه.
- مجلد الملفات: `./dist`.
- Workers.dev subdomain: `msfactory`.

## الروابط

- الإنتاج (الرابط المعتمد): `https://gfs.msfactory.workers.dev/`

مشروع Cloudflare Pages القديم (`garment-factory`) كان بيقدم نفس الملفات من
مسار تاني. اتساب لأن حد ممكن يكون محفوظ عنده اللينك، لكنه **مش بيتحدّث**
مع الـWorker — أي تعديل بيتنشر على Workers بس. متحققش من أي تغيير عليه.

## إعدادات GitHub Actions

من GitHub → Settings → Secrets and variables → Actions:

**Cloudflare**
- `CLOUDFLARE_API_TOKEN`: توكن بصلاحية Workers Scripts Edit المناسبة للحساب.
- `CLOUDFLARE_ACCOUNT_ID`: معرّف حساب Cloudflare.

**Supabase Production**
- `SUPABASE_PRODUCTION_PUBLISHABLE_KEY`: المفتاح Publishable الخاص بمشروع Production المحدد في هذا المستودع.
- عنوان المشروع ثابت: `https://xfttxitgwqvqztssbxra.supabase.co`.

يستخدم كل من Worker المعاينة وWorker الإنتاج نفس قاعدة Production، مع استخدام Publishable Key فقط وترك حماية البيانات لصلاحيات RLS. لا تضع Service Role Key في إعدادات الواجهة أو ملفات البناء أو Git.

## متى يتم النشر؟

| الحدث | الهدف |
|---|---|
| فتح/تحديث Pull Request إلى `main` | Worker معاينة مستقل للـPR ومتصل بقاعدة Production |
| Push أو merge إلى `main` | تحديث Worker المعاينة المشترك، دون نشر Production |
| موافقة المستخدم الصريحة على Commit محدد عبر بوابة Production المحمية | نشر تلقائي إلى Worker الإنتاج `gfs` بعد نجاح جميع الفحوص |

**قاعدة المعاينة:** جميع معاينات Cloudflare تتصل بقاعدة Production الفعلية. يجب أن تكون اختبارات المعاينة غير إتلافية؛ لا حذف أو تنظيف جماعي أو تغييرات بنيوية أو Migrations على قاعدة Production من خلال المعاينة. أي كتابة اختبارية يجب أن تكون محدودة ومصرحاً بها وقابلة للعكس.

**بوابة نشر Production:** لا يوجد تشغيل يدوي لـWorkflow ولا اختيار يدوي لهدف Production. بعد نجاح CI والمراجعات، يطلب النظام موافقة المستخدم على Commit محدد عبر GitHub Environment محمي. عند منح الموافقة، يستكمل Workflow النشر تلقائياً إلى `gfs` ثم ينفذ Smoke Test والتحقق من الاتصال. لا تُقبل موافقة قديمة إذا تغير Commit بعد طلبها. يجب إعداد GitHub Environment باسم `production` مع المستخدم صاحب المشروع كمراجع مطلوب؛ لا تعتبر البوابة فعالة حتى يتم التحقق من إعداد Required reviewers فعلياً.

## بوابة النشر

Workflow: `.github/workflows/deploy-cloudflare.yml`.

يتضمن البناء، migrations وRPC contract على PostgreSQL مؤقت، اختبارات السلوك والتزامن، فحوص توافق الواجهة مع قاعدة البيانات، فحوص المصدر، ميزانية الحزمة، التحقق من Wrangler، ثم نشر المعاينة أو النشر الإنتاجي بعد الموافقة، مع Smoke Test واتصال Supabase.

إذا لم تتوفر أسرار Cloudflare أو مفتاح Production، يفشل النشر بوضوح. لا تعتبر نجاح البناء وحده دليلاً على تحديث Worker أو اتصال قاعدة البيانات.

## نشر محلي

لا تستخدم أوامر نشر محلية لتجاوز بوابة موافقة Production. النشر الإنتاجي يتم حصراً من GitHub Actions بعد موافقة المستخدم عبر Environment المحمي. يمكن استخدام أوامر النشر المحلية للمعاينة فقط عند الحاجة، وبما يتفق مع قواعد هذا الملف.

## التراجع

احتفظ بنسخة Pages إلى أن يكتمل اختبار قبول Worker. لا توقف Pages ولا تغيّر DNS أو Supabase كجزء من إصلاحات التطبيق دون قرار منفصل. التراجع عن Worker يجب أن يتم عبر نشر commit معروف سليم ومراجعته، لا بتعديل ملفات الإنتاج يدويًا.
