-- =============================================================================
-- 0008 — Reference seed data

-- Recovered verbatim from the live reference system so the two behave identically:
--   permissions (64), roles (12), role grants (101), expense categories (8),
--   reject reasons (6), workflow templates (2) with stages and rates.
-- =============================================================================

-- ---------------------------------------------------------------- permissions
insert into public.permissions (key, module, description_ar) values
  ('account.create', 'account', 'إضافة حساب'),
  ('account.transaction.create', 'account', 'تسجيل حركة مالية'),
  ('account.transaction.reverse', 'account', 'عكس حركة مالية'),
  ('account.view', 'account', 'عرض الحسابات'),
  ('audit.view', 'audit', 'عرض سجل التدقيق'),
  ('customer.create', 'customer', 'إضافة عميل'),
  ('customer.creditnote.create', 'customer', 'إشعار دائن لعميل'),
  ('customer.creditnote.void', 'customer', 'إلغاء إشعار دائن'),
  ('customer.delete', 'customer', 'إيقاف عميل'),
  ('customer.edit', 'customer', 'تعديل عميل'),
  ('customer.financial.view', 'customer', 'عرض حساب العميل'),
  ('customer.invoice.create', 'customer', 'إنشاء فاتورة عميل'),
  ('customer.invoice.void', 'customer', 'إلغاء فاتورة عميل'),
  ('customer.payment.allocate', 'customer', 'تخصيص دفعة على فاتورة'),
  ('customer.payment.create', 'customer', 'تسجيل دفعة عميل'),
  ('customer.payment.void', 'customer', 'إلغاء دفعة عميل'),
  ('customer.view', 'customer', 'عرض العملاء'),
  ('dashboard.view', 'dashboard', 'عرض الرئيسية'),
  ('employee.create', 'employee', 'إضافة موظف'),
  ('employee.deactivate', 'employee', 'إيقاف موظف'),
  ('employee.document.upload', 'employee', 'رفع صورة البطاقة'),
  ('employee.document.view', 'employee', 'عرض صورة البطاقة'),
  ('employee.edit', 'employee', 'تعديل موظف'),
  ('employee.payterms.manage', 'employee', 'تعديل نظام أجر الموظف'),
  ('employee.view', 'employee', 'عرض الموظفين'),
  ('expense.create', 'expense', 'تسجيل مصروف'),
  ('expense.edit', 'expense', 'تعديل مصروف'),
  ('expense.reverse', 'expense', 'عكس مصروف'),
  ('expense.view', 'expense', 'عرض المصروفات'),
  ('inventory.adjust', 'inventory', 'تسوية مخزون'),
  ('inventory.issue', 'inventory', 'صرف مخزون'),
  ('inventory.item.manage', 'inventory', 'إدارة الأصناف'),
  ('inventory.receive', 'inventory', 'استلام مخزون'),
  ('inventory.return', 'inventory', 'مرتجع مخزون'),
  ('inventory.reverse', 'inventory', 'عكس حركة مخزون'),
  ('inventory.transfer', 'inventory', 'نقل مخزون'),
  ('inventory.view', 'inventory', 'عرض المخزون'),
  ('inventory.warehouse.manage', 'inventory', 'إدارة المخازن'),
  ('machine.create', 'machine', 'إضافة ماكينة'),
  ('machine.maintenance', 'machine', 'تسجيل صيانة'),
  ('machine.view', 'machine', 'عرض الماكينات'),
  ('production.assignment.create', 'production', 'توزيع الشغل'),
  ('production.bundle.create', 'production', 'إنشاء الشنط'),
  ('production.cutting.execute', 'production', 'تنفيذ القص'),
  ('production.delivery.create', 'production', 'تسليم للعميل'),
  ('production.fabric.receive', 'production', 'استلام قماش'),
  ('production.order.cancel', 'production', 'إلغاء أمر تشغيل'),
  ('production.order.create', 'production', 'إنشاء أمر تشغيل'),
  ('production.order.edit', 'production', 'تعديل أمر تشغيل'),
  ('production.order.view', 'production', 'عرض أوامر التشغيل'),
  ('production.quality.approve', 'production', 'اعتماد الجودة'),
  ('production.receive', 'production', 'استلام شغل'),
  ('production.self_assign', 'production', 'استلام شغل لنفسي'),
  ('production.self_submit', 'production', 'تسليم شغلي لرئيس العمال'),
  ('reports.view', 'reports', 'عرض التقارير'),
  ('system.permission.manage', 'system', 'إدارة الصلاحيات'),
  ('system.role.manage', 'system', 'إدارة الأدوار'),
  ('system.settings.manage', 'system', 'إدارة الإعدادات'),
  ('system.user.manage', 'system', 'إدارة المستخدمين'),
  ('system.user.view', 'system', 'عرض المستخدمين'),
  ('worker.financial.view', 'worker', 'عرض حساب الصنايعي'),
  ('worker.payment.create', 'worker', 'صرف أجر/سلفة'),
  ('worker.payroll.view', 'worker', 'عرض الأجور'),
  ('worker.profile.view', 'worker', 'عرض ملف الصنايعي')
