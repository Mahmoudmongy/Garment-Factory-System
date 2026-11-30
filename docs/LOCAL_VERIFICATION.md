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


- `tools/check_model_photo_preview.py` — يتحقق من أن معاينة الصورة في إنشاء الأمر وتفاصيل الأمر تستخدم نفس نافذة التكبير، وأن الإغلاق بالضغط خارجها أو Escape متاح.
- `tools/check_customer_invoice_delivery.py` — يثبت أن شاشة العميل تصدر الفاتورة من أذون التسليم، ولا ترسل مبلغًا يدويًا أو تستدعي RPC الفاتورة اليدوية القديمة، ويتحقق من اختبارات خصم الدفعات وعرض المتبقي.

## 6. نتيجة CI النهائية — PR #47

على commit `10f208053542b7eee2c3423a00acbd3bb8246aab` (Deploy workflow #522، Secret scan #451):
- إعادة بناء قاعدة الاختبار من 98 migration.
- RPC contract: 84 passed / 0 failed.
- SQL suites: 45/45 passed، وتشمل اختبارات 029 و030 و031.
- تزامن مرتجعات العملاء: passed.
- تزامن تخصيص دفعات العملاء: passed.
- تزامن دفعات العامل: passed.
- تزامن إعادة طلب سداد المورد: passed.
- UI/database contract وSource/Error contract وBundle budget: passed.
- Secret scan: passed.
- Preview Worker: `https://garment-factory-system-pr-47.msfactory.workers.dev/`.
- Model photo preview contract: 12/12 passed، بما فيها تجديد رابط الصورة الموقّع عند فتح معاينة تفاصيل الأمر.
- Customer invoice delivery contract: 11/11 passed؛ شاشة العميل تستخدم إذن التسليم ولا ترسل مبلغًا يدويًا، والاختبار يثبت خصم الدفعات السابقة وعرض المتبقي.
- Payroll pay-basis fixture: تاريخ بدء الأجر الشهري مثبت على أول الشهر قبل 3 أشهر، لتظل توقعات 4 أشهر ثابتة حتى في آخر يوم من الشهر.
- Preview smoke: 42/42 checks passed.
