-- 0105 — machine commissioning dates, e-wallet accounts, and retired expense types.
-- Renumbered from the duplicate 0063: 0063_super_admin_manager_boundary.sql
-- keeps 0063 because later migrations depend on its functions immediately.
--
-- Existing records are preserved. Retired expense categories are deactivated so
-- old vouchers remain readable while new vouchers stop offering those choices.

begin;

-- A machine may have entered service years before the application existed.
alter table public.machines
  add column if not exists commissioned_on date;

create or replace function public.rpc_create_machine(p jsonb, p_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(p);
  v_prev jsonb;
  v_row  public.machines;
begin
  perform public.fn_require('machine.create');

  v_prev := public.fn_replay('rpc_create_machine', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if coalesce(btrim(p ->> 'name'), '') = '' then
    perform public.fn_raise('E_REQUIRED', 'machine name is required');
  end if;

  insert into public.machines
    (code, name, kind, location, notes, commissioned_on, created_by)
  values (
    public.fn_next_code('MCH'),
    btrim(p ->> 'name'),
    nullif(btrim(coalesce(p ->> 'kind', '')), ''),
    nullif(btrim(coalesce(p ->> 'location', '')), ''),
    nullif(btrim(coalesce(p ->> 'notes', '')), ''),
    nullif(btrim(coalesce(p ->> 'commissioned_on', '')), '')::date,
    auth.uid()
  )
  returning * into v_row;

  perform public.fn_audit('insert', 'machines', v_row.id::text, null, to_jsonb(v_row));
  perform public.fn_remember('rpc_create_machine', p_key, v_hash, to_jsonb(v_row));
  return to_jsonb(v_row);
end;
$$;

-- Add electronic wallets without changing cash, bank, or other account rows.
alter table public.financial_accounts
  drop constraint if exists financial_accounts_account_type_check;
alter table public.financial_accounts
  add constraint financial_accounts_account_type_check
  check (account_type in ('cash', 'bank', 'wallet', 'other'));

-- Keep the old category rows for historical expense documents, but stop
-- offering them for new entries. The UI still includes historical categories
-- in filters so old expenses remain searchable.
update public.expense_categories
   set is_active = false
 where lower(btrim(name_ar)) in ('كهربا', 'كهرباء', 'عربيات')
   and is_active;

commit;
