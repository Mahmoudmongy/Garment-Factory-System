-- Cursor pagination must match the existing full report exactly.
begin;
select plan(29);

select ok(
  not has_function_privilege('anon',
    'public.rpc_report_page(text,date,date,integer,jsonb,text)', 'EXECUTE'),
  'anon cannot execute the paginated report RPC');
select ok(
  has_function_privilege('authenticated',
    'public.rpc_report_page(text,date,date,integer,jsonb,text)', 'EXECUTE'),
  'authenticated can execute the guarded paginated report RPC');

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';
set local role authenticated;

select throws_ok(
  'select public.rpc_report_page(''orders'', current_date - 1, current_date, 0, null, ''next'')',
  'P0001', null, 'page size below one is rejected');
select throws_ok(
  'select public.rpc_report_page(''orders'', current_date - 1, current_date, 50, null, ''sideways'')',
  'P0001', null, 'unknown page direction is rejected');
select throws_ok(
  'select public.rpc_report_page(''orders'', current_date - 1, current_date, 50,
    ''{"code":"PO0001","order_id":"not-a-uuid"}''::jsonb, ''next'')',
  'P0001', null, 'malformed cursor is rejected');
select throws_ok(
  'select public.rpc_report_page(''worker'', current_date - 1, current_date, 50, null, ''next'')',
  'P0001', null, 'unsupported report kind is rejected');

select set_config('request.jwt.claims',
  '{"sub":"66666666-6666-6666-6666-666666666666","role":"authenticated"}', true);
select throws_ok(
  'select public.rpc_report_page(''orders'', current_date - 1, current_date, 50, null, ''next'')',
  'P0001', null, 'worker without report permission cannot read paginated orders');
select set_config('request.jwt.claims',
  '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', true);

-- The response is a stable envelope with rows and cursor metadata.
select lives_ok('select public.rpc_report_page(''orders'', current_date - 1, current_date, 50, null, ''next'')',
  'orders paginated RPC executes successfully');
select lives_ok('select public.rpc_report_page(''profitability'', current_date - 1, current_date, 50, null, ''next'')',
  'profitability paginated RPC executes successfully');
select lives_ok('select public.rpc_report_page(''customer_payments'', current_date - 1, current_date, 50, null, ''next'')',
  'customer payments paginated RPC executes successfully');

-- Orders: the first page is exactly the first 50 rows from the legacy contract.
with legacy as (
  select public.rpc_report('orders', current_date - 400, current_date) as rows
), page as (
  select public.rpc_report_page('orders', current_date - 400, current_date, 50, null, 'next') as data
)
select is((select data->'rows' from page),
  (select coalesce(jsonb_agg(x.value order by x.ord), '[]'::jsonb)
     from legacy, jsonb_array_elements(legacy.rows) with ordinality as x(value, ord)
    where x.ord <= 50),
  'orders first page preserves legacy rows and ordering');
with legacy as (
  select public.rpc_report('orders', current_date - 400, current_date) as rows
), page as (
  select public.rpc_report_page('orders', current_date - 400, current_date, 50, null, 'next') as data
)
select is((select (data->>'total_count')::bigint from page),
  (select jsonb_array_length(rows)::bigint from legacy),
  'orders total count matches the full legacy result');
with legacy as (
  select public.rpc_report('orders', current_date - 400, current_date) as rows
), page as (
  select public.rpc_report_page('orders', current_date - 400, current_date, 50, null, 'next') as data
)
select is((select (data->>'has_next')::boolean from page),
  (select jsonb_array_length(rows) > 50 from legacy),
  'orders has_next matches the remaining row count');
select is((public.rpc_report_page('orders', current_date - 400, current_date, 50, null, 'next')->>'has_previous')::boolean,
  false, 'orders first page has no previous page');
