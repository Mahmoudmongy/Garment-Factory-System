# قائمة المهام الحالية

ملف محفوظ في الريبو، مش في المحادثة. كل مهمة تتحول من `[ ]` إلى
`[x]` لما تخلص وتتحقق، ومعاها سطر واحد يقول إزاي اتحققت.

آخر تحديث: 2026-11-28

## الجولة الحالية — الأزرار الميتة (قرار المستخدم: نبنيهم كلهم)

- [ ] **T1 — `rpc_update_order`**
  تعديل رأس أمر التشغيل: الكمية، سعر القطعة، الموديل، التواريخ، الملاحظات.
  صلاحية `production.order.edit`. لازم يرفض تقليل الكمية تحت المتقص.
  يتأكد: `supabase/tests/038_update_order.test.sql`

- [ ] **T2 — `rpc_update_order_stages`**
  تعديل سعر وميعاد مرحلة على أمر قائم، من غير ما يمسح المراحل.
  صلاحية `production.order.edit`. لازم يرفض تقليل سعر مرحلة اتقبضت.
  يتأكد: `supabase/tests/038_update_order.test.sql`

- [ ] **T3 — `rpc_update_item`**
  تعديل اسم/تصنيف/وحدة صنف. الكود ما بيتغيرش.
  صلاحية `inventory.item.manage`.
  يتأكد: `supabase/tests/039_master_edits.test.sql`

- [ ] **T4 — `rpc_create_warehouse`**
  إنشاء مخزن جديد بكود تلقائي ونوع من التلاتة المعروفة.
  صلاحية `inventory.warehouse.manage`.
  يتأكد: `supabase/tests/039_master_edits.test.sql`

- [ ] **T5 — `rpc_update_warehouse`**
  تعديل اسم/نوع مخزن. الكود ما بيتغيرش. ممنوع تعطيل آخر مخزن من نوعه.
  صلاحية `inventory.warehouse.manage`.
  يتأكد: `supabase/tests/039_master_edits.test.sql`

- [ ] **T6 — `rpc_log_maintenance` + تحسين السجل**
  تسجيل صيانة ماكينة. المستخدم أكّد إن الميزة المفروض تكون موجودة، فبتتبني
  كاملة: قطعة الغيار، والتكلفة، وحساب الصرف.
  لازم التكلفة تروح مصروف حقيقي على حساب، مش رقم معلّق في الهوا —
  وإلا تقرير المصروفات هيبقى ناقص والتكلفة هتتعدّ مرتين أو ما تتعدّش.
  صلاحية `machine.maintenance`.
  يتأكد: `supabase/tests/040_machine_maintenance.test.sql`

- [ ] **T7 — ربط الشاشات بالدوال الجديدة**
  إزالة الخمس دوال من `NOT_IN_SYSTEM` في `preview/db.js`، وتظبيط
  `ARG_FIXUPS` على أسماء الوسائط اللي الدوال بتقراها فعلًا.

- [ ] **T8 — توحيد النطاق**
  `garment-factory-system.msfactory.workers.dev` هو الرابط الوحيد.
  يتأكد: `grep` على الريبو كله ما يلاقيش `pages.dev`.

- [ ] **T9 — تشغيل كل الفحوصات**
  `npm run check:all` + `tools/run_db_tests_local.sh` + `check_ui_contract.py`،
  وكل مجموعة SQL تنجح، والأداة ما تطبعش ولا RPC محجوب.

## مفتوح من الجولة السابقة

- [ ] **T10 — PO0002 الكمية 1440 اتحولت لـ240**
  محتاج قرار: ده قطع في العرض ولا بيانات فعلًا اتظبطت؟ (تحتاج عيّنة من
  الإنتاج قبل ما يتلمس كود.)

## مكتمل

- [x] **Stage template save** — `rpc_save_stage_template` (غير الموجود)
  استُبدلت بـ`rpc_create_workflow_template` / `rpc_rename_workflow_template` /
  `rpc_set_template_stages`. اتحقق في المتصفح على الإنتاج (`stages: 8`).
  كوميت `b036c26`.
