-- Every worker on the floor is paid per piece. Two of them still carried a
-- weekly salary on the employee card, and fn_receipt_amount deliberately pays
-- nothing for a fixed-basis worker (the run pays him instead). Sameh's three
-- approved receipts were therefore stored at 0.00, his piece wage read as zero,
-- and the 1,142.86 he was handed looked like earnings that never happened.
--
-- 1. Drop the fixed terms; the deleted rows stay in audit_events.
-- 2. Re-price the receipts that were zeroed because of them, with the exact
--    function the floor uses at receipt time, so the rule has one home.
-- ---------------------------------------------------------------------------

do $$
declare
  v_term record;
  v_rec  record;
  v_new  numeric;
begin
  for v_term in
    select id, employee_id, pay_basis, monthly_salary, weekly_salary, daily_wage,
           effective_from, notes
      from public.employee_pay_terms
     where pay_basis in ('monthly', 'weekly', 'daily')
  loop
    perform public.fn_audit('delete', 'employee_pay_terms', v_term.id::text,
                            to_jsonb(v_term), null,
                            'floor workers are paid per piece');
    delete from public.employee_pay_terms where id = v_term.id;
  end loop;

  for v_rec in
    select wr.id, wr.accepted, wr.receipt_date, wr.amount,
           wa.employee_id, wa.stage_code
      from public.work_receipts wr
      join public.work_assignments wa on wa.id = wr.assignment_id
     where wr.amount = 0
       and wr.accepted > 0
  loop
    v_new := public.fn_receipt_amount(v_rec.employee_id, v_rec.stage_code,
                                      v_rec.accepted, v_rec.receipt_date);
    continue when v_new = 0;

    update public.work_receipts set amount = v_new where id = v_rec.id;
    perform public.fn_audit('update', 'work_receipts', v_rec.id::text,
                            jsonb_build_object('amount', v_rec.amount),
                            jsonb_build_object('amount', v_new),
                            'repriced after the fixed pay term was removed');
  end loop;
end;
$$;