with legacy as (
  select public.rpc_report('orders', current_date - 400, current_date) as rows
), page1 as (
  select public.rpc_report_page('orders', current_date - 400, current_date, 50, null, 'next') as data
), page2 as (
  select public.rpc_report_page('orders', current_date - 400, current_date, 50, page1.data->'last_cursor', 'next') as data
  from page1
)
select ok(jsonb_array_length(page1.data->'rows') = 0 or
  page2.data->'rows' = (select coalesce(jsonb_agg(x.value order by x.ord), '[]'::jsonb)
    from legacy, jsonb_array_elements(legacy.rows) with ordinality as x(value, ord)
   where x.ord > 50 and x.ord <= 100),
  'orders next cursor returns the next legacy slice')
from page1, page2;
with legacy as (
  select public.rpc_report('orders', current_date - 400, current_date) as rows
), page1 as (
  select public.rpc_report_page('orders', current_date - 400, current_date, 50, null, 'next') as data
), page2 as (
  select public.rpc_report_page('orders', current_date - 400, current_date, 50, page1.data->'last_cursor', 'next') as data
  from page1
)
select ok(case when jsonb_array_length(page2.data->'rows') = 0 then true
  else (public.rpc_report_page('orders', current_date - 400, current_date, 50,
        page2.data->'first_cursor', 'prev')->'rows') = page1.data->'rows'
  end,
  'orders previous cursor returns the prior page')
from page1, page2;

-- Profitability: reuse the production fn_order_costs contract, including its
-- monthly overhead allocation and return handling; do not copy old migration SQL.
with legacy as (
  select public.rpc_report('profitability', current_date - 400, current_date) as rows
), page as (
  select public.rpc_report_page('profitability', current_date - 400, current_date, 50, null, 'next') as data
)
select is((select data->'rows' from page),
  (select coalesce(jsonb_agg(x.value order by x.ord), '[]'::jsonb)
     from legacy, jsonb_array_elements(legacy.rows) with ordinality as x(value, ord)
    where x.ord <= 50),
  'profitability first page preserves production costing rows');
with legacy as (
  select public.rpc_report('profitability', current_date - 400, current_date) as rows
), page as (
  select public.rpc_report_page('profitability', current_date - 400, current_date, 50, null, 'next') as data
)
select is((select (data->>'total_count')::bigint from page),
  (select jsonb_array_length(rows)::bigint from legacy),
  'profitability total count matches the full legacy result');
with legacy as (
  select public.rpc_report('profitability', current_date - 400, current_date) as rows
), page as (
  select public.rpc_report_page('profitability', current_date - 400, current_date, 50, null, 'next') as data
)
select is((select (data->>'has_next')::boolean from page),
  (select jsonb_array_length(rows) > 50 from legacy),
  'profitability has_next matches the remaining row count');
select is((public.rpc_report_page('profitability', current_date - 400, current_date, 50, null, 'next')->>'has_previous')::boolean,
  false, 'profitability first page has no previous page');
with legacy as (
  select public.rpc_report('profitability', current_date - 400, current_date) as rows
), page1 as (
  select public.rpc_report_page('profitability', current_date - 400, current_date, 50, null, 'next') as data
), page2 as (
  select public.rpc_report_page('profitability', current_date - 400, current_date, 50, page1.data->'last_cursor', 'next') as data
  from page1
)
select ok(jsonb_array_length(page1.data->'rows') = 0 or
  page2.data->'rows' = (select coalesce(jsonb_agg(x.value order by x.ord), '[]'::jsonb)
    from legacy, jsonb_array_elements(legacy.rows) with ordinality as x(value, ord)
   where x.ord > 50 and x.ord <= 100),
  'profitability next cursor returns the next legacy slice')
from page1, page2;
with legacy as (
  select public.rpc_report('profitability', current_date - 400, current_date) as rows
), page1 as (
  select public.rpc_report_page('profitability', current_date - 400, current_date, 50, null, 'next') as data
), page2 as (
  select public.rpc_report_page('profitability', current_date - 400, current_date, 50, page1.data->'last_cursor', 'next') as data
  from page1
)
select ok(case when jsonb_array_length(page2.data->'rows') = 0 then true
  else (public.rpc_report_page('profitability', current_date - 400, current_date, 50,
        page2.data->'first_cursor', 'prev')->'rows') = page1.data->'rows'
  end,
  'profitability previous cursor returns the prior page')
