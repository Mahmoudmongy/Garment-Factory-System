#!/usr/bin/env python3
"""Prove a receipt void and another withdrawal cannot jointly overdraw one account.

Runs only against the disposable Postgres database used by CI/local verification.
Exactly one competing withdrawal may commit against the 100-unit balance.
"""
from __future__ import annotations

import argparse
import select
import subprocess
import sys
import time

ADMIN_ID = "11111111-1111-1111-1111-111111111111"
CUSTOMER_ID = "99000000-0000-0000-0000-000000000096"
ACCOUNT_ID = "99000000-0000-0000-0000-000000000095"


def command(container: str | None, dsn: str | None, database: str):
    base = ["psql", "-v", "ON_ERROR_STOP=1", "-q", "-A", "-t"]
    if container:
        return ["docker", "exec", "-i", container, "psql", "-U", "postgres",
                "-d", database, "-v", "ON_ERROR_STOP=1", "-q", "-A", "-t"]
    return base + [dsn]


def run(container: str | None, dsn: str | None, database: str, sql: str) -> str:
    result = subprocess.run(command(container, dsn, database), input=sql,
                            capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError(f"psql failed\n{result.stdout}\n{result.stderr}")
    return result.stdout.strip()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--container")
    parser.add_argument("--db", default="postgres")
    parser.add_argument("--dsn")
    args = parser.parse_args()
    if not args.container and not args.dsn:
        parser.error("pass --container or --dsn")

    run(args.container, args.dsn, args.db, f"""
      delete from public.payment_allocations
       where payment_id in (select id from public.customer_payments
                             where customer_id='{CUSTOMER_ID}' or reference_no='CONC-CPV-RECEIPT');
      delete from public.financial_transactions where account_id='{ACCOUNT_ID}';
      delete from public.customer_payments
       where customer_id='{CUSTOMER_ID}' or reference_no='CONC-CPV-RECEIPT';
      delete from public.customers where id='{CUSTOMER_ID}';
      delete from public.financial_accounts where id='{ACCOUNT_ID}';
      delete from public.rpc_idempotency
       where key in ('concurrent-cpv-receipt','concurrent-cpv-spend','concurrent-cpv-void');
      insert into public.financial_accounts
        (id,code,name,account_type,opening_balance,allow_negative,is_active)
      values ('{ACCOUNT_ID}','CONC-CPV-95','Concurrent receipt void QA',
              'cash',0,false,true);
      insert into public.customers(id,code,name)
      values ('{CUSTOMER_ID}','CONC-CPV-CUS','Concurrent receipt void QA');
      set request.jwt.claims = '{{"sub":"{ADMIN_ID}","role":"authenticated"}}';
      set role authenticated;
      select public.rpc_record_payment(
        '{CUSTOMER_ID}','{ACCOUNT_ID}',100,current_date,
        'CONC-CPV-RECEIPT','concurrent void race',null,'cash','concurrent-cpv-receipt');
      reset role;
    """)

    payment_id = run(args.container, args.dsn, args.db, """
      select id from public.customer_payments where reference_no='CONC-CPV-RECEIPT';
    """)
    if not payment_id:
        raise RuntimeError("failed to find the receipt created for the concurrency fixture")

    claims = f'{{"sub":"{ADMIN_ID}","role":"authenticated"}}'
    blocker = subprocess.Popen(
        command(args.container, args.dsn, args.db), stdin=subprocess.PIPE,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    assert blocker.stdin is not None and blocker.stdout is not None
    blocker.stdin.write(f"""
      begin;
      select id from public.financial_accounts where id='{ACCOUNT_ID}' for update;
      select pg_sleep(6.5);
      commit;
    """)
    blocker.stdin.close()
    blocker.stdin = None

    ready, _, _ = select.select([blocker.stdout], [], [], 5)
    if not ready:
        blocker.kill()
        raise RuntimeError("account-lock barrier did not acquire its row lock")
    marker = blocker.stdout.readline().strip()
    if marker != ACCOUNT_ID:
        blocker.kill()
        raise RuntimeError(f"unexpected account-lock marker: {marker!r}")

    void_sql = f"""
      begin;
      set local application_name='customer_void_race_void';
      set local request.jwt.claims='{claims}';
      set local role authenticated;
      select public.rpc_void_payment('{payment_id}','race void','concurrent-cpv-void');
      commit;
    """
    spend_sql = f"""
      begin;
      set local application_name='customer_void_race_spend';
      set local request.jwt.claims='{claims}';
      set local role authenticated;
      select public.rpc_post_manual_transaction(
        '{ACCOUNT_ID}','out',80,current_date,'competing cash withdrawal','concurrent-cpv-spend');
      commit;
    """

    void_proc = subprocess.Popen(command(args.container, args.dsn, args.db), stdin=subprocess.PIPE,
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    spend_proc = subprocess.Popen(command(args.container, args.dsn, args.db), stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    assert void_proc.stdin is not None and spend_proc.stdin is not None
    void_proc.stdin.write(void_sql)
    void_proc.stdin.close()
    void_proc.stdin = None
    spend_proc.stdin.write(spend_sql)
    spend_proc.stdin.close()
    spend_proc.stdin = None

    deadline = time.monotonic() + 5.5
    connected = 0
    waiting = 0
    while time.monotonic() < deadline:
        status = run(args.container, args.dsn, args.db, """
          select count(*)::text || ':' ||
                 count(*) filter (where wait_event_type='Lock')::text
            from pg_stat_activity
           where application_name in ('customer_void_race_void','customer_void_race_spend');
        """)
        connected, waiting = (int(x) for x in status.split(":"))
        if connected == 2 and waiting >= 1:
            break
        if void_proc.poll() is not None or spend_proc.poll() is not None:
            break
        time.sleep(0.05)

    if connected != 2 or waiting < 1:
        details = run(args.container, args.dsn, args.db, """
          select application_name || ':' || coalesce(state,'?') || ':' ||
                 coalesce(wait_event_type,'none') || ':' || coalesce(wait_event,'none')
            from pg_stat_activity
           where application_name in ('customer_void_race_void','customer_void_race_spend')
           order by application_name;
        """)
        blocker.kill()
        void_proc.kill()
        spend_proc.kill()
        void_out, void_err = void_proc.communicate(timeout=5)
        spend_out, spend_err = spend_proc.communicate(timeout=5)
        raise RuntimeError(
            f"expected both competing sessions to connect and at least one to wait on the account lock; "
            f"connected={connected}, waiting={waiting}, details={details}\n"
            f"void rc={void_proc.returncode}: {void_out}\n{void_err}\n"
            f"spend rc={spend_proc.returncode}: {spend_out}\n{spend_err}"
        )

    blocker_out, blocker_err = blocker.communicate(timeout=10)
    void_out, void_err = void_proc.communicate(timeout=10)
    spend_out, spend_err = spend_proc.communicate(timeout=10)

    successes = int(void_proc.returncode == 0) + int(spend_proc.returncode == 0)
    failures = int(void_proc.returncode != 0) + int(spend_proc.returncode != 0)
    if successes != 1 or failures != 1:
        raise RuntimeError(
            "expected exactly one of receipt void/withdrawal to commit\n"
            f"void rc={void_proc.returncode}\n{void_out}\n{void_err}\n"
            f"spend rc={spend_proc.returncode}\n{spend_out}\n{spend_err}"
        )

    failed_error = void_err if void_proc.returncode != 0 else spend_err
    if "the account balance is not enough" not in failed_error.lower():
        raise RuntimeError(f"losing withdrawal failed for an unexpected reason: {failed_error}")

    final = run(args.container, args.dsn, args.db, f"""
      select p.status || ':' ||
             (select count(*)::text from public.financial_transactions r
               join public.financial_transactions o on o.id=r.reverses_id
              where o.source_type='customer_payment' and o.source_id=p.id) || ':' ||
             (select count(*)::text from public.financial_transactions t
               where t.source_type='manual' and t.idempotency_key='concurrent-cpv-spend') || ':' ||
             (select round(current_balance,2)::text from public.v_account_balances
               where account_id='{ACCOUNT_ID}')
        from public.customer_payments p where p.id='{payment_id}';
    """)
    if final not in ("void:1:0:0.00", "active:0:1:20.00"):
        raise RuntimeError(f"unexpected final ledger state: {final}")

    print("Customer receipt void/account withdrawal race passed: one withdrawal committed; account never went negative.")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        print(f"CUSTOMER PAYMENT VOID CONCURRENCY TEST FAILED: {exc}", file=sys.stderr)
        raise SystemExit(1)
