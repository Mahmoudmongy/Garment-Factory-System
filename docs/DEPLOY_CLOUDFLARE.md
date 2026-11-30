# النشر على Cloudflare Workers + Static Assets

> **آخر مراجعة:** 2026-11-30

التطبيق الثابت يُبنى من `preview/` إلى `dist/` بواسطة `npm run build`. Worker الحالي يقدم Static Assets؛ المتصفح يتصل بـ Supabase مباشرة باستخدام جلسة المستخدم وpublishable key.

## إعداد Wrangler

ملف `wrangler.jsonc` هو مصدر إعداد النشر:
- Worker الإنتاج: `garment-factory-system`.
- Worker معاينة PR: `garment-factory-system-pr-<رقم PR>`.
- Push أو merge إلى `main` يحدّث Worker معاينة مشتركًا: `garment-factory-system-preview`.
- النشر اليدوي إلى preview يستخدم Worker المعاينة المشترك نفسه.
- مجلد الملفات: `./dist`.
- Workers.dev subdomain: `msfactory`.

## الروابط

- الإنتاج (الوحيد): `https://garment-factory-system.msfactory.workers.dev`

مشروع Cloudflare Pages القديم (`garment-factory`) كان بيقدم نفس الملفات من
مسار تاني. اتساب لأن حد ممكن يكون محفوظ عنده اللينك، لكنه **مش بيتحدّث**
مع الـWorker — أي تعديل بيتنشر على Workers بس. متحققش من أي تغيير عليه.

## أسرار GitHub Actions

من GitHub → Settings → Secrets and variables → Actions:
- `CLOUDFLARE_API_TOKEN`: توكن بصلاحية Workers Scripts Edit المناسبة للحساب.
- `CLOUDFLARE_ACCOUNT_ID`: معرّف حساب Cloudflare.

لا تضع التوكن في ملفات المشروع أو في المتصفح أو في Git. مفتاح Supabase publishable مخصص للمتصفح وليس بديلًا عن service-role key.

## متى يتم النشر؟

| الحدث | الهدف |
|---|---|
| فتح/تحديث Pull Request إلى `main` | Worker معاينة مستقل للـPR |
| Push أو merge إلى `main` | Worker المعاينة المشترك `garment-factory-system-preview` |
| تشغيل Workflow يدويًا واختيار `preview` | Worker المعاينة المشترك |
| تشغيل Workflow يدويًا واختيار `production` صراحةً | Worker الإنتاج `garment-factory-system` |

**حماية الإنتاج:** الدمج إلى `main` لا ينشر Worker الإنتاج؛ إنه يحدّث المعاينة المشتركة فقط. نشر `garment-factory-system` يتطلب تشغيل Workflow يدويًا واختيار `production` صراحةً. لا تغيّر هذا الفصل أو تنشر الإنتاج تلقائيًا دون قرار صريح من صاحب المشروع.

## بوابة النشر

Workflow: `.github/workflows/deploy-cloudflare.yml`.

يتضمن البناء، migrations وRPC contract، اختبارات السلوك والتزامن، فحوص توافق الواجهة مع قاعدة البيانات، فحوص المصدر، ميزانية الحزمة، التحقق من Wrangler، ثم النشر وsmoke test واتصال Supabase عند توافر الأسرار.

إذا لم تتوفر أسرار Cloudflare، يمكن أن تنجح اختبارات المصدر بينما يتم تخطي خطوة النشر؛ اقرأ ملخص الـWorkflow ولا تعتبر نجاح البناء وحده دليلًا على تحديث Worker.

## نشر يدوي اختياري

```bash
npm ci
bash tools/deploy-cloudflare.sh
```

## التراجع

احتفظ بنسخة Pages إلى أن يكتمل اختبار قبول Worker. لا توقف Pages ولا تغيّر DNS أو Supabase كجزء من إصلاحات التطبيق دون قرار منفصل. التراجع عن Worker يجب أن يتم عبر نشر commit معروف سليم ومراجعته، لا بتعديل ملفات الإنتاج يدويًا.
