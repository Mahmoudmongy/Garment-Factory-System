-- Every catalogued permission must reach at least one role.
--
-- The bug this file protects against: 0008 granted the `.view` keys and left
-- eighteen action keys with no role at all. fn_require then rejected every
-- non-Super-Admin caller, so adding a customer or an employee failed from the
-- UI even though the button was rendered. A permission nobody holds is dead
-- weight that looks like a working feature.
--
-- Super Admin is excluded from the count on purpose: has_permission
-- short-circuits on is_superuser, so counting it would hide exactly this bug.
begin;
select plan(2);

-- ------------------------------------------------- no orphaned permissions
select is(
  (select coalesce(jsonb_agg(p.key order by p.key), '[]'::jsonb)
     from public.permissions p
    where p.is_active
      and not exists (
        select 1
          from public.role_permissions rp
          join public.roles r on r.id = rp.role_id
         where rp.permission_key = p.key
           and r.is_active
           and not r.is_superuser
      )),
  '[]'::jsonb,
  'every active permission is granted to at least one non-superuser role'
);

-- ------------------------------------- the business roles can do their job
-- Guards the specific regressions: the owner cannot hire or archive, the
-- accountant cannot void a document, the storekeeper cannot correct stock.
select is(
  (select coalesce(jsonb_agg(missing.role || ':' || missing.perm
                             order by missing.role, missing.perm), '[]'::jsonb)
     from (
       select 'factory_manager' as role, 'customer.create' as perm
        where not exists (
          select 1 from public.role_permissions rp
            join public.roles r on r.id = rp.role_id
           where r.code = 'factory_manager' and rp.permission_key = 'customer.create')
       union all
       select 'factory_manager', 'employee.create'
        where not exists (
          select 1 from public.role_permissions rp
            join public.roles r on r.id = rp.role_id
           where r.code = 'factory_manager' and rp.permission_key = 'employee.create')
       union all
       select 'factory_manager', 'employee.deactivate'
        where not exists (
          select 1 from public.role_permissions rp
            join public.roles r on r.id = rp.role_id
           where r.code = 'factory_manager' and rp.permission_key = 'employee.deactivate')
       union all
       select 'accountant', 'customer.invoice.void'
        where not exists (
          select 1 from public.role_permissions rp
            join public.roles r on r.id = rp.role_id
           where r.code = 'accountant' and rp.permission_key = 'customer.invoice.void')
       union all
       select 'accountant', 'customer.payment.void'
        where not exists (
          select 1 from public.role_permissions rp
            join public.roles r on r.id = rp.role_id
           where r.code = 'accountant' and rp.permission_key = 'customer.payment.void')
       union all
       select 'accountant', 'account.transaction.reverse'
        where not exists (
          select 1 from public.role_permissions rp
            join public.roles r on r.id = rp.role_id
           where r.code = 'accountant' and rp.permission_key = 'account.transaction.reverse')
       union all
       select 'storekeeper', 'inventory.adjust'
        where not exists (
          select 1 from public.role_permissions rp
            join public.roles r on r.id = rp.role_id
           where r.code = 'storekeeper' and rp.permission_key = 'inventory.adjust')
       union all
       select 'storekeeper', 'inventory.reverse'
        where not exists (
          select 1 from public.role_permissions rp
            join public.roles r on r.id = rp.role_id
           where r.code = 'storekeeper' and rp.permission_key = 'inventory.reverse')
     ) missing),
  '[]'::jsonb,
  'the owning role holds each action permission its screen needs'
);

select * from finish();
rollback;
