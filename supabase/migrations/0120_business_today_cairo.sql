-- ============================================================================
-- 0120 — «النهارده» بتوقيت القاهرة في كل التحقق من التاريخ
--
-- المشكلة: Supabase يشغّل القاعدة على UTC. بعد منتصف الليل بتوقيت القاهرة
-- (UTC+2) يبقى current_date في السيرفر هو اليوم السابق، فأي شاشة ترسل تاريخ
-- اليوم المحلي تُرفض كأنه تاريخ مستقبلي. حدث فعليًا في صرف الأجور 26/12/2026
-- الساعة 00:07.
--
-- الحل: fn_today() ترجع تاريخ القاهرة (مع مراعاة التوقيت الصيفي)، وكل دوال
-- التحقق من التاريخ وصرف الأجور تستخدمها بدل current_date. لا يتغير تعريف
-- أي جدول ولا أي رصيد؛ التغيير في منطق «ما هو اليوم» فقط.
-- ============================================================================
begin;

-- الجلسات الجديدة (بما فيها PostgREST) تشوف اليوم بتوقيت القاهرة كذلك.
do $$
begin
  execute format('alter database %I set timezone = %L', current_database(), 'Africa/Cairo');
end $$;

create or replace function public.fn_today()
returns date
language sql
stable
parallel safe
as $$
  select (now() at time zone 'Africa/Cairo')::date;
$$;

revoke all on function public.fn_today() from public, anon;
grant execute on function public.fn_today() to authenticated, service_role;

