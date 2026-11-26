-- 0067 — Cursor pagination for the three reports already backed by rpc_report.
-- The legacy RPC remains unchanged for parity checks and older clients.
begin;

create or replace function public.rpc_report_page(
  p_kind text,
  p_from date,
  p_to date,
  p_limit integer default 50,
  p_cursor jsonb default null,
  p_direction text default 'next'
)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $function$
declare
  v_rows jsonb := '[]'::jsonb;
  v_total bigint := 0;
  v_total_amount numeric := 0;
  v_has_more boolean := false;
  v_has_previous boolean := false;
  v_has_next boolean := false;
  v_first_cursor jsonb := null;
  v_last_cursor jsonb := null;
  v_cursor_code text;
  v_cursor_id uuid;
  v_cursor_date date;
begin
  perform public.fn_report_guard(p_from, p_to);

  if p_limit is null or p_limit < 1 or p_limit > 100 then
    perform public.fn_raise('E_INVALID', 'page size must be between 1 and 100');
  end if;
  if p_direction is null or p_direction not in ('next', 'prev') then
    perform public.fn_raise('E_INVALID', 'invalid page direction');
  end if;
  if p_direction = 'prev' and p_cursor is null then
    perform public.fn_raise('E_INVALID', 'previous page requires a cursor');
  end if;
  if p_kind is null or p_kind not in ('orders', 'profitability', 'customer_payments') then
    perform public.fn_raise('E_INVALID', 'report kind does not support pagination');
  end if;

  if p_kind = 'customer_payments' then
    perform public.fn_require('reports.view');
    perform public.fn_require('customer.financial.view');
  else
    perform public.fn_require('reports.view');
  end if;

  -- Treat JSON null the same as SQL NULL; PostgREST clients may send either.
  if p_cursor = 'null'::jsonb then
    p_cursor := null;
  end if;

  if p_cursor is not null then
    if jsonb_typeof(p_cursor) <> 'object' then
      perform public.fn_raise('E_INVALID', 'invalid report cursor');
    end if;
    begin
      v_cursor_code := nullif(btrim(p_cursor ->> 'code'), '');
      if v_cursor_code is null then
        raise exception 'missing cursor code';
      end if;
      if p_kind = 'customer_payments' then
        v_cursor_date := (p_cursor ->> 'date')::date;
        v_cursor_id := (p_cursor ->> 'id')::uuid;
        if v_cursor_date is null or v_cursor_id is null then
          raise exception 'incomplete payment cursor';
        end if;
      else
        v_cursor_id := (p_cursor ->> 'order_id')::uuid;
        if v_cursor_id is null then
          raise exception 'incomplete order cursor';
        end if;
      end if;
    exception when others then
      perform public.fn_raise('E_INVALID', 'invalid report cursor');
    end;
  end if;

  if p_kind = 'orders' then
    with all_rows as materialized (
      select o.code, c.name as customer, o.model, o.status,
             o.order_date, o.due_date,
             o.quantity as ordered,
             coalesce((select sum(b.quantity) from public.bundles b
                        where b.order_id = o.id), 0)::integer as cut,
             coalesce((select sum(wr.accepted)
                         from public.work_receipts wr
                         join public.work_assignments wa on wa.id = wr.assignment_id
                         join public.bundles bu on bu.id = wa.bundle_id
                         join public.production_order_stages st
                           on st.order_id = bu.order_id and st.stage_code = wa.stage_code
                        where bu.order_id = o.id
                          and st.seq = (select max(st2.seq)
                                          from public.production_order_stages st2
                                         where st2.order_id = o.id)), 0)::integer as finished,
             coalesce((select sum(d.quantity) from public.deliveries d
                        where d.order_id = o.id), 0)::integer as delivered,
             0 as returned,
             o.id as order_id
        from public.production_orders o
        join public.customers c on c.id = o.customer_id
       where o.order_date between p_from and p_to
    ),
    filtered as materialized (
      select *
        from all_rows r
       where p_cursor is null
          or (p_direction = 'next' and (r.code, r.order_id::text) > (v_cursor_code, v_cursor_id::text))
          or (p_direction = 'prev' and (r.code, r.order_id::text) < (v_cursor_code, v_cursor_id::text))
    ),
    ranked as (
      select f.*,
             row_number() over (
               order by
                 case when p_direction = 'next' then f.code end asc,
                 case when p_direction = 'next' then f.order_id end asc,
                 case when p_direction = 'prev' then f.code end desc,
                 case when p_direction = 'prev' then f.order_id end desc
             ) as rn
        from filtered f
    ),
    page_rows as materialized (
      select * from ranked where rn <= p_limit
    )
    select
      (select count(*) from all_rows),
      (select count(*) > p_limit from ranked),
      coalesce((select jsonb_agg(to_jsonb(p) - 'rn' order by p.code, p.order_id)
                  from page_rows p), '[]'::jsonb),
      (select jsonb_build_object('code', p.code, 'order_id', p.order_id)
         from page_rows p order by p.code, p.order_id limit 1),
      (select jsonb_build_object('code', p.code, 'order_id', p.order_id)
         from page_rows p order by p.code desc, p.order_id desc limit 1)
    into v_total, v_has_more, v_rows, v_first_cursor, v_last_cursor;

  elsif p_kind = 'profitability' then
    with all_rows as materialized (
      select * from public.fn_order_costs(p_from, p_to)
    ),
    filtered as materialized (
      select *
        from all_rows r
       where p_cursor is null
          or (p_direction = 'next' and (r.code, r.order_id::text) > (v_cursor_code, v_cursor_id::text))
          or (p_direction = 'prev' and (r.code, r.order_id::text) < (v_cursor_code, v_cursor_id::text))
    ),
    ranked as (
      select f.*,
             row_number() over (
               order by
                 case when p_direction = 'next' then f.code end asc,
                 case when p_direction = 'next' then f.order_id end asc,
                 case when p_direction = 'prev' then f.code end desc,
                 case when p_direction = 'prev' then f.order_id end desc
             ) as rn
        from filtered f
    ),
    page_rows as materialized (
      select * from ranked where rn <= p_limit
    )
    select
      (select count(*) from all_rows),
      (select count(*) > p_limit from ranked),
      coalesce((select jsonb_agg(to_jsonb(p) - 'rn' order by p.code, p.order_id)
                  from page_rows p), '[]'::jsonb),
      (select jsonb_build_object('code', p.code, 'order_id', p.order_id)
         from page_rows p order by p.code, p.order_id limit 1),
      (select jsonb_build_object('code', p.code, 'order_id', p.order_id)
         from page_rows p order by p.code desc, p.order_id desc limit 1)
    into v_total, v_has_more, v_rows, v_first_cursor, v_last_cursor;

  elsif p_kind = 'customer_payments' then
    with all_rows as materialized (
      select p.payment_date as date, p.code, c.name as customer,
             coalesce(p.method_code, '—') as method,
             coalesce(p.reference_no, '—') as reference,
             public.fn_money(p.amount) as amount,
             p.id as sort_id
        from public.customer_payments p
        join public.customers c on c.id = p.customer_id
       where p.status = 'active'
         and p.payment_date between p_from and p_to
    ),
    filtered as materialized (
      select *
        from all_rows r
       where p_cursor is null
          or (p_direction = 'next' and
              (r.date < v_cursor_date
               or (r.date = v_cursor_date and (r.code, r.sort_id) > (v_cursor_code, v_cursor_id))))
          or (p_direction = 'prev' and
              (r.date > v_cursor_date
               or (r.date = v_cursor_date and (r.code, r.sort_id) < (v_cursor_code, v_cursor_id))))
    ),
    ranked as (
      select f.*,
             row_number() over (
               order by
                 case when p_direction = 'next' then f.date end desc,
                 case when p_direction = 'next' then f.code end asc,
                 case when p_direction = 'next' then f.sort_id end asc,
                 case when p_direction = 'prev' then f.date end asc,
                 case when p_direction = 'prev' then f.code end desc,
                 case when p_direction = 'prev' then f.sort_id end desc
             ) as rn
        from filtered f
    ),
    page_rows as materialized (
      select * from ranked where rn <= p_limit
    )
    select
      (select count(*) from all_rows),
      (select count(*) > p_limit from ranked),
      coalesce((select sum(amount) from all_rows), 0),
      coalesce((select jsonb_agg(
                  jsonb_build_object(
                    'date', p.date, 'code', p.code, 'customer', p.customer,
                    'method', p.method, 'reference', p.reference, 'amount', p.amount
                  ) order by p.date desc, p.code, p.sort_id)
                  from page_rows p), '[]'::jsonb),
      (select jsonb_build_object('date', p.date, 'code', p.code, 'id', p.sort_id)
         from page_rows p order by p.date desc, p.code, p.sort_id limit 1),
      (select jsonb_build_object('date', p.date, 'code', p.code, 'id', p.sort_id)
         from page_rows p order by p.date asc, p.code desc, p.sort_id desc limit 1)
    into v_total, v_has_more, v_total_amount, v_rows, v_first_cursor, v_last_cursor;
  end if;

  v_has_previous := p_cursor is not null and (p_direction = 'next' or v_has_more);
  v_has_next := v_has_more or (p_cursor is not null and p_direction = 'prev');

  return jsonb_build_object(
    'rows', coalesce(v_rows, '[]'::jsonb),
    'total_count', v_total,
    'limit', p_limit,
    'direction', p_direction,
    'has_previous', v_has_previous,
    'has_next', v_has_next,
    'first_cursor', v_first_cursor,
    'last_cursor', v_last_cursor,
    'total_amount', case when p_kind = 'customer_payments'
                         then public.fn_money(v_total_amount) else null end
  );
end;
$function$;

revoke all on function public.rpc_report_page(text, date, date, integer, jsonb, text) from public, anon;
grant execute on function public.rpc_report_page(text, date, date, integer, jsonb, text) to authenticated, service_role;

comment on function public.rpc_report_page(text, date, date, integer, jsonb, text)
  is 'Cursor-paginated server read for orders, profitability and customer payment reports.';

commit;
