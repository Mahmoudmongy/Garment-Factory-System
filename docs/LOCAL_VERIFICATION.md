# التحقق المحلي والآلي

> **آخر مراجعة:** 2026-12-02  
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

المعاينة عبر `tools/preview_server.py` تستخدم قاعدة PostgreSQL المحلية وتولّد `OB_LOCAL=true` تلقائيًا؛ لا تعتمد على `preview/config.js` ولا تتصل بـSupabase. أما `server.js` فيحتاج `SUPABASE_URL` و`SUPABASE_PUBLISHABLE_KEY` صراحةً؛ وجّهها إلى بيئة Testing فقط عند التطوير.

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

قبل نشر أي معاينة، يجب أن ينجح:

1. البناء.
2. تطبيق migrations على PostgreSQL اختبارية من الصفر.
3. عقد RPC واختبارات السلوك والتزامن.
4. مطابقة UI/database وقراءة الأعمدة.
5. فحوص المصدر والتواريخ ورسائل الأخطاء والاستيرادات.
6. ميزانية حجم الملفات.
7. فحص إعداد Wrangler.
8. فحص إعداد Wrangler وملف النشر اليدوي باستخدام `bash -n tools/deploy-cloudflare.sh`.
9. Pull Request وPush إلى `main` يحدّثان Worker المعاينة المشترك `garment-factory-system-preview`، مع رفض commits القديمة.
10. المعاينة متصلة بمشروع Supabase Production عبر Publishable Key؛ لذلك لا تنفذ عليها عمليات حفظ أو اعتماد أو إلغاء أو حركات مالية/مخزنية اختبارية.
11. Smoke Test للمعاينة يقتصر على الملفات، ورفض بيانات دخول وهمية، والتحقق من رفض قراءة الصلاحيات دون جلسة. استجابات 400/401 المتوقعة من هذه الاختبارات ليست أخطاء تطبيق بحد ذاتها.
12. اختبارات SQL/RPC والسلوك والتزامن تعمل على PostgreSQL مؤقت داخل CI، ولا تكتب إلى Supabase Production.

**نشر Production منفصل تماماً عن Push وmerge إلى `main`.** لا يعمل إلا عبر `workflow_dispatch` مع اختيار `target=production` من حساب `Mahmoudmongy` على `main`، وبعد موافقة GitHub Environment `production` المحمية. لا تستخدم متغير تفعيل تلقائي ولا تعتبر نجاح CI موافقة على النشر.

فحص سياسة النشر ضمن `python3 tools/check_preview_config.py` ويجب أن يرفض أي Workflow يسمح بنشر Production تلقائيًا عند Push أو من فرع غير `main`.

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

على commit `5e94426a15e539cb91b2ea74be6a74464fda8f88` (Deploy workflow #558، Secret scan #528):
- إعادة بناء قاعدة الاختبار من **99 migration**.
- RPC contract: **84 passed / 0 failed**.
- SQL suites: **46/46 passed**؛ اختبار `031_financial_document_voids.test.sql` يتضمن **39 assertion**.
- اختبارات التزامن الخمسة: مرتجعات العملاء، اعتماد إشعار دائن للمرتجع، تخصيص دفعات العملاء، دفعات العامل، وإعادة طلب سداد المورد — **كلها passed**.
- UI/database contract وSource/Error contract وBundle budget: **passed**.
- Secret scan: **passed**.
- Model photo preview contract: **12/12 passed**.
- Customer invoice delivery contract: **11/11 passed**.
- Preview Worker: `https://garment-factory-system-pr-47.msfactory.workers.dev/`.
- Preview smoke: **42/42 checks passed**، بما فيها اتصال Supabase.
- هذا التحقق يخص فرع PR والمعاينة فقط؛ لا يثبت اختبارًا بصريًا يدويًا على الهاتف والكمبيوتر، ولا يعني تطبيق migrations أو نشر Worker الإنتاج.
