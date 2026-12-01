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

**Supabase Testing للمعاينات**
- `SUPABASE_TEST_PROJECT_REF` في Actions Variables: معرّف مشروع/فرع اختبار خاص بـGarment Factory داخل نفس مؤسسة Supabase؛ لا تستخدم Production أو أي مشروع آخر.
- `SUPABASE_TEST_PUBLISHABLE_KEY` في Actions Secrets: المفتاح publishable الخاص ببيئة الاختبار.

**Supabase Production للنشر اليدوي فقط**
- `SUPABASE_PRODUCTION_PUBLISHABLE_KEY` في Actions Secrets: المفتاح publishable لمشروع Production المحدد في هذا المستودع.

يبني Workflow عنوان Production من الـProject Ref الثابت `xfttxitgwqvqztssbxra`، ويكوّن عنوان Testing من `SUPABASE_TEST_PROJECT_REF`. لا يُقبل عنوان Testing إذا ساوى Production أو لم يطابق الـref المحدد.

إذا لم تُضبط متغيرات Testing، تُنشر المعاينة بملفاتها الثابتة فقط وبإعداد Supabase فارغ (**fail-closed**)؛ لا يمكنها قراءة أو كتابة أي قاعدة بيانات. إذا ضُبط أحد متغيري Testing دون الآخر يفشل التحقق بدلاً من الرجوع إلى Production. أما اختيار `production` يدويًا فيتطلب مفتاح Production منفصلًا، وإلا يتوقف Workflow قبل النشر.

لا تضع Service Role Key في أي من هذه الإعدادات. لا تضع التوكن أو المفاتيح في ملفات المشروع أو في المتصفح أو في Git؛ مفتاح publishable ليس بديلاً عن صلاحيات RLS.

## متى يتم النشر؟

| الحدث | الهدف |
|---|---|
| فتح/تحديث Pull Request إلى `main` | Worker معاينة مستقل للـPR |
| Push أو merge إلى `main` | Worker المعاينة المشترك `garment-factory-system-preview` |
| تشغيل Workflow يدويًا واختيار `preview` | Worker المعاينة المشترك |
| تشغيل Workflow يدويًا واختيار `production` صراحةً | Worker الإنتاج `gfs` |

**حماية الإنتاج والترقية اليدوية:** الدمج إلى `main` أو تحديث أي PR لا ينشر Worker الإنتاج؛ بل يحدّث Worker المعاينة المناسب فقط. يمكن ترقية نفس كود أي فرع (بما فيه فرع المعاينة/PR) إلى Worker الإنتاج `gfs` يدويًا: افتح Actions → Deploy to Cloudflare Workers → Run workflow، واختر الفرع المطلوب من قائمة Branch، ثم اختر `production` في Target. هذا ينشر الكود الموجود على الفرع المحدد إلى `https://gfs.msfactory.workers.dev/`. اختيار `preview` يظل ينشر إلى Worker المعاينة ولا يلمس `gfs`. لا يحدث نشر إنتاج تلقائيًا.

**عزل قواعد البيانات:** `preview/config.js` قالب فارغ؛ `tools/build-static.js` يحقن الإعدادات من بيئة البناء فقط. كل PR وPush إلى `main` يستخدمان Supabase Testing المحددة صراحةً، أو يُنشئان معاينة static-only إذا لم تُضبط بيانات الاختبار. لا يجوز أن تتصل أي معاينة بقاعدة Production. خادم `tools/preview_server.py` يستخدم PostgreSQL المحلي ويولّد `OB_LOCAL` بنفسه.

## بوابة النشر

Workflow: `.github/workflows/deploy-cloudflare.yml`.

يتضمن البناء، migrations وRPC contract، اختبارات السلوك والتزامن، فحوص توافق الواجهة مع قاعدة البيانات، فحوص المصدر، ميزانية الحزمة، التحقق من Wrangler، ثم النشر وsmoke test واتصال Supabase عند توافر الأسرار.

إذا لم تتوفر أسرار Cloudflare، يمكن أن تنجح اختبارات المصدر بينما يتم تخطي خطوة النشر؛ اقرأ ملخص الـWorkflow ولا تعتبر نجاح البناء وحده دليلًا على تحديث Worker.

## النشر اليدوي

يجب تحديد الهدف صراحةً قبل تشغيل السكربت؛ لن يخمّن السكربت أن المطلوب Production.

**معاينة آمنة بلا قاعدة بيانات** (تُستخدم عندما لا تكون بيئة Testing مجهزة):
```bash
BUILD_TARGET=preview bash tools/deploy-cloudflare.sh
```

**معاينة وظيفية** بعد إعداد مشروع Testing مستقل:
```bash
BUILD_TARGET=preview SUPABASE_TEST_PROJECT_REF=<20-char-testing-ref> SUPABASE_TEST_PUBLISHABLE_KEY=<testing-publishable-key> bash tools/deploy-cloudflare.sh
```

**Production** — هذا هو مسار الترقية اليدوية لنسخة الفرع المحدد إلى Worker الإنتاج `gfs`؛ لا يتم تشغيله تلقائيًا:
```bash
BUILD_TARGET=production SUPABASE_PRODUCTION_PUBLISHABLE_KEY=<production-publishable-key> bash tools/deploy-cloudflare.sh
```

السكربت يقيد Preview إلى Worker المعاينة المشترك `garment-factory-system-preview`، ويقيد Production إلى `gfs`. يرفض إعداد Testing الجزئي أو الذي يشير إلى Production، ويتوقف إذا غاب مفتاح Production. لا تضع أي مفتاح في Git أو سجل الأوامر؛ مرره من مدير أسرار آمن.

## التراجع

احتفظ بنسخة Pages إلى أن يكتمل اختبار قبول Worker. لا توقف Pages ولا تغيّر DNS أو Supabase كجزء من إصلاحات التطبيق دون قرار منفصل. التراجع عن Worker يجب أن يتم عبر نشر commit معروف سليم ومراجعته، لا بتعديل ملفات الإنتاج يدويًا.
