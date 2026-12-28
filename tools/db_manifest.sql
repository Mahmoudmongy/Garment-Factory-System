-- Deterministic fingerprint of a database: object counts, per-table row counts and the
-- money/stock totals the app derives from them. Two databases with the same manifest are
-- indistinguishable to the screens; used by tools/backup_db.sh and tools/restore_db.sh to
-- prove a restore is complete instead of "pg_restore exited 0".
\pset tuples_only on
\pset format unaligned
\pset fieldsep '|'

with objects as (
  select 'tables' as k, count(*) as n from pg_tables where schemaname = 'public'
  union all select 'views', count(*) from pg_views where schemaname = 'public'
  union all select 'policies', count(*) from pg_policies where schemaname = 'public'
  union all select 'indexes', count(*) from pg_indexes where schemaname = 'public'
  union all select 'constraints', count(*) from pg_constraint con
    join pg_namespace ns on ns.oid = con.connamespace where ns.nspname = 'public'
  union all select 'functions', count(*) from pg_proc p
    join pg_namespace ns on ns.oid = p.pronamespace where ns.nspname = 'public'
  union all select 'triggers', count(*) from pg_trigger t
    join pg_class c on c.oid = t.tgrelid
    join pg_namespace ns on ns.oid = c.relnamespace
    where ns.nspname = 'public' and not t.tgisinternal
)
select 'schema|' || k || '|' || n from objects order by 1;

select 'rows|' || tablename || '|' ||
  (xpath('/row/c/text()', query_to_xml(
     format('select count(*) as c from public.%I', tablename), false, true, '')))[1]::text
from pg_tables where schemaname = 'public' order by tablename;

create temp table _manifest_money(label text, value numeric(24,4));
do $$
declare m record; v numeric;
begin
  for m in
    select * from (values
      ('invoices_subtotal',       'select sum(subtotal) from public.invoices'),
      ('invoices_active',         'select sum(subtotal) from public.invoices where status = ''active'''),
      ('payments_active',         'select sum(amount) from public.customer_payments where status = ''active'''),
      ('allocations',             'select sum(amount) from public.payment_allocations'),
      ('cash_in',                 'select sum(amount) from public.financial_transactions where direction = ''in'''),
      ('cash_out',                'select sum(amount) from public.financial_transactions where direction = ''out'''),
      ('expenses_active',         'select sum(amount) from public.expenses where status = ''active'''),
      ('worker_payments_active',  'select sum(amount) from public.worker_payments where status = ''active'''),
      ('stock_qty',               'select sum(quantity) from public.inventory_transactions'),
      ('stock_value',             'select sum(quantity * unit_cost) from public.inventory_transactions'),
      ('customer_outstanding',    'select sum(outstanding_balance) from public.v_customer_balances'),
      ('supplier_outstanding',    'select sum(outstanding_balance) from public.v_supplier_balances'),
      ('stock_view_qty',          'select sum(quantity) from public.v_ui_stock'),
      ('stock_view_value',        'select sum(value) from public.v_ui_stock')
    ) as t(label, q)
  loop
    begin
      execute m.q into v;
      insert into _manifest_money values (m.label, coalesce(v, 0));
    exception when others then
      insert into _manifest_money values (m.label, null);
    end;
  end loop;
end $$;
select 'money|' || label || '|' || coalesce(value::text, 'MISSING')
from _manifest_money order by label;
