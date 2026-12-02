# تقرير الصيانة اليومية — 2026-12-02

## النطاق

- المستودع: `Mahmoudmongy/Garment-Factory-System`
- Supabase: `xfttxitgwqvqztssbxra`
- حساب Cloudflare: `m.mongy.hr@gmail.com`
- Production Worker الفعلي حسب `AGENTS.md` وحساب Cloudflare: `gfs`؛ الاسم `garment-factory-system` ليس Worker الإنتاج الحالي.
- نافذة السجلات: 2026-12-01 02:37:52 UTC إلى 2026-12-02 01:41:28 UTC.

## GitHub والحالة

- `main`: `ded7c97580ae77e0e0ad6c9ee5eb147f6ea64ea6` — Commit بعنوان `ci: deploy production automatically after main merge`.
- PR #57 و#58 و#59 مدمجة؛ PR #56 مغلق باعتباره مستبدلاً بـ#58.
- PR #60 مفتوح، تغييرات توثيقية فقط؛ PR #62 مفتوح لإعادة بوابة موافقة Production.
- أحدث CI على Commit `ded7c97580ae77e0e0ad6c9ee5eb147f6ea64ea6`: Run [46634502247](https://github.com/Mahmoudmongy/Garment-Factory-System/actions/runs/46634502247) انتهى بنجاح وشغّل Job الإنتاج.
- CI الخاص بـPR #62 على Commit `4ef34c4424e8981d89735717307d31d1956ac068`: Run [46791033506](https://github.com/Mahmoudmongy/Garment-Factory-System/actions/runs/46791033506) انتهى بنجاح؛ 51/51 SQL suites، و84 assertions، و6 اختبارات تزامن، و12/12 model preview، و11/11 invoice delivery. Production job تخطّى التنفيذ كما هو مطلوب.

## أخطاء التطبيق والخدمات

### سجل أخطاء التطبيق

- سجل واحد فقط في `public.app_errors`: `E_REALTIME_SOCKET` على الشاشة `realtime`، عملية واحدة عند 2026-12-01 07:27:50 UTC، وما زال غير محلول.
- `preview/js/95-realtime.js` يحتوي بالفعل على إعادة اتصال، ولا يسجل هذا الخطأ إلا بعد خمس محاولات فاشلة متتالية مع حد تسجيل كل 15 دقيقة.
- لا توجد أخطاء Realtime مقابلة في سجلات الخدمة ولا تكرار لاحق في `app_errors`. لا يوجد دليل كافٍ لإجراء تعديل جديد.

### Supabase

- PostgreSQL: 22 خطأ `42501` من PostgREST عند محاولة قراءة `/rest/v1/permissions` دون جلسة؛ تتطابق مع 22 استجابة HTTP 401.
- Auth: 22 محاولة دخول ببيانات اختبار وهمية إلى `/auth/v1/token` رُفضت بـHTTP 400. هذه سلوكيات Smoke Test السلبية المتوقعة وليست فشل دخول مستخدم فعلي.
- خطأ `42702` واحد: استعلام تشخيصي سابق من mgmt-api استخدم `quantity` غير مؤهل مع وجود العمود في أكثر من مصدر؛ ليس استدعاءً من واجهة التطبيق.
- Edge logs: 1,260 استجابة 200، و87 WebSocket 101، و22 استجابة 400، و22 استجابة 401؛ لم تظهر استجابات 5xx.
- Realtime logs تعرض تهيئة وإيقاف الاتصالات عند عدم وجود مشتركين وبدء replication بصورة طبيعية؛ لم تظهر رسائل error/warning في النافذة.
- `public.schema_migrations`: 105 سجلًا، آخرها `0104_worker_portal_net_due.sql` عند 2026-11-30 22:37:30 UTC. لم تتغير قاعدة البيانات أو migrations في هذه الصيانة.
- Advisors: 107 SECURITY DEFINER warnings، و7 RLS auth-initplan، و2 mutable search_path، و5 multiple permissive policies، وتحذير واحد Leaked Password Protection، وتحذير واحد Extension in Public. لم تُجر تغييرات أمنية جماعية؛ تحتاج مراجعة كل RPC وسياسة قبل تعديلها.

### Cloudflare

- Active Issues: صفر.
- Observability events في النافذة: صفر.
- آخر نشر Worker `gfs`: version 31، ID `9e87decd-5d4d-4e7b-a012-ea18feee568f` عند 2026-12-01 11:16:07 UTC.
- آخر Preview قبل صيانة اليوم: version ID `087d5a73-1d8d-48aa-832f-b135ea7999ed` عند 2026-12-01 11:15:56 UTC. PR #62 نشر نسخة معاينة ناجحة `6c6372af-60c0-4625-b3f4-886a5959a6ef` عند 2026-12-02 01:56:49 UTC بنسبة 100%، واكتمل Smoke Test بنجاح؛ Job الإنتاج كان `skipped` لأن الحدث Pull Request.

## حادث سياسة النشر

Commit `ded7c97580ae77e0e0ad6c9ee5eb147f6ea64ea6` غيّر Workflow بحيث يسمح Job الإنتاج بالعمل عند Push إلى `main` إذا كان متغير النشر التلقائي مفعلاً. Run [46634502247](https://github.com/Mahmoudmongy/Garment-Factory-System/actions/runs/46634502247) نفّذ Job الإنتاج بنجاح، وCloudflare سجل نشر Worker `gfs` بعد ذلك مباشرة.

لا تعرض واجهة GitHub المتاحة في هذه المراجعة إعداد Required reviewers الحالي، لذلك لا يمكن تأكيد ما إذا كانت موافقة Environment إضافية قد حدثت قبل تنفيذ Job. لكن كود Workflow والوثائق سمحا بمسار نشر تلقائي على Push، كما تضمنت الوثائق تعليمات إزالة Required reviewers؛ وهذا لا يضمن شرط الموافقة الصريحة المطلوب. لا يمكن التراجع عن هذا النشر أو تغيير Worker الإنتاج ضمن هذه الصيانة دون موافقة صريحة.

أنشأ فرع الصيانة PR [#62](https://github.com/Mahmoudmongy/Garment-Factory-System/pull/62). الإجراء الآمن المنفذ في الفرع: جعل Production deployment متاحًا فقط عبر `workflow_dispatch`، باختيار `target=production`، ومن حساب مالك المستودع `Mahmoudmongy` على فرع `main`، مع إبقاء GitHub Environment `production` محمية بمراجعة مطلوبة. Push وmerge سيشغّلان CI والمعاينة فقط.

## ملاحظات CI إضافية

- عند تثبيت Wrangler المثبت على `4.166.0` في Runner، أبلغ npm عن 3 high severity vulnerabilities في شجرة الحزم المؤقتة دون إظهار أسماء الحزم أو GHSA. فحص `npx --no-install` الأول كان اكتشافاً لعدم وجود النسخة محلياً؛ قام Wrangler Action بتثبيت النسخة المثبتة وأكمل النشر. لم يُنفذ `npm audit fix --force` ولم يُغيّر الإصدار؛ يلزم تدقيق منفصل لتحديد الحزم المتأثرة.
- Smoke Test الخاص بـPR #62 أضاف طلب Auth واحداً مرفوضاً (400) وقراءة permissions واحدة مرفوضة (401)، كما هو متوقع. بعده ظل `app_errors` سجلًا واحدًا غير محلول، وظل عدد Migrations 105 دون تغيير.

## التغييرات في فرع الصيانة

- PR #62: تعديل Workflow لمنع نشر Production عند Push/merge.
- تحديث دستور المشروع ووثائق النشر والتحقق لتوحيد بوابة الموافقة.
- تحديث `tools/check_preview_config.py` لاختبار شرط dispatch والمالك والفرع ورفض متغير النشر التلقائي.
- تصحيح هوية Worker الإنتاج في `tools/check_project_rules.py` إلى `gfs`.
- تحديث حالة المشروع وفهرس الوثائق وإضافة هذا التقرير.
- لا تغييرات على ملفات الواجهة أو migrations أو قاعدة Supabase Production.

## الاختبارات والسلامة

- ستُشغّل بوابة CI الكاملة على PR الصيانة، بما فيها فحص سياسة النشر.
- Preview الحالي يستخدم Supabase Production عبر Publishable Key؛ Smoke Test يقتصر على GET وفشل تسجيل دخول وهمي ولا ينفذ حركات تجارية. لا تُجرى اختبارات حفظ أو اعتماد أو إلغاء على المعاينة.
- لم ينفذ هذا التشغيل أي نشر Production أو Migration أو كتابة على قاعدة Production.
- لم تُحذف سجلات: سجل `E_REALTIME_SOCKET` غير محلول، وصلاحية DELETE محصورة في دور postgres. احتُفظ بسجلات التدقيق والمعاملات والمخزون والنشر والنسخ الاحتياطية.
- لم تُحذف ملفات مؤقتة أو مولدة؛ لم تتوفر نسخة ملفات محلية لفحصها، ولم يُثبت وجود ملفات آمنة للحذف.

## ما يحتاج متابعة

- مراجعة PR #62 ودمجه فقط بعد موافقة المستخدم لإزالة مسار النشر التلقائي من Workflow.
- التحقق من إعداد Required reviewers داخل GitHub Environment `production`؛ لم تكن هذه الإعدادات قابلة للقراءة عبر الاتصال المتاح.
- متابعة `E_REALTIME_SOCKET` إذا تكرر بعد نافذة المراجعة.