on conflict (key) do update set
  module = excluded.module,
  description_ar = excluded.description_ar;

-- ---------------------------------------------------------------------- roles
insert into public.roles (code, name_ar, description, is_superuser, is_system) values
  ('accountant', 'محاسب', null, false, true),
  ('accountant_viewer', 'محاسب — مشاهدة فقط', null, false, true),
  ('admin', 'مدير النظام', null, true, true),
  ('factory_manager', 'صاحب المصنع', null, false, true),
  ('finishing_worker', 'عامل تشطيب', null, false, true),
  ('foreman', 'رئيس العمال', null, false, true),
  ('foreman_view', 'مشرف — مشاهدة', null, false, true),
  ('production_manager', 'مدير الإنتاج', null, false, true),
  ('quality', 'جودة', null, false, true),
  ('storekeeper', 'أمين مخزن', null, false, true),
  ('viewer', 'مشاهدة فقط', null, false, true),
  ('worker', 'صنايعي', null, false, true)
on conflict (code) do update set
  name_ar = excluded.name_ar,
  description = excluded.description,
  is_superuser = excluded.is_superuser;

-- ------------------------------------------------------------- role grants
-- Superusers get nothing here: has_permission short-circuits on is_superuser.
insert into public.role_permissions (role_id, permission_key)
select r.id, v.permission_key
from (values
  ('factory_manager', 'reports.view'),
  ('factory_manager', 'inventory.view'),
  ('factory_manager', 'production.order.view'),
  ('factory_manager', 'customer.view'),
  ('factory_manager', 'dashboard.view'),
  ('production_manager', 'inventory.view'),
  ('production_manager', 'production.order.view'),
  ('production_manager', 'dashboard.view'),
  ('foreman', 'worker.profile.view'),
  ('foreman', 'production.receive'),
  ('foreman', 'production.assignment.create'),
  ('foreman', 'production.order.view'),
  ('accountant', 'reports.view'),
  ('accountant', 'expense.create'),
  ('accountant', 'expense.view'),
  ('accountant', 'worker.payment.create'),
  ('accountant', 'worker.payroll.view'),
  ('accountant', 'worker.financial.view'),
  ('accountant', 'account.transaction.create'),
  ('accountant', 'account.view'),
  ('accountant', 'customer.financial.view'),
  ('accountant', 'customer.view'),
  ('storekeeper', 'production.fabric.receive'),
  ('storekeeper', 'inventory.transfer'),
  ('storekeeper', 'inventory.return'),
  ('storekeeper', 'inventory.issue'),
  ('storekeeper', 'inventory.receive'),
  ('storekeeper', 'inventory.view'),
  ('quality', 'production.order.view'),
  ('quality', 'production.quality.approve'),
  ('viewer', 'inventory.view'),
  ('viewer', 'production.order.view'),
  ('viewer', 'customer.view'),
  ('accountant', 'customer.invoice.create'),
  ('accountant', 'customer.payment.create'),
  ('accountant', 'customer.payment.allocate'),
  ('factory_manager', 'production.order.create'),
  ('factory_manager', 'production.order.edit'),
  ('factory_manager', 'production.order.cancel'),
  ('factory_manager', 'production.cutting.execute'),
  ('factory_manager', 'production.bundle.create'),
  ('factory_manager', 'production.fabric.receive'),
  ('factory_manager', 'production.assignment.create'),
  ('factory_manager', 'production.receive'),
  ('factory_manager', 'customer.financial.view'),
  ('factory_manager', 'account.view'),
  ('factory_manager', 'worker.financial.view'),
  ('factory_manager', 'worker.payroll.view'),
  ('factory_manager', 'employee.view'),
  ('production_manager', 'production.order.create'),
  ('production_manager', 'production.order.edit'),
  ('production_manager', 'production.order.cancel'),
  ('production_manager', 'production.cutting.execute'),
  ('production_manager', 'production.bundle.create'),
  ('production_manager', 'production.fabric.receive'),
  ('production_manager', 'production.assignment.create'),
  ('production_manager', 'production.receive'),
  ('production_manager', 'customer.view'),
  ('production_manager', 'worker.profile.view'),
  ('foreman', 'customer.view'),
  ('accountant', 'production.order.view'),
  ('accountant', 'employee.view'),
  ('storekeeper', 'customer.view'),
  ('factory_manager', 'expense.view'),
  ('factory_manager', 'machine.view'),
  ('factory_manager', 'machine.create'),
  ('factory_manager', 'machine.maintenance'),
  ('production_manager', 'machine.view'),
  ('production_manager', 'machine.create'),
  ('production_manager', 'machine.maintenance'),
  ('production_manager', 'inventory.issue'),
  ('accountant', 'expense.reverse'),
  ('accountant', 'machine.view'),
  ('accountant', 'inventory.view'),
  ('storekeeper', 'inventory.item.manage'),
  ('storekeeper', 'machine.view'),
  ('factory_manager', 'production.delivery.create'),
  ('factory_manager', 'production.quality.approve'),
  ('factory_manager', 'customer.invoice.create'),
  ('factory_manager', 'customer.creditnote.create'),
  ('production_manager', 'production.delivery.create'),
  ('production_manager', 'production.quality.approve'),
  ('storekeeper', 'production.delivery.create'),
  ('storekeeper', 'production.order.view'),
  ('production_manager', 'reports.view'),
  ('accountant_viewer', 'account.view'),
  ('accountant_viewer', 'customer.view'),
  ('accountant_viewer', 'customer.financial.view'),
  ('accountant_viewer', 'employee.view'),
  ('accountant_viewer', 'worker.financial.view'),
  ('accountant_viewer', 'worker.payroll.view'),
  ('accountant_viewer', 'expense.view'),
  ('accountant_viewer', 'reports.view'),
  ('accountant_viewer', 'inventory.view'),
  ('foreman_view', 'production.order.view'),
  ('foreman_view', 'worker.profile.view'),
  ('foreman_view', 'customer.view'),
  ('worker', 'production.self_assign'),
  ('finishing_worker', 'production.self_assign'),
  ('worker', 'production.self_submit'),
  ('finishing_worker', 'production.self_submit')
) as v(role_code, permission_key)
join public.roles r on r.code = v.role_code
on conflict do nothing;

