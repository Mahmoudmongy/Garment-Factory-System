-- ============================================================================
-- 0110 — إحياء عمود employee_id الميت في v_ui_cash.
--
-- العرض (0026) بيربط الموظف بحركة الخزنة بشرط source_type = 'salary'،
-- لكن من 0045 كل دفعات العمال بتتسجل source_type = 'worker_payment'
-- (و0017 القديمة بس هي اللي كانت بتكتب 'salary'). النتيجة:
-- employee_id دايمًا null، وكشف حساب الصنايعي في شاشته
-- (view('cash', {employee_id}) في 24-workers.js) عمره ما لقى حركاته.
--
-- الإصلاح: توسيع شرط الربط ليشمل 'worker_payment' مع إبقاء 'salary'
-- للقيود القديمة. نفس أعمدة العرض بالترتيب، فنفس الـgrants والاعتماديات.
-- ============================================================================
begin;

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
    cp.customer_id,
    wp.employee_id
  from public.financial_transactions t
  left join public.customer_payments cp
    on t.source_type = 'customer_payment' and cp.id = t.source_id
  left join public.worker_payments wp
    on t.source_type in ('salary', 'worker_payment') and wp.id = t.source_id;

alter view public.v_ui_cash set (security_invoker = true);
grant select on public.v_ui_cash to authenticated, anon;

commit;
