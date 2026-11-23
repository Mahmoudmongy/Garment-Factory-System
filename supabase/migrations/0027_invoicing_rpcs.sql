-- =============================================================================
-- 0027 — Customer invoicing: the write path
--
-- 0007 created invoices, invoice_lines, credit_notes and the receivables view,
-- and 0022 added the payments that settle them. Nothing ever wrote an invoice,
-- so the screen collected an amount, a description and a list of orders and
-- then stopped at a blocked call. This adds the four writes it was waiting for.
--
-- Shape follows the reference program (see legacy/migrations_v1/0021):
--   * An invoice carries a header amount and a free-text description, not line
--     items. That is what the form collects (التاريخ / المبلغ / البيان) and
--     what the statement prints.
--   * invoice_lines exists only to trace an invoice back to the orders that
--     earned it, so "المفوتر" per order stays an aggregate.
--   * An invoice is a receivable, not a journal entry. It never posts to
--     financial_transactions — only a payment does, when money actually moves.
--     That is why voiding an invoice is a status change and not a reversal.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- rpc_create_invoice(p_customer, p_amount, p_description, p_date, p_orders, p_key)
--
-- One amount spread evenly over the chosen orders. Even split is what the form
-- implies: it asks for a single amount and a list of orders, and the hint
-- beside the list says the amount is divided between them.
--
-- Orders belonging to another customer are ignored rather than rejected: the
-- picker only offers that customer's orders, so a foreign id means a stale
-- page, and refusing the whole invoice over it would be a worse outcome than
-- billing the customer for what they actually owe.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_create_invoice(
  p_customer    uuid,
  p_amount      numeric,
  p_description text   default null,
  p_date        date   default null,
  p_orders      uuid[] default '{}',
  p_key         text   default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash   text := public.fn_request_hash(jsonb_build_object(
                    'customer', p_customer, 'amount', p_amount,
                    'description', p_description, 'date', p_date,
                    'orders', to_jsonb(p_orders)));
  v_prev   jsonb;
  v_row    public.invoices;
  v_amt    numeric := public.fn_money(coalesce(p_amount, 0));
  v_date   date := coalesce(p_date, current_date);
  v_n      int;
  v_split  numeric;
  v_last   numeric;
  v_result jsonb;
begin
  perform public.fn_require('customer.invoice.create');

  v_prev := public.fn_replay('rpc_create_invoice', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if p_customer is null then
    perform public.fn_raise('E_REQUIRED', 'pick a customer');
  end if;
  if v_amt <= 0 then
    perform public.fn_raise('E_INVALID', 'amount must be greater than zero');
  end if;
  if v_date > current_date then
    perform public.fn_raise('E_INVALID', 'the invoice date cannot be in the future');
  end if;
  if not exists (select 1 from public.customers where id = p_customer) then
    perform public.fn_raise('E_NOT_FOUND', 'customer not found');
  end if;

  insert into public.invoices
    (code, customer_id, invoice_date, subtotal, notes,
     idempotency_key, request_hash, created_by)
  values
    (public.fn_next_code('INV'), p_customer, v_date, v_amt,
     nullif(btrim(coalesce(p_description, '')), ''),
     p_key, v_hash, auth.uid())
  returning * into v_row;

  select count(*) into v_n
    from (select distinct o.id from unnest(coalesce(p_orders, '{}')) as o(id)) d
   where exists (select 1 from public.production_orders po
                  where po.id = d.id and po.customer_id = p_customer);

  if v_n > 0 then
    -- Round each share down and give the remainder to the last line, so the
    -- lines always add back up to the invoice total.
    v_split := public.fn_money(floor(v_amt / v_n * 100) / 100);
    v_last  := public.fn_money(v_amt - v_split * (v_n - 1));

    insert into public.invoice_lines (invoice_id, description, quantity, unit_price)
    select v_row.id,
           'أمر تشغيل ' || po.code,
           1,
           case when row_number() over (order by po.code) = v_n then v_last else v_split end
      from public.production_orders po
     where po.id in (select distinct o.id from unnest(coalesce(p_orders, '{}')) as o(id))
       and po.customer_id = p_customer;
  end if;

  perform public.fn_audit('insert', 'invoices', v_row.id::text, null, to_jsonb(v_row));
  v_result := to_jsonb(v_row);
  perform public.fn_remember('rpc_create_invoice', p_key, v_hash, v_result);
  return v_result;
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_void_invoice(p_id, p_reason, p_key)
--
-- Money already allocated against the invoice would silently drop out of the
-- customer's outstanding balance the moment the invoice stopped counting, so
-- the allocations have to be released first. Refusing is the honest answer:
-- the caller can see which payments are in the way.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_void_invoice(
  p_id     uuid,
  p_reason text,
  p_key    text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash    text := public.fn_request_hash(jsonb_build_object(
                     'invoice', p_id, 'reason', p_reason));
  v_prev    jsonb;
  v_old     public.invoices;
  v_new     public.invoices;
  v_blocked int;
  v_result  jsonb;
begin
  perform public.fn_require('customer.invoice.void');

  v_prev := public.fn_replay('rpc_void_invoice', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'a reason of at least 3 characters is required');
  end if;

  select * into v_old from public.invoices where id = p_id;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'invoice not found');
  end if;
  if v_old.status = 'void' then
    perform public.fn_raise('E_ALREADY_VOID', 'this invoice is already void');
  end if;

  select count(*) into v_blocked
    from public.payment_allocations pa
    join public.customer_payments p on p.id = pa.payment_id
   where pa.invoice_id = p_id and p.status = 'active';

  if v_blocked > 0 then
    perform public.fn_raise('E_INVOICE_HAS_PAYMENTS',
      'release the ' || v_blocked || ' payment(s) allocated to this invoice first');
  end if;

  update public.invoices
     set status = 'void', void_reason = btrim(p_reason)
   where id = p_id
  returning * into v_new;

  perform public.fn_audit('void', 'invoices', p_id::text,
                          to_jsonb(v_old), to_jsonb(v_new), p_reason);
  v_result := to_jsonb(v_new);
  perform public.fn_remember('rpc_void_invoice', p_key, v_hash, v_result);
  return v_result;
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_create_credit_note(p_customer, p_amount, p_reason, p_invoice, p_date, p_key)
--
-- A credit note is a document with a reason, not a receipt: it reduces what
-- the customer owes without money changing hands.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_create_credit_note(
  p_customer uuid,
  p_amount   numeric,
  p_reason   text,
  p_invoice  uuid default null,
  p_date     date default null,
  p_key      text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash   text := public.fn_request_hash(jsonb_build_object(
                    'customer', p_customer, 'amount', p_amount,
                    'reason', p_reason, 'invoice', p_invoice, 'date', p_date));
  v_prev   jsonb;
  v_row    public.credit_notes;
  v_amt    numeric := public.fn_money(coalesce(p_amount, 0));
  v_date   date := coalesce(p_date, current_date);
  v_inv    public.invoices;
  v_due    numeric;
  v_result jsonb;
begin
  perform public.fn_require('customer.creditnote.create');

  v_prev := public.fn_replay('rpc_create_credit_note', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if p_customer is null then
    perform public.fn_raise('E_REQUIRED', 'pick a customer');
  end if;
  if v_amt <= 0 then
    perform public.fn_raise('E_INVALID', 'amount must be greater than zero');
  end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'a reason of at least 3 characters is required');
  end if;
  if v_date > current_date then
    perform public.fn_raise('E_INVALID', 'the date cannot be in the future');
  end if;
  if not exists (select 1 from public.customers where id = p_customer) then
    perform public.fn_raise('E_NOT_FOUND', 'customer not found');
  end if;

  if p_invoice is not null then
    select * into v_inv from public.invoices where id = p_invoice;
    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'invoice not found');
    end if;
    if v_inv.customer_id <> p_customer then
      perform public.fn_raise('E_INVALID', 'that invoice belongs to another customer');
    end if;
    if v_inv.status <> 'active' then
      perform public.fn_raise('E_ALREADY_VOID', 'that invoice is void');
    end if;

    -- Crediting more than the invoice still owes would leave it overpaid by a
    -- document that claims to correct it. "Still owes" is the header minus the
    -- live allocations and the credit notes already raised against it.
    select public.fn_money(v_inv.subtotal
             - coalesce(sum(pa.amount), 0)
             - coalesce((select sum(cn.amount) from public.credit_notes cn
                          where cn.invoice_id = p_invoice and cn.status = 'active'), 0))
      into v_due
      from public.payment_allocations pa
     where pa.invoice_id = p_invoice;

    if v_amt > v_due then
      perform public.fn_raise('E_INVALID',
        'only ' || v_due || ' is still owed on that invoice');
    end if;
  end if;

  insert into public.credit_notes
    (code, customer_id, invoice_id, amount, note_date, reason,
     idempotency_key, created_by)
  values
    (public.fn_next_code('CN'), p_customer, p_invoice, v_amt, v_date,
     btrim(p_reason), p_key, auth.uid())
  returning * into v_row;

  perform public.fn_audit('insert', 'credit_notes', v_row.id::text, null, to_jsonb(v_row));
  v_result := to_jsonb(v_row);
  perform public.fn_remember('rpc_create_credit_note', p_key, v_hash, v_result);
  return v_result;
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_void_credit_note(p_id, p_reason, p_key)
-- -----------------------------------------------------------------------------
create or replace function public.rpc_void_credit_note(
  p_id     uuid,
  p_reason text,
  p_key    text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash   text := public.fn_request_hash(jsonb_build_object(
                   'credit_note', p_id, 'reason', p_reason));
  v_prev   jsonb;
  v_old    public.credit_notes;
  v_new    public.credit_notes;
  v_result jsonb;
begin
  perform public.fn_require('customer.creditnote.void');

  v_prev := public.fn_replay('rpc_void_credit_note', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'a reason of at least 3 characters is required');
  end if;

  select * into v_old from public.credit_notes where id = p_id;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'credit note not found');
  end if;
  if v_old.status = 'void' then
    perform public.fn_raise('E_ALREADY_VOID', 'this credit note is already void');
  end if;

  update public.credit_notes
     set status = 'void', void_reason = btrim(p_reason)
   where id = p_id
  returning * into v_new;

  perform public.fn_audit('void', 'credit_notes', p_id::text,
                          to_jsonb(v_old), to_jsonb(v_new), p_reason);
  v_result := to_jsonb(v_new);
  perform public.fn_remember('rpc_void_credit_note', p_key, v_hash, v_result);
  return v_result;
end;
$$;

-- -----------------------------------------------------------------------------
-- The invoices tab reads three figures the invoice row cannot answer alone:
-- how much of it was paid, how much was credited, and what is left. Those are
-- aggregates over the allocations and credit notes, so they belong in a view.
--
-- v_ui_invoices gains `description`, which the table stores as `notes` and the
-- screen prints as البيان. `subtotal as amount` already existed and the screens
-- rely on both names, so both stay.
-- -----------------------------------------------------------------------------
drop view if exists public.v_ui_invoices cascade;
create or replace view public.v_ui_invoices as
  select
    i.id,
    i.code,
    i.customer_id,
    c.name                    as customer_name,
    i.order_id,
    o.code                    as order_code,
    i.invoice_date,
    i.due_date,
    i.subtotal,
    i.subtotal                as amount,
    i.notes,
    i.notes                   as description,
    i.status,
    i.void_reason,
    i.created_at
  from public.invoices i
  join public.customers c on c.id = i.customer_id
  left join public.production_orders o on o.id = i.order_id;

alter view public.v_ui_invoices set (security_invoker = true);
revoke all on public.v_ui_invoices from anon;
grant select on public.v_ui_invoices to authenticated;

drop view if exists public.v_ui_invoice_status cascade;
create or replace view public.v_ui_invoice_status as
  select
    i.id,
    i.code,
    i.customer_id,
    i.invoice_date,
    i.subtotal                                        as amount,
    i.notes                                           as description,
    i.status,
    coalesce(al.paid, 0)                              as paid_amount,
    coalesce(cn.total, 0)                             as credited_amount,
    public.fn_money(i.subtotal - coalesce(al.paid, 0) - coalesce(cn.total, 0))
                                                      as remaining_amount
  from public.invoices i
  left join (
    select pa.invoice_id, public.fn_money(sum(pa.amount)) as paid
      from public.payment_allocations pa
      join public.customer_payments p on p.id = pa.payment_id and p.status = 'active'
     group by pa.invoice_id
  ) al on al.invoice_id = i.id
  left join (
    select invoice_id, public.fn_money(sum(amount)) as total
      from public.credit_notes
     where status = 'active' and invoice_id is not null
     group by invoice_id
  ) cn on cn.invoice_id = i.id;

alter view public.v_ui_invoice_status set (security_invoker = true);
revoke all on public.v_ui_invoice_status from anon;
grant select on public.v_ui_invoice_status to authenticated;

drop view if exists public.v_ui_credit_notes cascade;
create or replace view public.v_ui_credit_notes as
  select
    cn.id,
    cn.code,
    cn.customer_id,
    c.name                    as customer_name,
    cn.invoice_id,
    i.code                    as invoice_code,
    cn.note_date,
    cn.amount,
    cn.reason,
    cn.status,
    cn.void_reason,
    cn.created_at
  from public.credit_notes cn
  join public.customers c on c.id = cn.customer_id
  left join public.invoices i on i.id = cn.invoice_id;

alter view public.v_ui_credit_notes set (security_invoker = true);
revoke all on public.v_ui_credit_notes from anon;
grant select on public.v_ui_credit_notes to authenticated;
