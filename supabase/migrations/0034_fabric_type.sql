-- Fabric gains a type, separate from its colour.
--
-- Until now a fabric item was identified by colour alone: receiving "كحلي"
-- created an item named كحلي. That works while a factory buys one kind of
-- cloth, and stops working the moment two types share a colour — cotton كحلي
-- and polyester كحلي collapsed into one balance, and neither could be told
-- apart on the warehouse screen or in the fabric-usage report.
--
-- The type is a plain text column on items rather than its own table. Types
-- are entered freehand on the receipt, exactly like item names on the supplies
-- receipt, and a new type has to be usable without leaving the form. A lookup
-- table would add a create-then-refer step for no benefit at this size.
--
-- Receipts keep working unchanged: an item with a null fabric_type still
-- matches on colour alone, so existing rows and any caller that sends only a
-- colour behave as before.

alter table public.items
  add column if not exists fabric_type text;

comment on column public.items.fabric_type is
  'نوع القماش (قطن، بوليستر …). فاضي للأصناف غير القماشية.';

create index if not exists items_fabric_type_idx
  on public.items (lower(fabric_type))
  where fabric_type is not null;

-- -----------------------------------------------------------------------------
-- v_ui_fabric: expose the type next to the colour so the balances table and
-- the customer statement can show both. A customer can hold كحلي in two types
-- and the two balances must not look like one row.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_fabric cascade;
create or replace view public.v_ui_fabric as
  select
    t.customer_id,
    c.name                               as customer_name,
    t.item_id,
    i.code,
    i.name                               as item_name,
    i.name                               as colour,
    i.fabric_type,
    i.base_unit,
    sum(case when t.direction = 'in' then t.quantity else -t.quantity end) as quantity,
    sum(case when t.direction = 'in' then t.quantity else -t.quantity end) as meters,
    sum(case when t.direction = 'in' then t.quantity else -t.quantity end) as balance
  from public.inventory_transactions t
  join public.customers c on c.id = t.customer_id
  join public.items i on i.id = t.item_id
  where t.ownership = 'customer'
  group by t.customer_id, c.name, t.item_id, i.code, i.name, i.fabric_type, i.base_unit
  having sum(case when t.direction = 'in' then t.quantity else -t.quantity end) <> 0;

alter view public.v_ui_fabric set (security_invoker = true);
grant select on public.v_ui_fabric to authenticated, anon;

-- -----------------------------------------------------------------------------
-- v_ui_fabric_moves: the movement log carries the type too, so a line reads
-- "قطن · كحلي" instead of a bare colour.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_fabric_moves cascade;
create or replace view public.v_ui_fabric_moves as
  select
    l.id                          as line_id,
    m.id,
    m.movement_type               as movement,
    m.movement_type,
    m.movement_date               as txn_date,
    m.movement_date,
    m.customer_id,
    c.name                        as customer_name,
    l.item_id,
    i.name                        as colour,
    i.fabric_type,
    l.meters                      as quantity,
    l.production_order_id,
    l.production_order_id         as order_id,
    m.notes,
    m.created_at
  from public.fabric_movements m
  join public.fabric_movement_lines l on l.movement_id = m.id
  join public.customers c on c.id = m.customer_id
  left join public.items i on i.id = l.item_id;

alter view public.v_ui_fabric_moves set (security_invoker = true);
grant select on public.v_ui_fabric_moves to authenticated, anon;