CREATE OR REPLACE FUNCTION public.rpc_receive_customer_supplies(p_customer uuid, p_date date, p_lines jsonb, p_order uuid DEFAULT NULL::uuid, p_notes text DEFAULT NULL::text, p_key text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_hash  text := public.fn_request_hash(jsonb_build_object(
                    'customer', p_customer, 'date', p_date,
                    'lines', p_lines, 'order', p_order));
  v_move  public.fabric_movements;
  v_wh    uuid := public.fn_warehouse_for('customer_fabric');
  v_line  jsonb;
  v_item  public.items;
  v_qty   numeric;
  v_unit  text;
  v_ids   uuid[] := '{}';
  v_prev  jsonb;
  v_order_cust uuid;
  v_result jsonb;
  v_line_no integer := 0;
begin
  perform public.fn_require('inventory.receive');

  if p_customer is null then
    perform public.fn_raise('E_REQUIRED', 'pick a customer');
  end if;
  if p_date is null or p_date > public.fn_today() then
    perform public.fn_raise('E_FUTURE_DATE', 'the date is required and cannot be in the future');
  end if;
  if jsonb_array_length(coalesce(p_lines, '[]'::jsonb)) = 0 then
    perform public.fn_raise('E_REQUIRED', 'add at least one line');
  end if;

  if p_key is not null and p_key <> '' then
    perform pg_advisory_xact_lock(hashtext('rpc_receive_customer_supplies'), hashtext(p_key));
  end if;
  v_prev := public.fn_replay('rpc_receive_customer_supplies', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if p_order is not null then
    select customer_id into v_order_cust
      from public.production_orders where id = p_order;
    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'order not found');
    end if;
    if v_order_cust <> p_customer then
      perform public.fn_raise('E_INVALID', 'the order belongs to another customer');
    end if;
  end if;

  insert into public.fabric_movements
    (movement_type, customer_id, movement_date, notes, idempotency_key, request_hash, created_by)
  values
    ('receipt', p_customer, p_date, nullif(btrim(coalesce(p_notes, '')), ''),
     p_key, v_hash, auth.uid())
  returning * into v_move;

  for v_line in select * from jsonb_array_elements(p_lines)
  loop
    v_line_no := v_line_no + 1;
    v_qty := coalesce((v_line ->> 'quantity')::numeric,
                      (v_line ->> 'meters')::numeric, 0);
    if v_qty <= 0 then
      perform public.fn_raise('E_INVALID', 'quantity must be greater than zero');
    end if;

    if nullif(v_line ->> 'item_id', '') is null
       and coalesce(btrim(v_line ->> 'name'), '') = ''
       and coalesce(btrim(v_line ->> 'color'), '') <> '' then
      v_line := v_line || jsonb_build_object('name', btrim(v_line ->> 'color'), 'unit', 'متر');
    end if;

    if nullif(v_line ->> 'item_id', '') is not null then
      select * into v_item from public.items where id = (v_line ->> 'item_id')::uuid;
      if not found then
        perform public.fn_raise('E_NOT_FOUND', 'item not found');
      end if;
      v_unit := v_item.base_unit;
    else
      if coalesce(btrim(v_line ->> 'name'), '') = '' then
        perform public.fn_raise('E_REQUIRED', 'write the item name');
      end if;
      select * into v_item from public.items
       where lower(btrim(name)) = lower(btrim(v_line ->> 'name'))
       limit 1;
      if found then
        v_unit := v_item.base_unit;
      else
        v_unit := coalesce(nullif(btrim(coalesce(v_line ->> 'unit', '')), ''), 'قطعة');
        insert into public.items (code, name, category, base_unit, created_by)
        values (public.fn_next_code('ITM'), btrim(v_line ->> 'name'), 'fabric', v_unit, auth.uid())
        returning * into v_item;
      end if;
    end if;

    insert into public.inventory_transactions
      (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
       ownership, customer_id, production_order_id, source_type, source_id,
       idempotency_key, created_by)
    values
      (p_date, 'receipt', 'in', v_item.id, v_wh, v_qty, v_unit,
       'customer', p_customer, p_order, 'customer_receipt', v_move.id,
       case when p_key is null or p_key = '' then null else p_key || ':l' || v_line_no end,
       auth.uid());

    insert into public.fabric_movement_lines (movement_id, item_id, meters, production_order_id)
    values (v_move.id, v_item.id, v_qty, p_order);

    v_ids := array_append(v_ids, v_item.id);
  end loop;

  v_result := jsonb_build_object('id', v_move.id, 'item_ids', to_jsonb(v_ids));
  perform public.fn_audit('insert', 'fabric_movements', v_move.id::text, null,
                          jsonb_build_object('lines', jsonb_array_length(p_lines)));
  perform public.fn_remember('rpc_receive_customer_supplies', p_key, v_hash, v_result);
  return v_result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.rpc_post_monthly_salaries(p_month date, p_account uuid DEFAULT NULL::uuid, p_key text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_from      date := date_trunc('month', p_month)::date;
  v_to        date := (date_trunc('month', p_month) + interval '1 month - 1 day')::date;
  v_account   uuid := p_account;
  v_emp       record;
  v_due       record;
  v_rec       record;
  v_pay       jsonb;
  v_lines     jsonb;
  v_count     integer := 0;
  v_total     numeric := 0;
  v_skipped   integer := 0;
  v_failed    integer := 0;
  v_failures  jsonb := '[]'::jsonb;
  v_skips     jsonb := '[]'::jsonb;
  v_pay_amount numeric;
  v_left_lines numeric;
  v_take      numeric;
begin
  perform public.fn_require('worker.payment.create');

  if p_month is null then
    perform public.fn_raise('E_REQUIRED', 'pick a month');
  end if;
  if v_to > public.fn_today() then
    perform public.fn_raise('E_INVALID', 'this month has not finished yet');
  end if;

  if v_account is null then
    select id into v_account from public.financial_accounts
     where is_active and account_type = 'cash' order by created_at limit 1;
  end if;
  if v_account is null then
    perform public.fn_raise('E_NOT_FOUND', 'there is no cash account to pay from');
  end if;

  for v_emp in
    select id, full_name from public.employees
     where status = 'active'
     order by id
     for update
  loop
    select * into v_due from public.fn_period_due(v_emp.id, v_from, v_to);

    if v_due.due <= 0 then
      v_skipped := v_skipped + 1;
      v_skips := v_skips || jsonb_build_object(
        'employee', v_emp.full_name, 'reason', 'nothing due in this period');
      continue;
    end if;

    /* لا تدفع أكثر من المستحق الكلي: الدفعة اليدوية أو السلفة قد تكون غطّت
       جزءًا من الفترة دون أن تحمل period_from/period_to أو تخصيصًا. */
    v_pay_amount := public.fn_money(least(v_due.due, public.fn_worker_due(v_emp.id)));
    if v_pay_amount <= 0 then
      v_skipped := v_skipped + 1;
      v_skips := v_skips || jsonb_build_object(
        'employee', v_emp.full_name, 'reason', 'already covered by earlier payouts');
      continue;
    end if;

    /* للقطعة: وزّع المبلغ المدفوع على الإيصالات المفتوحة بالترتيب الزمني.
       لا تبنِ السطور على مستحق الفترة الكامل، لأن الدفعة قد تكون أقل منه. */
    v_lines := '[]'::jsonb;
    if v_due.pay_basis = 'piece' then
      v_left_lines := v_pay_amount;
      for v_rec in
        select wr.id,
               public.fn_money(wr.amount - public.fn_receipt_paid(wr.id)) as open_amount
          from public.work_receipts wr
          join public.work_assignments wa on wa.id = wr.assignment_id
         where wa.employee_id = v_emp.id
           and wr.receipt_date between v_from and v_to
           and wr.amount - public.fn_receipt_paid(wr.id) > 0
         order by wr.receipt_date, wr.id
         for update of wr
      loop
        exit when v_left_lines <= 0;
        v_take := public.fn_money(least(v_rec.open_amount, v_left_lines));
        if v_take > 0 then
          v_lines := v_lines || jsonb_build_object('receipt_id', v_rec.id, 'amount', v_take);
          v_left_lines := public.fn_money(v_left_lines - v_take);
        end if;
      end loop;
    end if;

    /* معاملة فرعية لكل موظف: فشل واحد لا يُسقط التشغيل كله. */
    begin
      v_pay := public.rpc_pay_worker(
        v_emp.id, v_pay_amount, v_account, v_to, v_lines,
        'راتب ' || to_char(v_from, 'YYYY-MM'), null);

      update public.worker_payments
         set period_from = v_from, period_to = v_to
       where id = (v_pay ->> 'id')::uuid;

      v_count := v_count + 1;
      v_total := public.fn_money(v_total + v_pay_amount);
    exception when others then
      v_failed := v_failed + 1;
      v_failures := v_failures || jsonb_build_object(
        'employee', v_emp.full_name, 'error', sqlerrm);
    end;
  end loop;

  perform public.fn_audit('post_salaries', 'worker_payments', to_char(v_from, 'YYYY-MM'), null,
                          jsonb_build_object('employees', v_count, 'total', v_total,
                                             'skipped', v_skipped, 'failed', v_failed));
  return jsonb_build_object(
    'month', to_char(v_from, 'YYYY-MM'),
    'employees', v_count,
    'skipped', v_skipped,
    'failed', v_failed,
    'failures', v_failures,
    'skips', v_skips,
    'total', public.fn_money(v_total)
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.rpc_record_payment(p_customer uuid, p_account uuid, p_amount numeric, p_date date DEFAULT CURRENT_DATE, p_receipt_no text DEFAULT NULL::text, p_notes text DEFAULT NULL::text, p_invoice uuid DEFAULT NULL::uuid, p_method text DEFAULT 'cash'::text, p_key text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_hash text := public.fn_request_hash(jsonb_build_object(
    'customer', p_customer, 'account', p_account, 'amount', p_amount,
    'date', p_date, 'receipt', p_receipt_no, 'notes', p_notes,
    'invoice', p_invoice, 'method', p_method
  ));
  v_prev jsonb;
  v_row public.customer_payments;
  v_invoice public.invoices;
  v_amount numeric(14,2) := public.fn_money(coalesce(p_amount, 0));
  v_due numeric(14,2);
  v_left numeric(14,2);
  v_take numeric(14,2);
  v_inv record;
begin
  perform public.fn_require('customer.payment.create');

  if p_customer is null or p_account is null then
    perform public.fn_raise('E_REQUIRED', 'pick a customer and receiving account');
  end if;
  perform 1 from public.customers where id = p_customer for update;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'customer not found');
  end if;

  v_prev := public.fn_replay('rpc_record_payment', p_key, v_hash);
  if v_prev is not null then return v_prev; end if;

  if v_amount <= 0 then
    perform public.fn_raise('E_INVALID', 'amount must be greater than zero');
  end if;
  if p_date is null or p_date > public.fn_today() then
    perform public.fn_raise('E_FUTURE_DATE', 'the date is required and cannot be in the future');
  end if;
  if coalesce(nullif(btrim(p_method), ''), 'cash') not in ('cash', 'cheque', 'bank_transfer') then
    perform public.fn_raise('E_INVALID', 'unknown payment method');
  end if;

  if p_invoice is not null then
    select * into v_invoice from public.invoices
     where id = p_invoice and customer_id = p_customer
     for update;
    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'invoice not found for this customer');
    end if;
    if v_invoice.status <> 'active' then
      perform public.fn_raise('E_ALREADY_VOID', 'that invoice is void');
    end if;

    select public.fn_money(v_invoice.subtotal
             - coalesce((select sum(pa.amount) from public.payment_allocations pa
                          join public.customer_payments cp on cp.id = pa.payment_id
                         where pa.invoice_id = p_invoice and cp.status = 'active'), 0)
             - coalesce((select sum(cn.amount) from public.credit_notes cn
                          where cn.invoice_id = p_invoice and cn.status = 'active'), 0))
      into v_due;
    if v_amount > v_due then
      perform public.fn_raise('E_OVERPAY', 'the payment exceeds the invoice balance (' || v_due || ')');
    end if;
  end if;

  insert into public.customer_payments
    (code, customer_id, account_id, amount, payment_date, method_code,
     reference_no, notes, idempotency_key, request_hash, created_by)
  values
    (public.fn_next_code('PAY'), p_customer, p_account, v_amount, p_date,
     coalesce(nullif(btrim(p_method), ''), 'cash'),
     nullif(btrim(coalesce(p_receipt_no, '')), ''),
     nullif(btrim(coalesce(p_notes, '')), ''),
     p_key, v_hash, auth.uid())
  returning * into v_row;

  insert into public.financial_transactions
    (account_id, transaction_date, direction, amount, description,
     method_code, reference_no, source_type, source_id, created_by)
  values
    (p_account, p_date, 'in', v_amount,
     'تحصيل من عميل: ' || v_row.code,
     v_row.method_code, v_row.reference_no, 'customer_payment', v_row.id, auth.uid());

  if p_invoice is not null then
    insert into public.payment_allocations(payment_id, invoice_id, amount)
    values (v_row.id, p_invoice, v_amount);
  else
    -- دفعة تحت الحساب تسدد أقدم الفواتير المفتوحة أولاً؛ وما يتبقى يظل
    -- رصيداً مقدماً غير مخصص يظهر في حساب العميل.
    v_left := v_amount;
    for v_inv in
      select i.id, i.subtotal
        from public.invoices i
       where i.customer_id = p_customer and i.status = 'active'
       order by i.invoice_date, i.created_at, i.id
       for update
    loop
      exit when v_left <= 0;
      select public.fn_money(v_inv.subtotal
               - coalesce((select sum(pa.amount) from public.payment_allocations pa
                            join public.customer_payments cp on cp.id = pa.payment_id
                           where pa.invoice_id = v_inv.id and cp.status = 'active'), 0)
               - coalesce((select sum(cn.amount) from public.credit_notes cn
                            where cn.invoice_id = v_inv.id and cn.status = 'active'), 0))
        into v_due;
      v_take := least(v_left, greatest(coalesce(v_due, 0), 0));
      if v_take > 0 then
        insert into public.payment_allocations(payment_id, invoice_id, amount)
        values (v_row.id, v_inv.id, v_take);
        v_left := public.fn_money(v_left - v_take);
      end if;
    end loop;
  end if;

  perform public.fn_audit('insert', 'customer_payments', v_row.id::text, null, to_jsonb(v_row));
  v_prev := to_jsonb(v_row);
  perform public.fn_remember('rpc_record_payment', p_key, v_hash, v_prev);
  return v_prev;
end;
$function$;

CREATE OR REPLACE FUNCTION public.rpc_create_invoice(p_customer uuid, p_amount numeric, p_description text DEFAULT NULL::text, p_date date DEFAULT NULL::date, p_orders uuid[] DEFAULT '{}'::uuid[], p_key text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_hash   text := public.fn_request_hash(jsonb_build_object(
                    'customer', p_customer, 'amount', p_amount,
                    'description', p_description, 'date', p_date,
                    'orders', to_jsonb(p_orders)));
  v_prev   jsonb;
  v_row    public.invoices;
  v_amt    numeric := public.fn_money(coalesce(p_amount, 0));
  v_date   date := coalesce(p_date, public.fn_today());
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
  if v_date > public.fn_today() then
    perform public.fn_raise('E_FUTURE_DATE', 'the invoice date cannot be in the future');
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
$function$;

CREATE OR REPLACE FUNCTION public.rpc_create_credit_note(p_customer uuid, p_amount numeric, p_reason text, p_invoice uuid DEFAULT NULL::uuid, p_date date DEFAULT NULL::date, p_key text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_hash   text := public.fn_request_hash(jsonb_build_object(
                    'customer', p_customer, 'amount', p_amount,
                    'reason', p_reason, 'invoice', p_invoice, 'date', p_date));
  v_prev   jsonb;
  v_row    public.credit_notes;
  v_amt    numeric := public.fn_money(coalesce(p_amount, 0));
  v_date   date := coalesce(p_date, public.fn_today());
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
  if v_date > public.fn_today() then
    perform public.fn_raise('E_FUTURE_DATE', 'the date cannot be in the future');
  end if;
  if not exists (select 1 from public.customers where id = p_customer) then
    perform public.fn_raise('E_NOT_FOUND', 'customer not found');
  end if;

  if p_invoice is not null then
    -- Lock the invoice before comparing the credit with what is still owed.
    -- Two credit notes raised at the same moment both read the full amount due,
    -- both pass the check below, and the invoice is credited twice over.
    -- Measured without the lock: 8 parallel credits of 100 left an invoice that
    -- owed 100 credited at 300.
    select * into v_inv from public.invoices where id = p_invoice for update;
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
$function$;

CREATE OR REPLACE FUNCTION public.rpc_receive_customer_fabric(p_customer uuid, p_date date, p_lines jsonb, p_notes text DEFAULT NULL::text, p_key text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_hash  text := public.fn_request_hash(jsonb_build_object(
                    'customer', p_customer, 'date', p_date, 'lines', p_lines));
  v_move  public.fabric_movements;
  v_wh    uuid := public.fn_warehouse_for('customer_fabric');
  v_line  jsonb;
  v_item  public.items;
  v_qty   numeric;
  v_unit  text;
  v_type  text;
  v_ids   uuid[] := '{}';
  v_prev  jsonb;
  v_seen  jsonb := '{}'::jsonb;
  v_result jsonb;
begin
  perform public.fn_require('production.fabric.receive');

  if p_customer is null then
    perform public.fn_raise('E_REQUIRED', 'pick a customer');
  end if;
  if p_date is null or p_date > public.fn_today() then
    perform public.fn_raise('E_FUTURE_DATE', 'the date is required and cannot be in the future');
  end if;
  if jsonb_array_length(coalesce(p_lines, '[]'::jsonb)) = 0 then
    perform public.fn_raise('E_REQUIRED', 'add at least one line');
  end if;

  if p_key is not null and p_key <> '' then
    perform pg_advisory_xact_lock(hashtext('rpc_receive_customer_fabric'), hashtext(p_key));
  end if;
  v_prev := public.fn_replay('rpc_receive_customer_fabric', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  insert into public.fabric_movements
    (movement_type, customer_id, movement_date, notes, idempotency_key, request_hash, created_by)
  values
    ('receipt', p_customer, p_date, nullif(btrim(coalesce(p_notes, '')), ''),
     p_key, v_hash, auth.uid())
  returning * into v_move;

  for v_line in select * from jsonb_array_elements(p_lines)
  loop
    v_qty := coalesce((v_line ->> 'quantity')::numeric,
                      (v_line ->> 'meters')::numeric, 0);
    if v_qty <= 0 then
      perform public.fn_raise('E_INVALID', 'quantity must be greater than zero');
    end if;

    if nullif(v_line ->> 'item_id', '') is not null then
      select * into v_item from public.items where id = (v_line ->> 'item_id')::uuid;
      if not found then
        perform public.fn_raise('E_NOT_FOUND', 'item not found');
      end if;
      v_unit := v_item.base_unit;
    else
      v_type := nullif(btrim(coalesce(v_line ->> 'fabric_type', '')), '');
      v_item := public.fn_fabric_item(
        coalesce(nullif(btrim(coalesce(v_line ->> 'color', '')), ''),
                 v_line ->> 'name'),
        v_type,
        coalesce(nullif(btrim(coalesce(v_line ->> 'unit', '')), ''), 'متر'));
      v_unit := v_item.base_unit;
    end if;

    if v_seen ? v_item.id::text then
      update public.fabric_movement_lines
         set meters = meters + v_qty
       where movement_id = v_move.id and item_id = v_item.id;
      update public.inventory_transactions
         set quantity = quantity + v_qty
       where source_id = v_move.id and item_id = v_item.id
         and ownership = 'customer';
      continue;
    end if;
    v_seen := v_seen || jsonb_build_object(v_item.id::text, true);

    insert into public.inventory_transactions
      (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
       ownership, customer_id, production_order_id, source_type, source_id,
       idempotency_key, created_by)
    values
      (p_date, 'receipt', 'in', v_item.id, v_wh, v_qty, v_unit,
       'customer', p_customer, null, 'customer_receipt', v_move.id,
       case when p_key is null or p_key = '' then null else p_key || ':' || v_item.id end,
       auth.uid());

    insert into public.fabric_movement_lines (movement_id, item_id, meters, color)
    values (v_move.id, v_item.id, v_qty, v_item.name);

    v_ids := array_append(v_ids, v_item.id);
  end loop;

  v_result := jsonb_build_object('id', v_move.id, 'item_ids', to_jsonb(v_ids));
  perform public.fn_audit('insert', 'fabric_movements', v_move.id::text, null,
                          jsonb_build_object('lines', jsonb_array_length(p_lines)));
  perform public.fn_remember('rpc_receive_customer_fabric', p_key, v_hash, v_result);
  return v_result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.rpc_mark_attendance(p_employee uuid, p_date date, p_days numeric DEFAULT 1, p_notes text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_row public.employee_attendance;
begin
  perform public.fn_require('worker.payroll.manage');

  if coalesce(p_days, 0) <= 0 or coalesce(p_days, 0) > 1 then
    perform public.fn_raise('E_INVALID', 'days must be between 0 and 1');
  end if;
  if p_date > public.fn_today() then
    perform public.fn_raise('E_FUTURE_DATE', 'cannot record attendance in the future');
  end if;

  insert into public.employee_attendance
    (employee_id, work_date, days, notes, created_by)
  values
    (p_employee, p_date, p_days, nullif(btrim(coalesce(p_notes, '')), ''), auth.uid())
  on conflict (employee_id, work_date) do update
    set days = excluded.days, notes = excluded.notes
  returning * into v_row;

  return to_jsonb(v_row);
end;
$function$;

CREATE OR REPLACE FUNCTION public.rpc_create_delivery_invoice(p_customer uuid, p_deliveries uuid[], p_date date DEFAULT CURRENT_DATE, p_description text DEFAULT NULL::text, p_key text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_hash text := public.fn_request_hash(jsonb_build_object(
    'customer', p_customer, 'deliveries', to_jsonb(p_deliveries),
    'date', p_date, 'description', p_description
  ));
  v_prev jsonb;
  v_invoice public.invoices;
  v_total numeric(14,2);
  v_remaining numeric(14,2);
  v_pay record;
  v_free numeric(14,2);
  v_take numeric(14,2);
  v_order_count integer;
  v_first_order uuid;
  v_result jsonb;
begin
  perform public.fn_require('customer.invoice.create');

  if p_customer is null then
    perform public.fn_raise('E_REQUIRED', 'pick a customer');
  end if;
  if coalesce(array_length(p_deliveries, 1), 0) = 0 then
    perform public.fn_raise('E_REQUIRED', 'pick at least one delivery');
  end if;
  if (select count(*) from unnest(p_deliveries) x) <>
     (select count(distinct x) from unnest(p_deliveries) x) then
    perform public.fn_raise('E_DUPLICATE', 'a delivery can be selected only once');
  end if;
  if p_date is null or p_date > public.fn_today() then
    perform public.fn_raise('E_FUTURE_DATE', 'the invoice date is required and cannot be in the future');
  end if;

  perform 1 from public.customers where id = p_customer for update;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'customer not found');
  end if;

  v_prev := public.fn_replay('rpc_create_delivery_invoice', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  -- Lock parent orders first, in a stable order, then the delivery documents.
  perform 1
    from public.production_orders po
   where po.id in (select d.order_id from public.deliveries d where d.id = any(p_deliveries))
   order by po.id
   for update;

  perform 1 from public.deliveries d
   where d.id = any(p_deliveries)
   order by d.id
   for update;

  if (select count(*) from public.deliveries d
       join public.production_orders po on po.id = d.order_id
      where d.id = any(p_deliveries) and po.customer_id = p_customer)
     <> cardinality(p_deliveries) then
    perform public.fn_raise('E_INVALID', 'one or more deliveries do not belong to this customer');
  end if;

  select public.fn_money(sum((dl.quantity - coalesce(billed.quantity, 0)) * d.unit_price))
    into v_total
    from public.deliveries d
    join public.delivery_lines dl on dl.delivery_id = d.id
    left join lateral (
      select sum(idl.quantity)::integer as quantity
        from public.invoice_delivery_lines idl
        join public.invoices i on i.id = idl.invoice_id and i.status = 'active'
       where idl.delivery_line_id = dl.id
    ) billed on true
   where d.id = any(p_deliveries)
     and dl.quantity > coalesce(billed.quantity, 0);

  if coalesce(v_total, 0) <= 0 then
    perform public.fn_raise('E_NO_UNINVOICED_DELIVERY',
      'the selected deliveries have no unbilled quantity');
  end if;

  select count(distinct d.order_id), (array_agg(distinct d.order_id order by d.order_id))[1]
    into v_order_count, v_first_order
    from public.deliveries d where d.id = any(p_deliveries);

  insert into public.invoices
    (code, customer_id, order_id, invoice_date, subtotal, notes,
     idempotency_key, request_hash, created_by)
  values
    (public.fn_next_code('INV'), p_customer,
     case when v_order_count = 1 then v_first_order else null end,
     p_date, v_total, nullif(btrim(coalesce(p_description, '')), ''),
     p_key, v_hash, auth.uid())
  returning * into v_invoice;

  insert into public.invoice_delivery_lines
    (invoice_id, delivery_line_id, quantity, unit_price)
  select v_invoice.id, dl.id,
         dl.quantity - coalesce(billed.quantity, 0),
         d.unit_price
    from public.deliveries d
    join public.delivery_lines dl on dl.delivery_id = d.id
    left join lateral (
      select sum(idl.quantity)::integer as quantity
        from public.invoice_delivery_lines idl
        join public.invoices i on i.id = idl.invoice_id and i.status = 'active'
       where idl.delivery_line_id = dl.id
    ) billed on true
   where d.id = any(p_deliveries)
     and dl.quantity > coalesce(billed.quantity, 0);

  insert into public.invoice_lines (invoice_id, description, quantity, unit_price)
  select v_invoice.id,
         'إذن تسليم ' || d.code || ' — ' || po.code,
         sum(idl.quantity),
         d.unit_price
    from public.invoice_delivery_lines idl
    join public.delivery_lines dl on dl.id = idl.delivery_line_id
    join public.deliveries d on d.id = dl.delivery_id
    join public.production_orders po on po.id = d.order_id
   where idl.invoice_id = v_invoice.id
   group by d.id, d.code, po.code, d.unit_price
   order by d.code;

  -- Apply earlier customer advances automatically, oldest receipt first.
  v_remaining := v_total;
  for v_pay in
    select p.id, p.amount
      from public.customer_payments p
     where p.customer_id = p_customer and p.status = 'active'
     order by p.payment_date, p.created_at, p.id
     for update
  loop
    exit when v_remaining <= 0;
    select public.fn_money(v_pay.amount - coalesce(sum(a.amount), 0))
      into v_free
      from public.payment_allocations a
     where a.payment_id = v_pay.id;
    v_free := coalesce(v_free, public.fn_money(v_pay.amount));
    v_take := least(v_free, v_remaining);
    if v_take > 0 then
      insert into public.payment_allocations(payment_id, invoice_id, amount)
      values (v_pay.id, v_invoice.id, v_take);
      v_remaining := public.fn_money(v_remaining - v_take);
    end if;
  end loop;

  perform public.fn_audit('insert', 'invoices', v_invoice.id::text, null,
    to_jsonb(v_invoice) || jsonb_build_object('delivery_total', v_total,
      'advance_applied', v_total - v_remaining));
  v_result := to_jsonb(v_invoice) || jsonb_build_object(
    'delivery_total', v_total,
    'advance_applied', v_total - v_remaining,
    'remaining_amount', v_remaining
  );
  perform public.fn_remember('rpc_create_delivery_invoice', p_key, v_hash, v_result);
  return v_result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.rpc_pay_worker(p_employee uuid, p_amount numeric, p_account uuid, p_date date DEFAULT NULL::date, p_receipts jsonb DEFAULT '[]'::jsonb, p_notes text DEFAULT NULL::text, p_key text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_hash    text := public.fn_request_hash(jsonb_build_object(
                     'employee', p_employee, 'amount', p_amount, 'account', p_account,
                     'date', coalesce(p_date, public.fn_today()), 'notes', p_notes,
                     'receipts', coalesce(p_receipts, '[]'::jsonb)));
  v_prev    jsonb;
  v_row     public.worker_payments;
  v_employee public.employees;
  v_line    jsonb;
  v_amount  numeric := public.fn_money(coalesce(p_amount, 0));
  v_alloc   numeric := 0;
  v_left    numeric;
  v_open    numeric;
  v_due     numeric;
begin
  perform public.fn_require('worker.payment.create');

  select * into v_employee from public.employees
   where id = p_employee for update;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'worker not found');
  end if;

  v_prev := public.fn_replay('rpc_pay_worker', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if p_account is null then
    perform public.fn_raise('E_REQUIRED', 'pick the paying account');
  end if;
  if coalesce(p_date, public.fn_today()) > public.fn_today() then
    perform public.fn_raise('E_FUTURE_DATE', 'the payment date cannot be in the future');
  end if;
  if jsonb_typeof(coalesce(p_receipts, '[]'::jsonb)) <> 'array' then
    perform public.fn_raise('E_INVALID', 'receipt allocations must be an array');
  end if;
  if v_amount <= 0 then
    perform public.fn_raise('E_INVALID', 'the payment must be more than zero');
  end if;

  /* Never pay more than is owed. The balance comes from the pay basis, not from
     receipts alone: a salaried worker has no receipts and was therefore always
     refused. */
  v_due := public.fn_worker_due(p_employee);

  if v_amount > v_due + 0.005 then
    perform public.fn_raise('E_OVERPAY',
      'the payment is more than what this worker is owed (' || v_due || ')');
  end if;

  perform public.fn_assert_funds(p_account, -v_amount);

  insert into public.worker_payments
    (code, employee_id, account_id, amount, payment_date, notes, created_by,
     idempotency_key, request_hash)
  values
    (public.fn_next_code('PAY'), p_employee, p_account, v_amount,
     coalesce(p_date, public.fn_today()), nullif(btrim(coalesce(p_notes, '')), ''),
     auth.uid(), p_key, v_hash)
  returning * into v_row;

  for v_line in select * from jsonb_array_elements(coalesce(p_receipts, '[]'::jsonb))
  loop
    v_left := public.fn_money(coalesce((v_line ->> 'amount')::numeric, 0));
    if v_left <= 0 then
      continue;
    end if;

    /* The line cannot settle more than the receipt still owes, and the sum of
       lines cannot settle more than the payment itself. Both are asserted
       instead of clamped, so a wrong caller is told rather than silently
       trimmed. */
    perform 1
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
     where wr.id = (v_line ->> 'receipt_id')::uuid
       and wa.employee_id = p_employee
     for update of wr;
    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'receipt does not belong to this worker');
    end if;

    select wr.amount - public.fn_receipt_paid(wr.id) into v_open
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
     where wr.id = (v_line ->> 'receipt_id')::uuid
       and wa.employee_id = p_employee;

    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'receipt does not belong to this worker');
    end if;
    if v_left > v_open + 0.005 then
      perform public.fn_raise('E_INVALID', 'the line settles more than the receipt still owes');
    end if;
    if v_alloc + v_left > v_amount + 0.005 then
      perform public.fn_raise('E_INVALID', 'the lines settle more than the payment');
    end if;

    insert into public.worker_payment_allocations (payment_id, receipt_id, amount)
    values (v_row.id, (v_line ->> 'receipt_id')::uuid, v_left);

    v_alloc := v_alloc + v_left;
  end loop;

  insert into public.financial_transactions
    (account_id, transaction_date, direction, amount, description,
     source_type, source_id, created_by, idempotency_key)
  values
    (p_account, coalesce(p_date, public.fn_today()), 'out', v_amount,
     'دفعة لـ ' || (select full_name from public.employees where id = p_employee),
     'worker_payment', v_row.id, auth.uid(), p_key);

  perform public.fn_audit('pay_worker', 'worker_payments', v_row.id::text, null,
                          to_jsonb(v_row) || jsonb_build_object('allocated', v_alloc));
  perform public.fn_remember('rpc_pay_worker', p_key, v_hash,
                             jsonb_build_object('id', v_row.id, 'amount', v_amount,
                                                'allocated', v_alloc));
  return jsonb_build_object('id', v_row.id, 'code', v_row.code,
                            'amount', v_amount, 'allocated', v_alloc);
end;
$function$;

CREATE OR REPLACE FUNCTION public.rpc_create_return_credit_note(p_return uuid, p_lines jsonb, p_reason text, p_date date DEFAULT CURRENT_DATE, p_key text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_customer uuid;
  v_order uuid;
  v_return public.customer_returns;
  v_line record;
  v_return_line public.customer_return_lines;
  v_unit_price numeric(14,2);
  v_credited integer;
  v_total numeric(14,2) := 0;
  v_note public.credit_notes;
  v_hash text := public.fn_request_hash(jsonb_build_object(
    'return', p_return, 'lines', p_lines, 'reason', p_reason, 'date', p_date
  ));
  v_prev jsonb;
  v_result jsonb;
begin
  perform public.fn_require('customer.creditnote.create');

  if p_return is null then
    perform public.fn_raise('E_REQUIRED', 'select a customer return');
  end if;
  if nullif(btrim(p_key), '') is null then
    perform public.fn_raise('E_REQUIRED', 'an idempotency key is required');
  end if;
  if coalesce(jsonb_typeof(p_lines), '') <> 'array'
     or jsonb_array_length(coalesce(p_lines, '[]'::jsonb)) = 0 then
    perform public.fn_raise('E_REQUIRED', 'select at least one returned line');
  end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'a credit note reason of at least 3 characters is required');
  end if;
  if p_date is null or p_date > public.fn_today() then
    perform public.fn_raise('E_FUTURE_DATE', 'the credit note date is required and cannot be in the future');
  end if;

  if exists (
    select 1
      from jsonb_to_recordset(p_lines) as x(return_line_id uuid, quantity integer)
     where return_line_id is null or coalesce(quantity, 0) <= 0
  ) then
    perform public.fn_raise('E_INVALID', 'each credit line needs a return line and positive quantity');
  end if;
  if (select count(*) from jsonb_to_recordset(p_lines) as x(return_line_id uuid, quantity integer))
     <> (select count(distinct return_line_id) from jsonb_to_recordset(p_lines) as x(return_line_id uuid, quantity integer)) then
    perform public.fn_raise('E_DUPLICATE', 'a return line can appear only once in a credit note');
  end if;

  select cr.order_id, po.customer_id
    into v_order, v_customer
    from public.customer_returns cr
    join public.production_orders po on po.id = cr.order_id
   where cr.id = p_return;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'customer return not found');
  end if;

  -- Serialize return and credit-note operations on the order first, then lock its customer.
  -- This matches rpc_create_customer_return and avoids order/customer lock inversion.
  perform 1 from public.production_orders where id = v_order for update;
  perform 1 from public.customers where id = v_customer for update;
  select * into v_return from public.customer_returns where id = p_return for update;

  v_prev := public.fn_replay('rpc_create_return_credit_note', p_key, v_hash);
  if v_prev is not null then return v_prev; end if;

  if v_return.status <> 'active' then
    perform public.fn_raise('E_ALREADY_VOID', 'a voided return cannot be credited');
  end if;

  select d.unit_price
    into v_unit_price
    from public.deliveries d
   where d.id = v_return.delivery_id;
  if not found or v_unit_price is null then
    perform public.fn_raise('E_INVALID', 'the original delivery price is unavailable');
  end if;

  for v_line in
    select * from jsonb_to_recordset(p_lines)
      as x(return_line_id uuid, quantity integer)
  loop
    select * into v_return_line
      from public.customer_return_lines
     where id = v_line.return_line_id
       and return_id = p_return
     for update;
    if not found then
      perform public.fn_raise('E_INVALID', 'a selected line does not belong to this return');
    end if;
    if v_return_line.disposition = 'rework' then
      perform public.fn_raise('E_RETURN_REWORK_NOT_CREDITABLE',
        'pieces returned for repair cannot be credited to the customer');
    end if;

    select coalesce(sum(crcl.quantity), 0)::integer
      into v_credited
      from public.customer_return_credit_lines crcl
      join public.credit_notes cn on cn.id = crcl.credit_note_id and cn.status = 'active'
     where crcl.return_line_id = v_return_line.id;

    if v_line.quantity > v_return_line.quantity - v_credited then
      perform public.fn_raise('E_RETURN_ALREADY_CREDITED',
        'credit quantity exceeds the uncredited quantity on this return line');
    end if;

    v_total := v_total + (v_line.quantity * v_unit_price);
  end loop;

  v_total := public.fn_money(v_total);
  if v_total <= 0 then
    perform public.fn_raise('E_INVALID', 'the credit note total must be greater than zero');
  end if;

  insert into public.credit_notes
    (code, customer_id, invoice_id, amount, note_date, reason,
     idempotency_key, created_by)
  values
    (public.fn_next_code('CN'), v_customer, null, v_total, p_date,
     'مرتجع ' || v_return.code || ' — ' || btrim(p_reason),
     p_key, auth.uid())
  returning * into v_note;

  insert into public.customer_return_credit_lines
    (credit_note_id, return_line_id, quantity, unit_price)
  select v_note.id, x.return_line_id, x.quantity, v_unit_price
    from jsonb_to_recordset(p_lines) as x(return_line_id uuid, quantity integer);

  perform public.fn_audit('insert', 'credit_notes', v_note.id::text, null,
    to_jsonb(v_note) || jsonb_build_object('return_id', p_return, 'return_lines', p_lines));
  v_result := to_jsonb(v_note) || jsonb_build_object(
    'return_id', p_return, 'credited_quantity',
    (select sum(x.quantity)::integer from jsonb_to_recordset(p_lines) as x(return_line_id uuid, quantity integer)),
    'unit_price', v_unit_price, 'amount', v_total
  );
  perform public.fn_remember('rpc_create_return_credit_note', p_key, v_hash, v_result);
  return v_result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.rpc_return_customer_fabric(p_customer uuid, p_date date, p_lines jsonb, p_notes text DEFAULT NULL::text, p_key text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_hash      text := public.fn_request_hash(jsonb_build_object(
                      'customer', p_customer, 'date', p_date, 'lines', p_lines));
  v_prev      jsonb;
  v_move      public.fabric_movements;
  v_line      jsonb;
  v_item      public.items;
  v_qty       numeric;
  v_avail     numeric;
  v_remaining numeric;
  v_take      numeric;
  v_count     integer := 0;
  v_line_no   integer := 0;
  v_wh_no     integer;
  v_wh        uuid;
  v_item_id   uuid;
  v_type      text;
  v_result    jsonb;
begin
  perform public.fn_require('inventory.return');

  if p_customer is null then
    perform public.fn_raise('E_REQUIRED', 'pick a customer');
  end if;
  if p_date is null or p_date > public.fn_today() then
    perform public.fn_raise('E_FUTURE_DATE', 'the date is required and cannot be in the future');
  end if;
  if jsonb_array_length(coalesce(p_lines, '[]'::jsonb)) = 0 then
    perform public.fn_raise('E_REQUIRED', 'add at least one line');
  end if;

  if p_key is not null and p_key <> '' then
    perform pg_advisory_xact_lock(hashtext('rpc_return_customer_fabric'), hashtext(p_key));
  end if;
  v_prev := public.fn_replay('rpc_return_customer_fabric', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  insert into public.fabric_movements
    (movement_type, customer_id, movement_date, notes, idempotency_key, request_hash, created_by)
  values
    ('return', p_customer, p_date, nullif(btrim(coalesce(p_notes, '')), ''),
     p_key, v_hash, auth.uid())
  returning * into v_move;

  for v_line in select * from jsonb_array_elements(p_lines)
  loop
    v_line_no := v_line_no + 1;
    v_qty := coalesce((v_line ->> 'quantity')::numeric,
                      (v_line ->> 'meters')::numeric, 0);
    if v_qty <= 0 then
      perform public.fn_raise('E_INVALID', 'quantity must be greater than zero');
    end if;

    if nullif(v_line ->> 'item_id', '') is null then
      v_type := nullif(btrim(coalesce(v_line ->> 'fabric_type', '')), '');
      select id into v_item_id from public.items
       where lower(btrim(name)) = lower(btrim(coalesce(v_line ->> 'color', '')))
         and (
              (v_type is null and nullif(btrim(fabric_type), '') is null)
           or (v_type is not null and lower(btrim(fabric_type)) = lower(v_type))
         )
       limit 1;
      if v_item_id is null then
        perform public.fn_raise('E_NOT_FOUND',
          'the customer has no fabric in ' || coalesce(v_line ->> 'color', ''));
      end if;
      v_line := v_line || jsonb_build_object('item_id', v_item_id);
    end if;

    select * into v_item from public.items where id = (v_line ->> 'item_id')::uuid;
    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'item not found');
    end if;

    perform public.fn_lock_stock(v_item.id, 'customer', p_customer);

    v_remaining := v_qty;
    v_wh_no := 0;

    for v_wh in
      select w.id
        from public.warehouses w
       where w.is_active and w.kind = 'customer_fabric'
       order by w.created_at, w.id
    loop
      select coalesce(sum(case when t.direction = 'in' then t.quantity else -t.quantity end), 0)
        into v_avail
        from public.inventory_transactions t
       where t.item_id = v_item.id
         and t.warehouse_id = v_wh
         and t.ownership = 'customer'
         and t.customer_id = p_customer;

      v_take := least(v_remaining, greatest(coalesce(v_avail, 0), 0));
      if v_take > 1e-9 then
        v_wh_no := v_wh_no + 1;
        insert into public.inventory_transactions
          (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
           ownership, customer_id, source_type, source_id, idempotency_key, created_by)
        values
          (p_date, 'return', 'out', v_item.id, v_wh, v_take, v_item.base_unit,
           'customer', p_customer, 'customer_return', v_move.id,
           case when p_key is null or p_key = '' then null
                else p_key || ':l' || v_line_no || ':w' || v_wh_no end,
           auth.uid());
        v_remaining := v_remaining - v_take;
      end if;
      exit when v_remaining <= 1e-9;
    end loop;

    if v_remaining > 1e-9 then
      perform public.fn_raise('E_INSUFFICIENT_STOCK',
        'the customer does not have that much ' || v_item.name);
    end if;

    insert into public.fabric_movement_lines (movement_id, item_id, meters, color)
    values (v_move.id, v_item.id, v_qty, v_item.name);

    v_count := v_count + 1;
  end loop;

  v_result := jsonb_build_object('id', v_move.id, 'lines', v_count);
  perform public.fn_audit('return', 'fabric_movements', v_move.id::text, null,
                          jsonb_build_object('lines', v_count));
  perform public.fn_remember('rpc_return_customer_fabric', p_key, v_hash, v_result);
  return v_result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.rpc_create_purchase_return(p_purchase uuid, p_date date, p_lines jsonb, p_reason text, p_refund_account uuid DEFAULT NULL::uuid, p_refund_amount numeric DEFAULT 0, p_key text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_hash text := public.fn_request_hash(jsonb_build_object(
                   'purchase', p_purchase, 'date', p_date, 'lines', p_lines,
                   'reason', p_reason, 'refund_account', p_refund_account,
                   'refund_amount', p_refund_amount));
  v_prev jsonb;
  v_purchase public.purchases;
  v_ret public.purchase_returns;
  v_line jsonb;
  v_pl public.purchase_lines;
  v_item public.items;
  v_qty numeric;
  v_returned numeric;
  v_remaining numeric;
  v_total numeric := 0;
  v_refund numeric;
  v_line_no integer := 0;
  v_wh_no integer;
  v_wh uuid;
  v_avail numeric;
  v_take numeric;
  v_left numeric;
begin
  perform public.fn_require('inventory.return');

  if p_date is null or p_date > public.fn_today() then
    perform public.fn_raise('E_FUTURE_DATE', 'the date is required and cannot be in the future');
  end if;
  if jsonb_array_length(coalesce(p_lines, '[]'::jsonb)) = 0 then
    perform public.fn_raise('E_REQUIRED', 'add at least one line');
  end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'write a reason of at least 3 characters');
  end if;

  if p_key is not null and p_key <> '' then
    perform pg_advisory_xact_lock(hashtext('rpc_create_purchase_return'), hashtext(p_key));
  end if;
  v_prev := public.fn_replay('rpc_create_purchase_return', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  /* قفل الفاتورة نفسها: مرتجعان مختلفان في نفس اللحظة لا يتجاوزان الكمية. */
  select * into v_purchase from public.purchases where id = p_purchase for update;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'purchase not found');
  end if;
  if v_purchase.status <> 'active' then
    perform public.fn_raise('E_INVALID', 'cannot return against a void purchase');
  end if;

  insert into public.purchase_returns
    (code, purchase_id, supplier_id, return_date, reason, idempotency_key, request_hash, created_by)
  values
    (public.fn_next_code('PRT'), p_purchase, v_purchase.supplier_id, p_date,
     btrim(p_reason), p_key, v_hash, auth.uid())
  returning * into v_ret;

  for v_line in select * from jsonb_array_elements(p_lines)
  loop
    v_line_no := v_line_no + 1;
    if nullif(v_line ->> 'purchase_line_id', '') is null then
      perform public.fn_raise('E_REQUIRED', 'pick a purchase line on every row');
    end if;
    v_qty := coalesce((v_line ->> 'quantity')::numeric, 0);
    if v_qty <= 0 then
      perform public.fn_raise('E_INVALID', 'quantity must be greater than zero');
    end if;

    select * into v_pl
      from public.purchase_lines
     where id = (v_line ->> 'purchase_line_id')::uuid
       and purchase_id = p_purchase;
    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'purchase line not found in this invoice');
    end if;

    select * into v_item from public.items where id = v_pl.item_id;
    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'item not found');
    end if;

    select coalesce(sum(prl.quantity), 0) into v_returned
      from public.purchase_return_lines prl
      join public.purchase_returns pr on pr.id = prl.return_id
     where prl.purchase_line_id = v_pl.id and pr.status = 'active';

    v_remaining := v_pl.quantity - v_returned;
    if v_qty > v_remaining + 0.0001 then
      perform public.fn_raise('E_INVALID',
        'return quantity exceeds the remaining quantity of ' || v_item.name);
    end if;

    v_total := v_total + (v_qty * v_pl.unit_cost);

    perform public.fn_lock_stock(v_pl.item_id, 'factory', null);
    v_left := v_qty;
    v_wh_no := 0;
    for v_wh in
      select w.id
        from public.warehouses w
       where w.is_active and w.kind in ('factory_consumables', 'finished_goods')
       order by w.created_at, w.id
    loop
      select coalesce(sum(case when t.direction = 'in' then t.quantity else -t.quantity end), 0)
        into v_avail
        from public.inventory_transactions t
       where t.item_id = v_pl.item_id
         and t.warehouse_id = v_wh
         and t.ownership = 'factory'
         and t.customer_id is null;

      v_take := least(v_left, greatest(coalesce(v_avail, 0), 0));
      if v_take > 0.000000001 then
        v_wh_no := v_wh_no + 1;
        insert into public.inventory_transactions
          (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
           unit_cost, ownership, source_type, source_id, notes, idempotency_key, created_by)
        values
          (p_date, 'return', 'out', v_pl.item_id, v_wh, v_take, v_pl.unit,
           v_pl.unit_cost, 'factory', 'purchase_return', v_ret.id,
           btrim(p_reason),
           case when p_key is null or p_key = '' then null
                else p_key || ':l' || v_line_no || ':w' || v_wh_no end,
           auth.uid());
        v_left := v_left - v_take;
      end if;
      exit when v_left <= 0.000000001;
    end loop;

    if v_left > 0.000000001 then
      perform public.fn_raise('E_INSUFFICIENT_STOCK',
        'requested quantity of ' || v_item.name || ' is more than the balance');
    end if;

    insert into public.purchase_return_lines
      (return_id, purchase_line_id, item_id, quantity, unit, unit_cost)
    values
      (v_ret.id, v_pl.id, v_pl.item_id, v_qty, v_pl.unit, v_pl.unit_cost);
  end loop;

  v_total := public.fn_money(v_total);
  v_refund := public.fn_money(coalesce(p_refund_amount, 0));
  if v_refund < 0 then
    perform public.fn_raise('E_INVALID', 'refund amount cannot be negative');
  end if;
  if v_refund > v_total then
    perform public.fn_raise('E_INVALID', 'refund amount cannot exceed the return total');
  end if;
  if v_refund > 0 and p_refund_account is null then
    perform public.fn_raise('E_REQUIRED', 'pick the account that received the refund');
  end if;

  update public.purchase_returns
     set total = v_total,
         refund_account_id = p_refund_account,
         refunded_amount = v_refund
   where id = v_ret.id
   returning * into v_ret;

  if v_refund > 0 then
    insert into public.financial_transactions
      (account_id, transaction_date, direction, amount, description,
       source_type, source_id, created_by)
    values
      (p_refund_account, p_date, 'in', v_refund,
       'مرتجع مشتريات ' || v_ret.code,
       'purchase_return', v_ret.id, auth.uid());
  end if;

  perform public.fn_audit('insert', 'purchase_returns', v_ret.id::text, null, to_jsonb(v_ret));
  perform public.fn_remember('rpc_create_purchase_return', p_key, v_hash,
    to_jsonb(v_ret) || jsonb_build_object('lines', v_line_no));
  return to_jsonb(v_ret) || jsonb_build_object('lines', v_line_no);
end;
$function$;

CREATE OR REPLACE FUNCTION public.rpc_adjust_stock(p_date date, p_kind text, p_lines jsonb, p_reason text, p_key text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_hash text := public.fn_request_hash(jsonb_build_object(
                   'date', p_date, 'kind', p_kind, 'lines', p_lines, 'reason', p_reason));
  v_prev jsonb;
  v_adj public.stock_adjustments;
  v_line jsonb;
  v_item public.items;
  v_wh public.warehouses;
  v_qty numeric;
  v_cost numeric;
  v_avail numeric;
  v_line_no integer := 0;
  v_txn_type text;
  v_source_type text;
begin
  perform public.fn_require('inventory.adjust');

  if p_kind not in ('opening', 'adjustment') then
    perform public.fn_raise('E_INVALID', 'kind must be opening or adjustment');
  end if;
  if p_date is null or p_date > public.fn_today() then
    perform public.fn_raise('E_FUTURE_DATE', 'the date is required and cannot be in the future');
  end if;
  if jsonb_array_length(coalesce(p_lines, '[]'::jsonb)) = 0 then
    perform public.fn_raise('E_REQUIRED', 'add at least one line');
  end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform public.fn_raise('E_REQUIRED', 'write a reason of at least 3 characters');
  end if;

  if p_key is not null and p_key <> '' then
    perform pg_advisory_xact_lock(hashtext('rpc_adjust_stock'), hashtext(p_key));
  end if;
  v_prev := public.fn_replay('rpc_adjust_stock', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  insert into public.stock_adjustments
    (code, adjustment_date, kind, reason, idempotency_key, request_hash, created_by)
  values
    (public.fn_next_code('ADJ'), p_date, p_kind, btrim(p_reason), p_key, v_hash, auth.uid())
  returning * into v_adj;

  for v_line in select * from jsonb_array_elements(p_lines)
  loop
    v_line_no := v_line_no + 1;
    if nullif(v_line ->> 'item_id', '') is null
       or nullif(v_line ->> 'warehouse_id', '') is null then
      perform public.fn_raise('E_REQUIRED', 'pick an item and a warehouse on every row');
    end if;
    v_qty := coalesce((v_line ->> 'quantity')::numeric, 0);
    if v_qty = 0 then
      perform public.fn_raise('E_INVALID', 'quantity cannot be zero');
    end if;
    if p_kind = 'opening' and v_qty < 0 then
      perform public.fn_raise('E_INVALID', 'opening balance cannot be negative');
    end if;

    select * into v_item from public.items where id = (v_line ->> 'item_id')::uuid;
    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'item not found');
    end if;
    select * into v_wh from public.warehouses where id = (v_line ->> 'warehouse_id')::uuid;
    if not found then
      perform public.fn_raise('E_NOT_FOUND', 'warehouse not found');
    end if;
    if not v_wh.is_active or v_wh.kind not in ('factory_consumables', 'finished_goods') then
      perform public.fn_raise('E_INVALID', 'the warehouse must be an active factory warehouse');
    end if;
    if exists (select 1 from public.stock_adjustment_lines
                where adjustment_id = v_adj.id
                  and item_id = v_item.id
                  and warehouse_id = v_wh.id) then
      perform public.fn_raise('E_INVALID', 'duplicate item and warehouse in one adjustment');
    end if;

    v_cost := public.fn_money(coalesce((v_line ->> 'unit_cost')::numeric, 0));
    if v_cost < 0 then
      perform public.fn_raise('E_INVALID', 'unit cost cannot be negative');
    end if;
    if v_cost = 0 then
      select t.unit_cost into v_cost
        from public.inventory_transactions t
       where t.item_id = v_item.id
         and t.direction = 'in'
         and t.unit_cost is not null
         and not exists (select 1 from public.inventory_transactions r where r.reverses_id = t.id)
       order by t.transaction_date desc, t.created_at desc
       limit 1;
      v_cost := public.fn_money(coalesce(v_cost, 0));
    end if;

    perform public.fn_lock_stock(v_item.id, 'factory', null);

    if v_qty < 0 then
      select coalesce(sum(case when t.direction = 'in' then t.quantity else -t.quantity end), 0)
        into v_avail
        from public.inventory_transactions t
       where t.item_id = v_item.id
         and t.warehouse_id = v_wh.id
         and t.ownership = 'factory'
         and t.customer_id is null;
      if abs(v_qty) > v_avail + 0.000000001 then
        perform public.fn_raise('E_INSUFFICIENT_STOCK',
          'requested quantity of ' || v_item.name || ' is more than the balance');
      end if;
    end if;

    v_txn_type := case when p_kind = 'opening' then 'opening' else 'adjustment' end;
    v_source_type := case when p_kind = 'opening' then 'opening' else 'manual' end;

    insert into public.inventory_transactions
      (transaction_date, txn_type, direction, item_id, warehouse_id, quantity, unit,
       unit_cost, ownership, source_type, source_id, notes, idempotency_key, created_by)
    values
      (p_date, v_txn_type, case when v_qty > 0 then 'in' else 'out' end,
       v_item.id, v_wh.id, abs(v_qty), v_item.base_unit, v_cost, 'factory',
       v_source_type, v_adj.id,
       coalesce(nullif(btrim(coalesce(v_line ->> 'notes', '')), ''), btrim(p_reason)),
       case when p_key is null or p_key = '' then null else p_key || ':l' || v_line_no end,
       auth.uid());

    insert into public.stock_adjustment_lines
      (adjustment_id, item_id, warehouse_id, quantity, unit, unit_cost, notes)
    values
      (v_adj.id, v_item.id, v_wh.id, v_qty, v_item.base_unit, v_cost,
       nullif(btrim(coalesce(v_line ->> 'notes', '')), ''));

    update public.stock_adjustments
       set lines_count = lines_count + 1
     where id = v_adj.id;
  end loop;

  select * into v_adj from public.stock_adjustments where id = v_adj.id;
  perform public.fn_audit('insert', 'stock_adjustments', v_adj.id::text, null, to_jsonb(v_adj));
  perform public.fn_remember('rpc_adjust_stock', p_key, v_hash, to_jsonb(v_adj));
  return to_jsonb(v_adj);
end;
$function$;

CREATE OR REPLACE FUNCTION public.fn_worker_due(p_employee uuid)
 RETURNS numeric
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_paid   numeric := 0;
  v_earned numeric := 0;
  v_start  date;
begin
  select coalesce(sum(wp.amount), 0) into v_paid
    from public.worker_payments wp
   where wp.employee_id = p_employee
     and wp.status = 'active';

  /* أجر القطعة من الإيصالات (صفر للثابت)، + استحقاق الأجر الثابت النسبي. */
  select coalesce(sum(wr.amount), 0) into v_earned
    from public.work_receipts wr
    join public.work_assignments wa on wa.id = wr.assignment_id
   where wa.employee_id = p_employee;

  select min(t.effective_from) into v_start
    from public.employee_pay_terms t
   where t.employee_id = p_employee
     and t.stage_key is null;

  if v_start is not null then
    v_earned := v_earned + public.fn_fixed_pay_accrued(p_employee, v_start, public.fn_today());
  end if;

  return public.fn_money(greatest(0, coalesce(v_earned, 0) - coalesce(v_paid, 0)));
end;
$function$;

CREATE OR REPLACE FUNCTION public.fn_pay_term(p_employee uuid, p_on date, p_stage text DEFAULT NULL::text)
 RETURNS employee_pay_terms
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select t.*
    from public.employee_pay_terms t
   where t.employee_id = p_employee
     and t.effective_from <= coalesce(p_on, public.fn_today())
     and (t.stage_key is null or t.stage_key = p_stage)
   order by (t.stage_key is not null) desc,  -- stage-specific first
            t.effective_from desc
   limit 1;
$function$;

commit;
