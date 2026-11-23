-- Serialize the balance check behind every spend.
--
-- 0028 fixed three RPCs that read a total and then wrote it (issue supplies,
-- allocate payment, credit note) by locking the row they compare against. It
-- missed the other path: fn_assert_funds, which every money-out RPC calls to
-- ask "is there enough in this account?". That function reads the account
-- balance and returns, and the caller inserts afterwards. Nothing holds the
-- account while that happens.
--
-- Measured on this database: an account holding 50,000 with allow_negative =
-- false, two concurrent withdrawals of 40,000 both passed the check and the
-- balance ended at -30,000. That is the same defect 0028 describes, on the
-- accounts side instead of the stock/invoice side.
--
-- The fix belongs in fn_assert_funds rather than in each caller: eight call
-- sites reach the check through it, and a lock added in one RPC is a lock the
-- next RPC will forget. Locking the account row FOR UPDATE makes the read and
-- the caller's insert one serialized unit — a second withdrawal waits, then
-- re-reads the balance the first one left behind and fails correctly.
--
-- Locking the same row twice inside one transaction is allowed (payroll calls
-- this once per employee against one account), so no caller changes.

create or replace function public.fn_assert_funds(p_account uuid, p_delta numeric)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_allowed boolean;
  v_balance numeric;
begin
  -- Lock first, read second. Reading before the lock would hand back a balance
  -- another session is already about to change.
  select allow_negative into v_allowed
    from public.financial_accounts
   where id = p_account
     for update;

  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'account not found');
  end if;

  if v_allowed then
    return;
  end if;

  select coalesce(a.opening_balance, 0)
       + coalesce(sum(case when t.direction = 'in' then t.amount else -t.amount end), 0)
    into v_balance
    from public.financial_accounts a
    left join public.financial_transactions t on t.account_id = a.id
   where a.id = p_account
   group by a.id, a.opening_balance;

  if v_balance + p_delta < 0 then
    perform public.fn_raise('E_INSUFFICIENT_FUNDS', 'the account balance is not enough');
  end if;
end;
$$;

revoke all on function public.fn_assert_funds(uuid, numeric) from anon;
grant execute on function public.fn_assert_funds(uuid, numeric) to authenticated;
