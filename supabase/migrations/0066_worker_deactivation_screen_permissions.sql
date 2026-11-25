-- 0066 — explicit per-screen visibility and safe worker removal.
begin;

insert into public.permissions (key, module, description_ar) values
  ('screen.home.view', 'screen', 'رؤية شاشة الرئيسية'),
  ('screen.my_work.view', 'screen', 'رؤية شاشة شغلي'),
  ('screen.foreman.view', 'screen', 'رؤية شاشة رئيس العمال'),
  ('screen.orders.view', 'screen', 'رؤية شاشة أوامر التشغيل'),
  ('screen.warehouse.view', 'screen', 'رؤية شاشة المخزن'),
  ('screen.supplies.view', 'screen', 'رؤية شاشة المستلزمات'),
  ('screen.customers.view', 'screen', 'رؤية شاشة العملاء'),
  ('screen.suppliers.view', 'screen', 'رؤية شاشة الموردين'),
  ('screen.workers.view', 'screen', 'رؤية شاشة الصنايعية والحسابات'),
  ('screen.accounts.view', 'screen', 'رؤية شاشة الخزنة والبنوك'),
  ('screen.expenses.view', 'screen', 'رؤية شاشة المصروفات'),
  ('screen.machines.view', 'screen', 'رؤية شاشة الماكينات'),
  ('screen.analytics.view', 'screen', 'رؤية شاشة لوحة المدير'),
  ('screen.reports.view', 'screen', 'رؤية شاشة التقارير'),
  ('screen.users.view', 'screen', 'رؤية شاشة المستخدمين والصلاحيات'),
  ('screen.import.view', 'screen', 'رؤية شاشة استيراد البيانات'),
  ('screen.audit.view', 'screen', 'رؤية شاشة سجل التعديلات'),
  ('screen.errors.view', 'screen', 'رؤية شاشة سجل الأخطاء'),
  ('screen.help.view', 'screen', 'رؤية شاشة المساعدة')
on conflict (key) do update
set module = excluded.module, description_ar = excluded.description_ar;

-- Existing role access is preserved: each role receives the screen-visibility
-- grant corresponding to the business permission it already has. User-level
-- deny/grant overrides remain independent and can hide a screen without
-- changing the underlying data/action permissions.
insert into public.role_permissions (role_id, permission_key)
select rp.role_id, mapping.screen_key
  from public.role_permissions rp
  join (values
    ('dashboard.view', 'screen.home.view'),
    ('production.self_assign', 'screen.my_work.view'),
    ('production.assignment.create', 'screen.foreman.view'),
    ('production.order.view', 'screen.orders.view'),
    ('production.order.create', 'screen.orders.view'),
    ('inventory.view', 'screen.warehouse.view'),
    ('inventory.view', 'screen.supplies.view'),
    ('inventory.item.manage', 'screen.supplies.view'),
    ('customer.view', 'screen.customers.view'),
    ('supplier.view', 'screen.suppliers.view'),
    ('employee.view', 'screen.workers.view'),
    ('account.view', 'screen.accounts.view'),
    ('expense.view', 'screen.expenses.view'),
    ('machine.view', 'screen.machines.view'),
    ('reports.view', 'screen.analytics.view'),
    ('reports.view', 'screen.reports.view'),
    ('system.user.manage', 'screen.users.view'),
    ('system.user.manage', 'screen.import.view'),
    ('audit.view', 'screen.audit.view'),
    ('audit.view', 'screen.errors.view')
  ) as mapping(source_key, screen_key)
    on mapping.source_key = rp.permission_key
on conflict do nothing;

-- Help is available to every active non-superuser role by default, but can
-- still be hidden for an individual user from the screen-permission matrix.
insert into public.role_permissions (role_id, permission_key)
select id, 'screen.help.view' from public.roles
 where is_active and not is_superuser
on conflict do nothing;

-- "Delete" is an archival operation. Keep the employee row and all production,
-- wage and cash history; disable the linked login so the removed worker cannot
-- continue using the app. The existing RPC signature and permission stay intact.
create or replace function public.rpc_deactivate_employee(
  p_id uuid, p_reason text, p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_old public.employees;
  v_new public.employees;
  v_profile public.profiles;
begin
  perform public.fn_require('employee.deactivate');

  if coalesce(btrim(p_reason), '') = '' then
    perform public.fn_raise('E_REQUIRED', 'a reason is required');
  end if;

  select * into v_old from public.employees where id = p_id for update;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'employee not found');
  end if;

  if exists (
    select 1 from public.profiles p
     where p.employee_id = p_id and p.id = auth.uid()
  ) then
    perform public.fn_raise('E_CANNOT_DISABLE_SELF');
  end if;
  if exists (
    select 1 from public.profiles p
     where p.employee_id = p_id and public.is_super_admin_profile(p.id)
  ) then
    perform public.fn_raise('E_FORBIDDEN', 'employee is linked to a Super Admin account');
  end if;

  update public.employees
     set status = 'inactive', updated_by = auth.uid()
   where id = p_id
  returning * into v_new;

  perform public.fn_audit(
    'deactivate', 'employees', p_id::text,
    to_jsonb(v_old), to_jsonb(v_new), p_reason
  );

  for v_profile in
    select * from public.profiles
     where employee_id = p_id and is_active
     for update
  loop
    update public.profiles
       set is_active = false, updated_at = now()
     where id = v_profile.id
    returning * into v_profile;

    perform public.fn_audit(
      'deactivate', 'profiles', v_profile.id::text,
      null, to_jsonb(v_profile), p_reason,
      jsonb_build_object('cause', 'employee_deactivated', 'employee_id', p_id)
    );
  end loop;

  return to_jsonb(v_new);
end;
$function$;

-- Expose whether a worker already has a login, and the username when the
-- caller is allowed to see that profile. The worker detail page must not offer
-- account creation for an already-linked employee.
create or replace view public.v_ui_workers as
  select
    e.id,
    e.code,
    e.full_name,
    e.full_name                          as name,
    e.job_title,
    e.department,
    e.phone,
    e.phone2,
    e.start_date,
    e.status,
    'worker'::text                       as kind,
    (e.status = 'active')                as is_active,
    e.craft_stages,
    coalesce(w.earned, 0)                as earnings_total,
    coalesce(w.earned, 0) - coalesce(paid.paid, 0) as remaining_due,
    coalesce(w.earned, 0) - coalesce(paid.paid, 0) as balance,
    coalesce(w.accepted, 0)              as accepted_total,
    coalesce(w.rejected, 0)              as rejected_total,
    coalesce(w.earned, 0)                as earned_total,
    coalesce(paid.paid, 0)               as paid_total,
    e.id_document_path,
    (profile.id is not null)             as has_login,
    profile.username                     as login_username
  from public.employees e
  left join lateral (
    select sum(wr.amount)::numeric as earned,
           sum(wr.accepted)::integer as accepted,
           sum(wr.rejected)::integer as rejected
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
     where wa.employee_id = e.id
  ) w on true
  left join lateral (
    select sum(wp.amount)::numeric as paid
      from public.worker_payments wp
     where wp.employee_id = e.id
  ) paid on true
  left join public.profiles profile on profile.employee_id = e.id;

-- Keep the security-invoker contract: employee/profile RLS remains effective.
alter view public.v_ui_workers set (security_invoker = true);

commit;
