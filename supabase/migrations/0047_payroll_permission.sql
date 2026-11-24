-- =============================================================================
-- 0047 — the permission that guards setting a worker's wage
--
-- 0045 and 0046 call fn_require('worker.payroll.manage'), but no such permission
-- existed. Every call would have been refused — the wage panel would have looked
-- broken in exactly the way the old missing-columns bug did, only louder.
--
-- Who should hold it: the people who agree what a worker is paid. Not the
-- worker: a worker sees their own earnings (worker.payroll.view) but must not be
-- able to set their own rate.
-- =============================================================================

insert into public.permissions (key, module, description_ar, is_active) values
  ('worker.payroll.manage', 'worker', 'تحديد أجر الصنايعي وطريقة الحساب', true)
on conflict (key) do update set
  module = excluded.module,
  description_ar = excluded.description_ar,
  is_active = true;

-- Roles that run the floor or the books.
insert into public.role_permissions (role_id, permission_key)
select r.id, 'worker.payroll.manage'
  from public.roles r
 where r.code in ('admin', 'factory_manager', 'accountant', 'production_manager', 'foreman')
on conflict do nothing;

-- The payroll run and attendance marking ride on the same authority: whoever
-- agrees the wage releases it.
insert into public.role_permissions (role_id, permission_key)
select r.id, 'worker.payment.create'
  from public.roles r
 where r.code in ('admin', 'factory_manager', 'accountant', 'foreman')
on conflict do nothing;

grant execute on function public.rpc_set_pay_terms(uuid, text, numeric, numeric, numeric, numeric, text, date, text, text) to authenticated;
grant execute on function public.rpc_pay_worker(uuid, numeric, uuid, date, jsonb, text, text) to authenticated;
grant execute on function public.rpc_mark_attendance(uuid, date, numeric, text) to authenticated;
