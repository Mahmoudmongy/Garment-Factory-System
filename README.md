# نظام إدارة مصنع ملابس (CMT)

تطبيق ويب عربي RTL لإدارة تشغيل مصنع ملابس: أوامر تشغيل، مراحل الإنتاج، البانلات،
العمال، الأجور بالقطعة، الخامات، المخازن، العملاء، والخزنة. شغّال كـ PWA على الموبايل.

## المكدّس

| الطبقة | التقنية |
|---|---|
| الواجهة | HTML/CSS/JS بدون build — `preview/` |
| البيانات | Supabase (PostgREST + Auth + PostgreSQL 15) |
| المنطق | دوال `rpc_*` في القاعدة — كل كتابة بتعدي من دالة مخولة |
| الأمان | RLS: قراءة فقط للجداول، وكل كتابة عبر `rpc_*` |
| التشغيل | Cloudflare Workers + Static Assets أو `server.js` على Railway |

**القاعدة هي مصدر الحقيقة الوحيد.** مفيش رصيد مخزّن: كل رصيد بيتحسب من صفوف الـ ledger
وقت القراءة.

## التشغيل السريع

```bash
export SUPABASE_URL='https://xfttxitgwqvqztssbxra.supabase.co'
export SUPABASE_PUBLISHABLE_KEY='sb_publishable_...'
npm start        # http://localhost:3000
```

الإعداد الكامل من الصفر (الجداول، أول أدمن، النشر): [`docs/SETUP.md`](docs/SETUP.md).

## النشر

النشر يتم على **Cloudflare Workers مع Static Assets** باستخدام `wrangler.jsonc`
وGitHub Actions. كل Pull Request وتحديث لـ`main` يُنشر على Worker معاينة مشترك واحد
`garment-factory-system-preview`، ولا تُنشأ Workers إضافية للفروع أو PRs.

Worker الإنتاج `gfs` ورابطه `https://gfs.msfactory.workers.dev/`. بعد دمج PR في `main`
بموافقة صريحة من المستخدم، يؤدي Push الناتج إلى نشر Production تلقائيًا بعد نجاح
البناء والاختبارات، بشرط أن يكون `PRODUCTION_AUTO_DEPLOY_ENABLED=true` وأن تكون
بيئة GitHub `production` جاهزة. لا يوجد تشغيل يدوي منفصل لنشر Production.
الدليل الكامل: [`docs/DEPLOY_CLOUDFLARE.md`](docs/DEPLOY_CLOUDFLARE.md).

## الاختبارات

```bash
bash tools/run_db_tests_local.sh   # اختبارات SQL والسلوك على Postgres محلي (محتاج Docker)
python3 tools/static_sql_check.py  # فحص SQL بدون قاعدة بيانات
```

## المستندات

- [`docs/PROJECT_INDEX.md`](docs/PROJECT_INDEX.md) — فهرس المشروع ونقطة البداية للتوثيق
- [`PROJECT_STATE.md`](PROJECT_STATE.md) — الحالة الحالية وآخر نتائج التدقيق
- [`docs/ANALYSIS.md`](docs/ANALYSIS.md) — تحليل المشروع المرجعي ومقارنة الحالة
- [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) — الطبقات والقواعد المعمارية
- [`docs/PERMISSIONS.md`](docs/PERMISSIONS.md) — نظام الصلاحيات والأدوار
- [`docs/SETUP.md`](docs/SETUP.md) — التنصيب والنشر خطوة بخطوة
- [`docs/FINANCIAL_SCOPE.md`](docs/FINANCIAL_SCOPE.md) — حدود التكلفة والمحاسبة والمرتجعات
- [`docs/OPEN_BUSINESS_DECISIONS.md`](docs/OPEN_BUSINESS_DECISIONS.md) — القرارات التي تحتاج اعتماد صاحب المصنع والمحاسب
- [`docs/MIGRATIONS.md`](docs/MIGRATIONS.md) — سجل الترحيلات ومصدر الحقيقة
- [`docs/WAREHOUSE_RECEIVING_AUDIT.md`](docs/WAREHOUSE_RECEIVING_AUDIT.md) — تشخيص استلام العميل ودورة المخازن
- [`docs/SECURITY_HARDENING.md`](docs/SECURITY_HARDENING.md) — تدقيق صلاحيات RPC ومخاطر الدالة المؤقتة
- [`tools/rpc_acl_audit.sql`](tools/rpc_acl_audit.sql) — استعلام قراءة فقط لجرد صلاحيات الدوال

## الأسرار

المتصفح بيشوف **URL + publishable key بس**. مفتاح `service_role` وكلمة سر القاعدة
للتنصيب المحلي فقط وعمرهم ما يدخلوا الريبو.
