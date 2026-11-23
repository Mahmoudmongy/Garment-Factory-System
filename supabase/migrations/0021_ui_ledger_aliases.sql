-- =============================================================================
-- 0021 — Read models for the cash and warehouse ledgers
--
-- v2 renamed the columns the screens still read, and changed one meaning:
--
--   financial_transactions   txn_date -> transaction_date
--                            category -> source_type
--                            signed amount -> amount + direction
--   inventory_transactions   movement -> txn_type + direction
--                            txn_date -> transaction_date
--   fabric_movements         movement -> movement_type
--                            txn_date -> movement_date
--                            colour/quantity -> fabric_movement_lines
--
-- Mapping these in the views keeps the old names working for every screen at
-- once, instead of editing 15 call sites and hoping none was missed.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- The cash ledger, with the signed amount the screens do arithmetic on.
--
-- v2 stores amount as a positive number and puts the sign in `direction`. The
-- screens subtract outgoing rows and colour them red when negative, so the view
-- restores the sign: a screen that summed `amount` as-is would report every
-- payment as money coming in.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_cash cascade;
create or replace view public.v_ui_cash as
  select
    t.id,
    t.seq,
    t.account_id,
    t.transaction_date                    as txn_date,
    t.transaction_date,
    case when t.direction = 'out' then -t.amount else t.amount end as amount,
    t.direction,
    t.source_type                         as category,
    t.source_type,
    t.description,
    t.method_code,
    t.reference_no,
    t.cheque_due_date,
    t.source_id,
    t.transfer_group_id,
    t.reverses_id,
    t.idempotency_key,
    t.created_by,
    t.created_at,
    -- The customer a receipt belongs to lives on the payment, not the ledger row.
    cp.customer_id
  from public.financial_transactions t
  left join public.customer_payments cp
    on t.source_type = 'customer_payment' and cp.id = t.source_id;

-- -----------------------------------------------------------------------------
-- The stock ledger. `quantity` keeps the sign the screens already assume.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_stock_moves cascade;
create or replace view public.v_ui_stock_moves as
  select
    t.id,
    t.seq,
    t.transaction_date                    as txn_date,
    t.transaction_date,
    t.txn_type                            as movement,
    t.txn_type,
    t.direction,
    case when t.direction = 'out' then -t.quantity else t.quantity end as quantity,
    t.item_id,
    t.warehouse_id,
    t.unit,
    t.ownership,
    t.customer_id,
    t.production_order_id,
    t.unit_cost,
    t.source_type,
    t.source_id,
    t.notes,
    t.reverses_id,
    t.created_at
  from public.inventory_transactions t;

-- -----------------------------------------------------------------------------
-- Fabric movements, flattened back to one row per line.
--
-- v2 keeps the movement header (who, when, which kind) apart from the lines
-- (which colour, how many meters), so the warehouse screen reads a single flat
-- row per line here.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_fabric_moves cascade;
create or replace view public.v_ui_fabric_moves as
  select
    l.id                                  as line_id,
    m.id,
    m.movement_type                       as movement,
    m.movement_type,
    m.movement_date                       as txn_date,
    m.movement_date,
    m.customer_id,
    c.name                                as customer_name,
    l.item_id,
    i.name                                as colour,
    l.meters                              as quantity,
    l.production_order_id,
    l.production_order_id                 as order_id,
    m.notes,
    m.created_at
  from public.fabric_movements m
  join public.fabric_movement_lines l on l.movement_id = m.id
  join public.customers c on c.id = m.customer_id
  left join public.items i on i.id = l.item_id;

-- -----------------------------------------------------------------------------
-- Grants: same shape as 0019. security_invoker keeps the row-level policies on
-- the tables underneath in force.
-- -----------------------------------------------------------------------------
do $$
declare
  r record;
begin
  for r in
    select * from (values
      ('v_ui_cash',         'account.view'),
      ('v_ui_stock_moves',  'inventory.view'),
      ('v_ui_fabric_moves', 'inventory.view')
    ) as t(tbl, perm)
  loop
    execute format('alter view public.%I set (security_invoker = true)', r.tbl);
    execute format('revoke all on public.%I from anon', r.tbl);
    execute format('grant select on public.%I to authenticated', r.tbl);
  end loop;
end;
$$;
