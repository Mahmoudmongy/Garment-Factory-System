# قائمة المهام الحالية

ملف محفوظ في الريبو، مش في المحادثة. كل مهمة تتحول من `[ ]` إلى
`[x]` لما تخلص وتتحقق، ومعاها سطر واحد يقول إزاي اتحققت.

آخر تحديث: 2026-11-30

## الجولة الحالية — الأزرار الميتة (قرار المستخدم: نبنيهم كلهم)

- [x] **T1 — `rpc_update_order`**
  تعديل رأس أمر التشغيل: الكمية، سعر القطعة، الموديل، التواريخ، الملاحظات.
  صلاحية `production.order.edit`. تقليل الكمية تحت المتقص **مسموح** —
  تصحيح أمر قص غلط واقع، والشاشة نفسها بتقول كده. الحارس الوحيد على
  الكمية هو التسليم: ما تنزلش تحت اللي خرج للعميل فعلًا.
  اتحقق: `supabase/tests/038_update_order.test.sql` — 11/11.

- [x] **T2 — `rpc_update_order_stages`**
  تعديل سعر وميعاد مرحلة على أمر قائم، من غير ما يمسح المراحل.
  صلاحية `production.order.edit`. سعر مرحلة اتقبض عليها شغل مرفوض تعديله
  من هنا — الصرف اتعمل على الرقم القديم، والتصحيح بقيد مش بتعديل السعر.
  اتحقق: `supabase/tests/038_update_order.test.sql` — 11/11.

- [x] **T3 — `rpc_update_item`**
  تعديل اسم/تصنيف/وحدة صنف. الكود ما بيتغيرش.
  صلاحية `inventory.item.manage`.
  اتحقق: `supabase/tests/039_master_edits.test.sql` — 8/8.

- [x] **T4 — `rpc_create_warehouse`**
  إنشاء مخزن جديد بكود تلقائي ونوع من التلاتة المعروفة.
  صلاحية `inventory.warehouse.manage`.
  اتحقق: `supabase/tests/039_master_edits.test.sql` — 8/8.

- [x] **T5 — `rpc_update_warehouse`**
  تعديل اسم/نوع مخزن. الكود ما بيتغيرش. ممنوع تعطيل آخر مخزن من نوعه.
  صلاحية `inventory.warehouse.manage`.
  اتحقق: `supabase/tests/039_master_edits.test.sql` — 8/8.

- [x] **T6 — `rpc_log_maintenance` + تحسين السجل**
  تسجيل صيانة ماكينة: قطعة الغيار في عمودها، والتكلفة بقت **مصروف حقيقي**
  في تصنيف «صيانة» (CAT12) مربوط بالماكينة في `expenses.machine_id` — العمود
  ده كان موجود من 0010، يعني ده كان التصميم من الأول. مش حركة مالية مباشرة،
  لأن تقرير المصروفات بيقرا من `expenses` فالتكلفة كانت هتضيع منه.
  الدالة بتكتب المصروف بنفسها مش بتنادي `rpc_record_expense`: اللي معاه
  `machine.maintenance` (مدير المصنع/الإنتاج) مش معاه `expense.create` —
  النداء المتداخل كان هيترفض على المستخدم الصح.
  اتحقق: `supabase/tests/040_machine_maintenance.test.sql` — 12/12.

- [x] **T7 — ربط الشاشات بالدوال الجديدة**
  إزالة الخمس دوال من `NOT_IN_SYSTEM` في `preview/db.js`، وتظبيط
  `ARG_FIXUPS` على أسماء الوسائط اللي الدوال بتقراها فعلًا.

- [x] **T8 — توحيد رابط الإنتاج**
  الرابط المعتمد: `https://gfs.msfactory.workers.dev/`، واسم Worker الإنتاج `gfs`.
  اتحقق: Worker `gfs` موجود في حساب Cloudflare الصحيح وworkers.dev subdomain مفعّل؛ إعدادات Wrangler وGitHub Actions والتوثيق محدثة على نفس الاسم.

- [x] **T9 — تشغيل كل الفحوصات**
  `npm run check:all` + `tools/run_db_tests_local.sh` + `check_ui_contract.py`،
  وكل مجموعة SQL تنجح، والأداة ما تطبعش ولا RPC محجوب.

## مفتوح من الجولة السابقة

- [ ] **T10 — PO0002 الكمية 1440 اتحولت لـ240**
  محتاج قرار: ده قطع في العرض ولا بيانات فعلًا اتظبطت؟ (تحتاج عيّنة من
  الإنتاج قبل ما يتلمس كود.)

## مكتمل

- [x] **0093 — الأزرار الميتة الستة**
  `rpc_update_order` / `rpc_update_order_stages` / `rpc_update_item` /
  `rpc_create_warehouse` / `rpc_update_warehouse` / `rpc_log_maintenance`
  اتبنوا كدوال حقيقية، واتشالوا من `NOT_IN_SYSTEM` في `preview/db.js`.
  اختبار الأمان 020 كشف إن أي دالة جديدة بتاخد `EXECUTE` لـ`PUBLIC` افتراضيًا
  — يعني `anon` كان يقدر ينادي الستة. اتصلح بـ`revoke` صريح + 
  `alter default privileges` عشان الدالة الجاية ما تكرّرش الغلطة.

- [x] **Stage template save** — `rpc_save_stage_template` (غير الموجود)
  استُبدلت بـ`rpc_create_workflow_template` / `rpc_rename_workflow_template` /
  `rpc_set_template_stages`. اتحقق في المتصفح على الإنتاج (`stages: 8`).
  كوميت `b036c26`.
