/* ============================================================================
   حرف التشغيل بقى جزء من كود الشنطة (<حرف العميل><المقاس><المسلسل>)، فلو
   عميلين ليهم نفس الحرف الكود بيبقى ملخبط: MM0001 بتاعة مين؟

   الشاشة كانت بتوعد بحاجتين ومفيش واحدة فيهم متعملة: «سيبه فاضي والنظام
   يختار»، ورسالة «حرف التشغيل ده مستخدم قبل كده» (E_LETTER_TAKEN) اللي كانت
   جاهزة في 00-core.js من غير ما السرفر يبعتها أبداً.

   هنا الحاجتين بقوا حقيقيين: الحرف الفاضي بيتختار تلقائي من الحروف اللي لسه
   فاضية، والحرف المكرر بيترفض برسالة عربية مفهومة.
   ========================================================================== */

create or replace function public.fn_customer_free_letter()
returns text
language plpgsql
as $$
declare
  v_letter text;
begin
  /* A..Z، وبعد كده AA..ZZ لو الحروف الفردية خلصت. الترتيب بالأقصر الأول
     عشان أول عميل ياخد حرف واحد، مش AA. */
  select cand.l into v_letter
    from (
      select chr(g)::text as l from generate_series(65, 90) g
      union all
      select chr(g) || chr(h) from generate_series(65, 90) g, generate_series(65, 90) h
    ) cand
   where not exists (
     select 1 from public.customers c
      where upper(btrim(coalesce(c.op_letter, ''))) = cand.l)
   order by length(cand.l), cand.l
   limit 1;

  if v_letter is null then
    perform public.fn_raise('E_LETTER_TAKEN', 'كل الحروف مستخدمة — اكتب حرف مخصص');
  end if;
  return v_letter;
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_create_customer(p, p_key)
--   p: { name, op_letter?, phone?, address?, notes? }
-- Blank letter = pick a free one. A letter already in use is refused.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_create_customer(p jsonb, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash   text := public.fn_request_hash(p);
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

  v_letter := nullif(upper(btrim(coalesce(p ->> 'op_letter', ''))), '');
  if v_letter is null then
    v_letter := public.fn_customer_free_letter();
  elsif exists (select 1 from public.customers c
                 where upper(btrim(coalesce(c.op_letter, ''))) = v_letter) then
    perform public.fn_raise('E_LETTER_TAKEN', 'حرف التشغيل ده مستخدم قبل كده');
  end if;

  insert into public.customers (code, name, op_letter, phone, address, notes, created_by)
  values (
    public.fn_next_code('CUS'),
    btrim(p ->> 'name'),
    v_letter,
    nullif(btrim(coalesce(p ->> 'phone', '')), ''),
    nullif(btrim(coalesce(p ->> 'address', '')), ''),
    nullif(btrim(coalesce(p ->> 'notes', '')), ''),
    auth.uid()
  )
  returning * into v_row;

  perform public.fn_audit('insert', 'customers', v_row.id::text, null, to_jsonb(v_row));
  perform public.fn_remember('rpc_create_customer', p_key, v_hash, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

-- -----------------------------------------------------------------------------
-- rpc_update_customer(p_id, p_patch, p_key)
-- The edit path follows the same rules: clearing the letter picks a free one,
-- and a letter owned by another customer is refused.
-- -----------------------------------------------------------------------------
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
    v_letter := nullif(upper(btrim(coalesce(p_patch ->> 'op_letter', ''))), '');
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
    updated_by = auth.uid()
  where id = p_id
  returning * into v_new;

  perform public.fn_audit('update', 'customers', p_id::text, to_jsonb(v_old), to_jsonb(v_new));
  return to_jsonb(v_new);
end;
$$;

-- A letter only divides customers if it is unique. The RPCs enforce it in the
-- message the UI already knows; the index keeps bulk imports honest.
create unique index if not exists customers_op_letter_key
  on public.customers (upper(btrim(op_letter)))
  where nullif(btrim(coalesce(op_letter, '')), '') is not null;
