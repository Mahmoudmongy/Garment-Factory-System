-- Fabric: a receipt carries several colour/type lines, and the type is part of
-- what identifies a balance.
--
-- The rule this file protects: two receipts of the same colour in different
-- types are two balances, not one. Before fabric_type existed, "كحلي" was the
-- whole identity, so cotton كحلي and polyester كحلي merged into a single row
-- and the warehouse could not tell them apart.
begin;
select plan(9);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

delete from public.rpc_idempotency where fn like 'test_%' or key like 'test_%';

insert into public.customers (id, code, name)
values ('40000000-0000-0000-0000-000000000001', 'TST_FBC', 'عميل قماش اختبار')
on conflict (code) do nothing;

-- ------------------------------------------------------- multi-line receipt
select lives_ok(
  format($q$ select public.rpc_receive_customer_fabric(
    '40000000-0000-0000-0000-000000000001',
    current_date,
    '[{"color":"كحلي","fabric_type":"قطن","meters":100},
      {"color":"كحلي","fabric_type":"بوليستر","meters":50},
      {"color":"أحمر","fabric_type":"قطن","meters":30}]'::jsonb,
    'TST fabric type', 'test_fb_multi') $q$),
  'a receipt accepts several colour/type lines at once');

select is(
  (select count(*)::integer from public.fabric_movement_lines l
     join public.fabric_movements m on m.id = l.movement_id
    where m.idempotency_key = 'test_fb_multi'),
  3, 'three lines are stored for a three-line receipt');

-- ------------------------------------------------- colour + type is identity
select is(
  round((select balance from public.v_ui_fabric
    where customer_id = '40000000-0000-0000-0000-000000000001'
      and colour = 'كحلي' and fabric_type = 'قطن'), 2)::text,
  round(100::numeric, 2)::text, 'cotton كحلي holds its own balance');

select is(
  round((select balance from public.v_ui_fabric
    where customer_id = '40000000-0000-0000-0000-000000000001'
      and colour = 'كحلي' and fabric_type = 'بوليستر'), 2)::text,
  round(50::numeric, 2)::text, 'polyester كحلي is a separate balance, not merged with cotton');

select is(
  (select count(*)::integer from public.v_ui_fabric
    where customer_id = '40000000-0000-0000-0000-000000000001'
      and colour = 'كحلي'),
  2, 'the same colour in two types shows as two rows');

-- ------------------------------------------------ a new type is created inline
select ok(
  exists (select 1 from public.items
           where name = 'أحمر' and fabric_type = 'قطن' and category = 'fabric'),
  'an unseen colour/type on a receipt creates its item without a separate step');

-- ------------------------------------------------- duplicate lines are merged
select lives_ok(
  format($q$ select public.rpc_receive_customer_fabric(
    '40000000-0000-0000-0000-000000000001',
    current_date,
    '[{"color":"أخضر","fabric_type":"كتان","meters":10},
      {"color":"أخضر","fabric_type":"كتان","meters":15}]'::jsonb,
    'TST dup', 'test_fb_dup') $q$),
  'a receipt with two identical lines is accepted');

select is(
  round((select balance from public.v_ui_fabric
    where customer_id = '40000000-0000-0000-0000-000000000001' and colour = 'أخضر'), 2)::text,
  round(25::numeric, 2)::text, 'two identical lines add up to one balance of 25, not 10 and 15');

-- --------------------------------------- returning a type the customer lacks
select throws_ok(
  format($q$ select public.rpc_return_customer_fabric(
    '40000000-0000-0000-0000-000000000001',
    current_date,
    '[{"color":"أخضر","fabric_type":"حرير","meters":5}]'::jsonb,
    'TST bad type', 'test_fb_bad') $q$),
  'P0001', null,
  'a return of a colour/type the customer never sent is refused');

select * from finish();
rollback;
