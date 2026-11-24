-- =============================================================================
-- 0060 — honour is_active on the customer create/update paths
--
-- The customer edit form has had a «الحالة» dropdown (نشط / موقوف) since it was
-- built, and db.js has always sent `is_active` in the patch. Neither RPC read
-- it, so choosing «موقوف» changed nothing and the customer stayed active with no
-- error shown. The column is also what the list filters on, so the setting is
-- not cosmetic: a stopped customer keeps taking new orders.
--
-- p_patch is a patch, not a whole row: a request that omits is_active must leave
-- the current value alone, exactly like phone/address/notes above it.
-- =============================================================================

-- ---------------------------------------------------------------- create
create or replace function public.rpc_create_customer(p jsonb, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(p);
  v_prev   jsonb;
  v_row    public.customers;
  v_letter text;
begin
  perform public.fn_require('customer.create');

  v_prev := public.fn_replay('rpc_create_customer', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if coalesce(btrim(p ->> 'name'), '') = '' then
    perform public.fn_raise('E_REQUIRED', 'customer name is required');
  end if;

  v_letter := public.fn_check_op_letter(p ->> 'op_letter');
  if v_letter is null then
    v_letter := public.fn_customer_free_letter();
  elsif exists (select 1 from public.customers c
                 where upper(btrim(coalesce(c.op_letter, ''))) = v_letter) then
    perform public.fn_raise('E_LETTER_TAKEN', 'حرف التشغيل ده مستخدم قبل كده');
  end if;

  insert into public.customers (code, name, op_letter, phone, address, notes, is_active, created_by)
  values (
    public.fn_next_code('CUS'),
    btrim(p ->> 'name'),
    v_letter,
    nullif(btrim(coalesce(p ->> 'phone', '')), ''),
    nullif(btrim(coalesce(p ->> 'address', '')), ''),
    nullif(btrim(coalesce(p ->> 'notes', '')), ''),
    coalesce((p ->> 'is_active')::boolean, true),
    auth.uid()
  )
  returning * into v_row;

  perform public.fn_audit('insert', 'customers', v_row.id::text, null, to_jsonb(v_row));
  perform public.fn_remember('rpc_create_customer', p_key, v_hash, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

-- ---------------------------------------------------------------- update
create or replace function public.rpc_update_customer(p_id uuid, p_patch jsonb, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_old    public.customers;
  v_new    public.customers;
  v_letter text;
begin
  perform public.fn_require('customer.edit');

  select * into v_old from public.customers where id = p_id;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'customer not found');
  end if;

  v_letter := v_old.op_letter;
  if p_patch ? 'op_letter' then
    v_letter := public.fn_check_op_letter(p_patch ->> 'op_letter');
    if v_letter is null then
      v_letter := public.fn_customer_free_letter();
    elsif exists (select 1 from public.customers c
                   where c.id <> p_id
                     and upper(btrim(coalesce(c.op_letter, ''))) = v_letter) then
      perform public.fn_raise('E_LETTER_TAKEN', 'حرف التشغيل ده مستخدم قبل كده');
    end if;
  end if;

  update public.customers set
    name      = coalesce(nullif(btrim(coalesce(p_patch ->> 'name', '')), ''), name),
    op_letter = v_letter,
    phone     = case when p_patch ? 'phone'
                     then nullif(btrim(coalesce(p_patch ->> 'phone', '')), '')
                     else phone end,
    address   = case when p_patch ? 'address'
                     then nullif(btrim(coalesce(p_patch ->> 'address', '')), '')
                     else address end,
    notes     = case when p_patch ? 'notes'
                     then nullif(btrim(coalesce(p_patch ->> 'notes', '')), '')
                     else notes end,
    is_active = case when p_patch ? 'is_active'
                     then coalesce((p_patch ->> 'is_active')::boolean, is_active)
                     else is_active end,
    updated_by = auth.uid()
  where id = p_id
  returning * into v_new;

  perform public.fn_audit('update', 'customers', p_id::text, to_jsonb(v_old), to_jsonb(v_new));
  return to_jsonb(v_new);
end;
$$;