from page1, page2;

-- Customer receipts: stable ordering is date DESC, code ASC, then row id.
with legacy as (
  select public.rpc_report('customer_payments', current_date - 400, current_date) as rows
), page as (
  select public.rpc_report_page('customer_payments', current_date - 400, current_date, 50, null, 'next') as data
)
select is((select data->'rows' from page),
  (select coalesce(jsonb_agg(x.value order by x.ord), '[]'::jsonb)
     from legacy, jsonb_array_elements(legacy.rows) with ordinality as x(value, ord)
    where x.ord <= 50),
  'customer payments first page preserves legacy rows and ordering');
with legacy as (
  select public.rpc_report('customer_payments', current_date - 400, current_date) as rows
), page as (
  select public.rpc_report_page('customer_payments', current_date - 400, current_date, 50, null, 'next') as data
)
select is((select (data->>'total_count')::bigint from page),
  (select jsonb_array_length(rows)::bigint from legacy),
  'customer payments total count matches the full legacy result');
with legacy as (
  select public.rpc_report('customer_payments', current_date - 400, current_date) as rows
), page as (
  select public.rpc_report_page('customer_payments', current_date - 400, current_date, 50, null, 'next') as data
)
select is((select (data->>'has_next')::boolean from page),
  (select jsonb_array_length(rows) > 50 from legacy),
  'customer payments has_next matches the remaining row count');
select is((public.rpc_report_page('customer_payments', current_date - 400, current_date, 50, null, 'next')->>'has_previous')::boolean,
  false, 'customer payments first page has no previous page');
with legacy as (
  select public.rpc_report('customer_payments', current_date - 400, current_date) as rows
), page1 as (
  select public.rpc_report_page('customer_payments', current_date - 400, current_date, 50, null, 'next') as data
), page2 as (
  select public.rpc_report_page('customer_payments', current_date - 400, current_date, 50, page1.data->'last_cursor', 'next') as data
  from page1
)
select ok(jsonb_array_length(page1.data->'rows') = 0 or
  page2.data->'rows' = (select coalesce(jsonb_agg(x.value order by x.ord), '[]'::jsonb)
    from legacy, jsonb_array_elements(legacy.rows) with ordinality as x(value, ord)
   where x.ord > 50 and x.ord <= 100),
  'customer payments next cursor returns the next legacy slice')
from page1, page2;
with legacy as (
  select public.rpc_report('customer_payments', current_date - 400, current_date) as rows
), page1 as (
  select public.rpc_report_page('customer_payments', current_date - 400, current_date, 50, null, 'next') as data
), page2 as (
  select public.rpc_report_page('customer_payments', current_date - 400, current_date, 50, page1.data->'last_cursor', 'next') as data
  from page1
)
select ok(case when jsonb_array_length(page2.data->'rows') = 0 then true
  else (public.rpc_report_page('customer_payments', current_date - 400, current_date, 50,
        page2.data->'first_cursor', 'prev')->'rows') = page1.data->'rows'
  end,
  'customer payments previous cursor returns the prior page')
from page1, page2;
with legacy as (
  select public.rpc_report('customer_payments', current_date - 400, current_date) as rows
), page as (
  select public.rpc_report_page('customer_payments', current_date - 400, current_date, 50, null, 'next') as data
)
select is((select (data->>'total_amount')::numeric from page),
  (select public.fn_money(coalesce(sum((x.value->>'amount')::numeric), 0))
     from legacy, jsonb_array_elements(legacy.rows) as x(value)),
  'customer payments total amount includes every page');

reset role;
select n, label, detail from tap.results where not ok;
select * from finish();
rollback;
