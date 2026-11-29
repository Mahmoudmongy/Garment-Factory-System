# التحقق المحلي والآلي

> **آخر مراجعة:** 2026-11-26  
> الأوامر الفعلية المعتمدة موجودة في `package.json` و`.github/workflows/deploy-cloudflare.yml`. لا تعتمد على أرقام assertions أو migration counts من لقطات قديمة.

## 1. فحوص المصدر السريعة

بعد تثبيت Node.js (20 أو أحدث) وPython 3:

```bash
npm run check:all
node tools/test_local_dates.js
npm run build
```

`check:all` يشمل فحوص SQL وخرائط الأكواد والصلاحيات والشاشات واستدعاءات الجداول وفلاتر الـviews والاستيرادات وعقد رسائل الخطأ وصحة JavaScript والتواريخ وميزانية الحجم واختبار Realtime واختبار حد منتصف الليل بالتوقيت المصري.

لتشغيل فحص منفرد:

```bash
npm run check:imports
npm run check:errors
npm run check:sql
npm run check:perf
```

## 2. اختبارات قاعدة البيانات والسلوك

```bash
npm run test:db
```

هذا المسار يحتاج Docker ويشغّل قاعدة PostgreSQL محلية مع shims لخدمات Supabase اللازمة للاختبارات. لا تستخدمه على قاعدة الإنتاج ولا تضع بيانات اتصال الإنتاج في متغيرات البيئة الخاصة به.

ملفات الاختبارات والأدوات:
- `supabase/tests/` — اختبارات SQL.
- `tools/run_sql_tests.py` — مشغل مجموعات السلوك.
- `tools/test_rpc_contract.py` — مطابقة migrations وتواقيع RPC.
- `tools/test_concurrent_returns.py` — اختبار التزامن في مرتجعات العملاء.
- `tools/test_concurrent_payment_allocations.py` — اختبار منع تخصيص إيصال العميل نفسه مرتين بالتزامن.
- `tools/test_concurrent_worker_payments.py` — اختبار منع صرف استحقاق العامل مرتين بالتزامن.
- `tools/test_concurrent_supplier_payments.py` — اختبار منع تكرار سداد المورد عند إعادة الطلب بالتزامن.
- `tools/check_ui_contract.py` و`tools/check_view_columns.py` — مطابقة الواجهة مع قاعدة البيانات.

## 3. بوابة GitHub Actions

Workflow الأساسي: `.github/workflows/deploy-cloudflare.yml`.

قبل النشر، يجب أن ينجح:
1. البناء.
2. تطبيق migrations على PostgreSQL اختبارية من الصفر.
3. عقد RPC واختبارات السلوك والتزامن.
4. مطابقة UI/database وقراءة الأعمدة.
5. فحوص المصدر والتواريخ ورسائل الأخطاء والاستيرادات.
6. ميزانية حجم الملفات.
7. فحص إعداد Wrangler.
8. النشر على Worker المعاينة للـPR ثم smoke test واتصال Supabase.

على `main`، نفس البوابة تسبق نشر Worker الإنتاج.

## 4. ما لا تثبته الاختبارات المحلية

- لا تثبت وحدها تجربة المتصفح الفعلية على كل مقاسات الشاشة.
- لا تثبت زمن أول رسم أو Lighthouse أو الأداء على 1000+ أمر.
- لا تثبت كل إعدادات Supabase Auth/Storage أو إعدادات Cloudflare الحية.
- لا تثبت سلامة بيانات الإنتاج إلا إذا أُجري تدقيق منفصل read-only على المشروع الفعلي.

سجّل دائمًا commit SHA والبيئة والأمر وexit code وملخص النتيجة. لا تنقل نتيجة اختبار قديم إلى commit جديد دون إعادة تشغيله.


## 5. دورة الإلغاء المالي

- `supabase/tests/031_financial_document_voids.test.sql` يغطي إلغاء دفعات المورد والمصروفات والتحويلات والمشتريات، وإعادة الطلب بنفس idempotency key، ومنع تكرار العكس.
- إلغاء الشراء يختبر أن الكمية ما زالت متاحة في المخزن الأصلي؛ إذا خرجت الكمية أو استُهلكت، يجب أن يفشل الإلغاء دون تسجيل حركة عكس جزئية.
- اختبارات التزامن للرواتب والموردين تُشغّل على قاعدة CI المؤقتة فقط، ولا تكتب على Production.
