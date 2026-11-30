-- 042 — Permanent Trash deletion is manager-only and refuses linked orders.
begin;
select plan(7);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

insert into public.customers (id, code, name, created_by)
values ('e4200000-0000-0000-0000-000000000001', 'T042_CUS', 'عميل اختبار المحذوفات',
        '11111111-1111-1111-1111-111111111111')
on conflict (code) do nothing;

insert into public.production_orders
  (id, code, customer_id, model, quantity, unit_price, order_date, due_date, status, created_by)
values
  ('e4200000-0000-0000-0000-000000000002', 'T042_EMPTY',
   'e4200000-0000-0000-0000-000000000001', 'أمر فارغ', 10, 20,
   current_date, current_date + 7, 'cancelled', '11111111-1111-1111-1111-111111111111'),
  ('e4200000-0000-0000-0000-000000000003', 'T042_LINKED',
   'e4200000-0000-0000-0000-000000000001', 'أمر مرتبط', 10, 20,
   current_date, current_date + 7, 'cancelled', '11111111-1111-1111-1111-111111111111')
on conflict (code) do nothing;

insert into public.production_order_stages (order_id, stage_code, name_ar, seq, rate)
values
  ('e4200000-0000-0000-0000-000000000002', 'collar', 'الكول', 1, 2),
  ('e4200000-0000-0000-0000-000000000003', 'collar', 'الكول', 1, 2)
on conflict (order_id, stage_code) do nothing;

insert into public.bundles (id, order_id, op_code, quantity, status, created_by)
values ('e4200000-0000-0000-0000-000000000004',
        'e4200000-0000-0000-0000-000000000003',
        'T042_BND', 10, 'cancelled', '11111111-1111-1111-1111-111111111111')
on conflict (op_code) do nothing;

-- An empty cancelled order can be permanently purged.
select is(
  (public.rpc_purge_cancelled_order(
    'e4200000-0000-0000-0000-000000000002',
    'حذف أمر اختبار فارغ'
  ) ->> 'deleted'),
  'true',
  'a cancelled order with no dependent operational or financial records can be purged'
);

select is(
  (select count(*)::integer from public.production_orders
    where id = 'e4200000-0000-0000-0000-000000000002'),
  0,
  'the eligible order is physically removed'
);

select is(
  (select count(*)::integer from public.audit_events
    where action = 'purge' and entity_type = 'production_orders'
      and entity_id = 'e4200000-0000-0000-0000-000000000002'),
  1,
  'the append-only audit record survives permanent deletion'
);

select throws_ok(
  $$ select public.rpc_purge_cancelled_order(
    'e4200000-0000-0000-0000-000000000003',
    'محاولة حذف أمر مرتبط') $$,
  null, null,
  'an order with a bundle dependency cannot be purged'
);

select is(
  (select count(*)::integer from public.production_orders
    where id = 'e4200000-0000-0000-0000-000000000003'),
  1,
  'the blocked order remains in Trash'
);

insert into auth.users (id, email)
values ('e4200000-0000-0000-0000-000000000005', 't042_worker@factory.internal')
on conflict (id) do nothing;
insert into public.profiles (id, username, display_name, is_active)
values ('e4200000-0000-0000-0000-000000000005', 't042_worker', 'مستخدم اختبار', true)
on conflict (id) do nothing;
delete from public.user_roles where profile_id = 'e4200000-0000-0000-0000-000000000005';
insert into public.user_roles (profile_id, role_id)
select 'e4200000-0000-0000-0000-000000000005', id
  from public.roles where code = 'worker'
on conflict do nothing;

set local request.jwt.claims = '{"sub":"e4200000-0000-0000-0000-000000000005","role":"authenticated"}';
select throws_ok(
  $$ select public.rpc_purge_cancelled_order(
    'e4200000-0000-0000-0000-000000000003',
    'محاولة حذف دون صلاحية') $$,
  null, null,
  'a worker without system.user.manage cannot purge an order'
);

select is(
  (select count(*)::integer from public.production_orders
    where id = 'e4200000-0000-0000-0000-000000000003'),
  1,
  'the unauthorized purge leaves the order intact'
);

select * from finish();
rollback;
