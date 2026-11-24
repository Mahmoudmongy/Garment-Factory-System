/* ============================================================================
   حرف التشغيل لازم يبقى لاتيني.

   الكود اللي على الليبل بيتطبع Code128B، والـ encoder في 01-barcode-pdf.js
   بيتخطى أي حرف بره ASCII بصمت. فعميل حرفه «م» كوده مM0001، والليبل بيتسكان
   M0001 — يعني سكانر بيقرا كود مش موجود في القاعدة، والشنطة بتضيع من التتبع.

   السرفر كان بياخد أي حرف، والـ seed نفسه زرع «م» و«ع». الحل إن الحرف يبقى
   A..Z (أو AA..ZZ) على مستوى الجدول كمان، مش في الدالة بس، عشان أي مسار كتابة
   تاني — استيراد، SQL مباشر — يترفض بنفس القاعدة.

   الحروف العربية الموجودة بتتغيّر لحروف لاتينية فاضية؛ الكود بيتولّد من جديد
   من نفس الحرف، فالشنط القديمة بتحتفظ بكودها المسجّل زي ما هو.
   ========================================================================== */

-- Letter is one or two Latin capitals. Machine-readable, and printable.
alter table public.customers
  drop constraint if exists customers_op_letter_latin;
alter table public.customers
  add constraint customers_op_letter_latin
  check (op_letter is null or op_letter ~ '^[A-Z]{1,2}$');

-- Existing letters that a barcode cannot carry: give those customers the next
-- free Latin letter.
do $$
declare
  r record;
begin
  for r in
    select id from public.customers
     where op_letter is not null and op_letter !~ '^[A-Z]{1,2}$'
     order by created_at
  loop
    update public.customers
       set op_letter = public.fn_customer_free_letter()
     where id = r.id;
  end loop;
end;
$$;

-- The RPCs validate up front so the user gets an Arabic sentence instead of a
-- constraint-violation string.
create or replace function public.fn_check_op_letter(p_letter text)
returns text
language plpgsql
immutable
as $$
declare
  v text := nullif(upper(btrim(coalesce(p_letter, ''))), '');
begin
  if v is null then
    return null;
  end if;
  if v !~ '^[A-Z]{1,2}$' then
    perform public.fn_raise('E_LETTER_NOT_LATIN',
      'حرف التشغيل لازم يكون حرف إنجليزي (A–Z) — الباركود مش بيقرا العربي');
  end if;
  return v;
end;
$$;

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

  v_letter := public.fn_check_op_letter(p ->> 'op_letter');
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
    updated_by = auth.uid()
  where id = p_id
  returning * into v_new;

  perform public.fn_audit('update', 'customers', p_id::text, to_jsonb(v_old), to_jsonb(v_new));
  return to_jsonb(v_new);
end;
$$;
