-- Sizes and item names are typed by people, so "xl"/"XL" became two sizes and
-- "وتر بروف"/"وتربروف" two fabrics. 0123 normalises the stored rows and blocks
-- the recurrence; this suite pins the behaviour that makes the screens group
-- correctly.
begin;
select plan(7);

-- ---------------------------------------------------------------- sizes
-- The CI image ships an older pgTAP without has_trigger/has_index, so the
-- catalog is checked directly.
select is((select count(*)::int from pg_trigger
            where tgrelid = 'public.bundles'::regclass and tgname = 'bundles_normalize_size'), 1,
  'bundles normalise the size before it is stored');
select is((select count(*)::int from pg_trigger
            where tgrelid = 'public.delivery_lines'::regclass and tgname = 'delivery_lines_normalize_size'), 1,
  'delivery lines normalise the size before it is stored');
select is((select count(*)::int from pg_trigger
            where tgrelid = 'public.customer_return_lines'::regclass
              and tgname = 'customer_return_lines_normalize_size'), 1,
  'customer returns normalise the size before it is stored');

-- The trigger function is the shared rule; probe it through a temp table so the
-- assertion does not depend on a full order/bundle fixture.
create temporary table tst_size_probe (size text);
create trigger tst_size_probe_norm before insert on tst_size_probe
  for each row execute function public.fn_normalize_bundle_size();
insert into tst_size_probe (size) values (' xl '), ('2xl'), ('3XL'), ('XL');
select is(
  (select string_agg(size, ',' order by size) from (select size from tst_size_probe group by size) x),
  '2XL,3XL,XL',
  'xl, 2xl and 3XL collapse into one spelling each');

select is((select count(*)::int from public.bundles where size <> upper(btrim(size))), 0,
  'no stored bundle size is left in mixed case');

-- ---------------------------------------------------------------- items
insert into public.items (code, name, category, base_unit, fabric_type)
values ('TSTNORM_A', 'وتر', 'fabric', 'متر', 'وتر بروف');

select throws_ok(
  $$insert into public.items (code, name, category, base_unit, fabric_type)
    values ('TSTNORM_B', 'وتر', 'fabric', 'متر', 'وتربروف')$$,
  'P0001', null,
  'a second item with the same name and fabric spelling is refused');

insert into public.items (code, name, category, base_unit, fabric_type)
values ('TSTNORM_C', 'ابيض', 'fabric', 'متر', 'وتربروف');
select is((select fabric_type from public.items where code = 'TSTNORM_C'), 'وتر بروف',
  'a new colour reuses the fabric spelling the catalogue already has');

select is((select count(*)::int from pg_trigger
            where tgrelid = 'public.items'::regclass and tgname = 'items_canonical'), 1,
  'item names and fabric types are normalised before the duplicate guard runs');

delete from public.items where code like 'TSTNORM%';

select * from finish();
rollback;