-- ------------------------------------------------------------ expense categories
insert into public.expense_categories (code, name_ar, is_overhead) values
  ('CAT09', 'كهربا', true),
  ('CAT10', 'مياه', true),
  ('CAT11', 'إيجار', true),
  ('CAT12', 'صيانة', true),
  ('CAT13', 'نقل وشحن', true),
  ('CAT14', 'مرتبات إدارية', true),
  ('CAT15', 'بوفيه ونظافة', true),
  ('CAT16', 'أخرى', true)
on conflict (code) do update set
  name_ar = excluded.name_ar,
  is_overhead = excluded.is_overhead;

-- ---------------------------------------------------------------- reject reasons
insert into public.reject_reasons (code, name_ar) values
  ('cutting', 'قص'),
  ('material', 'خامة'),
  ('other', 'أخرى'),
  ('sewing', 'خياطة'),
  ('size', 'مقاس'),
  ('stain', 'بقعة/اتساخ')
on conflict (code) do update set name_ar = excluded.name_ar;

-- ------------------------------------------------------------ workflow templates
insert into public.workflow_templates (code, name_ar, is_default) values
  ('shirt', 'قميص', true),
  ('wf002', 'جاكت', false)
on conflict (code) do update set
  name_ar = excluded.name_ar,
  is_default = excluded.is_default;

-- Stage names for the shirt template come from the stage-progress view; the
-- reference does not expose workflow_template_stages to clients at all.

insert into public.workflow_template_stages (template_id, seq, stage_code, name_ar, rate, depends_on)
select t.id, v.seq, v.stage_code, v.name_ar, v.rate, v.depends_on
from (values
  ('shirt', 1, 'collar', 'الكول', 2.5, '{}'::text[]),
  ('shirt', 2, 'front', 'الأمام', 2.0, '{}'::text[]),
  ('shirt', 3, 'back', 'الظهر', 2.0, '{}'::text[]),
  ('shirt', 4, 'assembly', 'التجميع', 3.0, '{collar,front,back}'::text[]),
  ('shirt', 5, 'finishing', 'التشطيب', 2.0, '{assembly}'::text[]),
  ('shirt', 6, 'ironing', 'الكي', 1.25, '{finishing}'::text[]),
  ('shirt', 7, 'qc', 'الجودة', 1.0, '{ironing}'::text[]),
  ('shirt', 8, 'packing', 'التغليف', 0.75, '{qc}'::text[]),
  ('wf002', 1, 'stage1', 'تثبيت سلامينا', 5.0, '{}'::text[]),
  ('wf002', 2, 'stage2', 'بطانه', 2.0, '{stage1}'::text[])
) as v(template_code, seq, stage_code, name_ar, rate, depends_on)
join public.workflow_templates t on t.code = v.template_code
on conflict (template_id, stage_code) do update set
  seq = excluded.seq, name_ar = excluded.name_ar, rate = excluded.rate,
  depends_on = excluded.depends_on;

-- ------------------------------------------------------------------- warehouses
-- Ownership has to be modelled somewhere; these three cover the reference flows.
insert into public.warehouses (code, name, kind) values
  ('WH-CF', 'مخزن قماش العملاء', 'customer_fabric'),
  ('WH-FC', 'مخزن المستلزمات', 'factory_consumables'),
  ('WH-FG', 'مخزن التام', 'finished_goods')
on conflict (code) do nothing;
