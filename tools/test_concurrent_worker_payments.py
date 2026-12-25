#!/usr/bin/env python3
"""Prove concurrent payroll calls cannot pay the same worker due twice.

Runs only against the disposable Postgres container used by CI.
"""
from __future__ import annotations

import argparse
import select
import subprocess
import sys
import time

ADMIN_ID = "11111111-1111-1111-1111-111111111111"
EMPLOYEE_ID = "e3000000-0000-0000-0000-000000000099"


def command(container: str, database: str):
    return [
        "docker", "exec", "-i", container, "psql", "-U", "postgres",
        "-d", database, "-v", "ON_ERROR_STOP=1", "-q", "-tA",
    ]


def run(container: str, database: str, sql: str):
    result = subprocess.run(command(container, database), input=sql,
                            capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError(f"psql failed\n{result.stdout}\n{result.stderr}")
    return result.stdout.strip()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--container", default="gfspg")
    parser.add_argument("--db", default="gf3")
    args = parser.parse_args()

    run(args.container, args.db, f"""
      delete from public.financial_transactions
       where idempotency_key in ('concurrent-payroll-A','concurrent-payroll-B')
          or (source_type='worker_payment' and source_id in
              (select id from public.worker_payments where employee_id='{EMPLOYEE_ID}'));
      delete from public.worker_payments where employee_id='{EMPLOYEE_ID}';
      delete from public.employee_pay_terms where employee_id='{EMPLOYEE_ID}';
      delete from public.employees where id='{EMPLOYEE_ID}';
      delete from public.rpc_idempotency
       where key in ('concurrent-payroll-A','concurrent-payroll-B');
      insert into public.employees(id,code,full_name,status)
      values ('{EMPLOYEE_ID}','CONC-PAYROLL-1','Concurrent payroll QA','active');
      insert into public.employee_pay_terms
        (employee_id,pay_basis,monthly_salary,effective_from,created_by)
      values ('{EMPLOYEE_ID}','monthly',1000,public.fn_today(),'{ADMIN_ID}');
      update public.financial_accounts
         set opening_balance=1000000
       where id=(select id from public.financial_accounts order by code limit 1);
    """)
    account_id = run(args.container, args.db,
                     "select id from public.financial_accounts order by code limit 1;")
    # 0114 prorates a monthly salary from effective_from, so a term starting
    # today owes one day, not the full month. Pay exactly what fn_worker_due
    # says; the race is about double payment, not about the amount.
    due = run(args.container, args.db,
              f"select public.fn_worker_due('{EMPLOYEE_ID}')::text;")
    if not due or float(due) <= 0:
        raise RuntimeError(f"fixture produced no due amount: {due!r}")

    claims = f'{{"sub":"{ADMIN_ID}","role":"authenticated"}}'
    first_sql = f"""
      begin;
      select id from public.employees where id='{EMPLOYEE_ID}' for update;
      select pg_sleep(1.5);
      set local request.jwt.claims = '{claims}';
      set local role authenticated;
      select public.rpc_pay_worker(
        '{EMPLOYEE_ID}',{due},'{account_id}',public.fn_today(),
        '[]'::jsonb,'Concurrent payroll payment A','concurrent-payroll-A');
      commit;
    """
    second_sql = f"""
      begin;
      set local request.jwt.claims = '{claims}';
      set local role authenticated;
      select public.rpc_pay_worker(
        '{EMPLOYEE_ID}',{due},'{account_id}',public.fn_today(),
        '[]'::jsonb,'Concurrent payroll payment B','concurrent-payroll-B');
      commit;
    """

    first = subprocess.Popen(command(args.container, args.db), stdin=subprocess.PIPE,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    assert first.stdin is not None
    first.stdin.write(first_sql)
    first.stdin.close()
    first.stdin = None

    assert first.stdout is not None
    ready, _, _ = select.select([first.stdout], [], [], 5)
    if not ready:
        first.kill()
        raise RuntimeError("first session did not acquire the employee lock")
    marker = first.stdout.readline().strip()
    if marker != EMPLOYEE_ID:
        first.kill()
        raise RuntimeError(f"unexpected employee lock marker: {marker!r}")

    started = time.monotonic()
    second = subprocess.Popen(command(args.container, args.db), stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    second_out, second_err = second.communicate(second_sql, timeout=20)
    elapsed = time.monotonic() - started
    first_out, first_err = first.communicate(timeout=20)

    if first.returncode != 0:
        raise RuntimeError(f"first payroll payment should succeed\n{first_out}\n{first_err}")
    if second.returncode == 0:
        raise RuntimeError("second payroll payment unexpectedly succeeded")
    if not any(word in second_err.lower() for word in ("exceeds", "due", "owed", "overpay")):
        raise RuntimeError(f"second payroll call failed for an unexpected reason\n{second_out}\n{second_err}")
    if elapsed < 0.8:
        raise RuntimeError(f"second session did not wait for employee lock ({elapsed:.2f}s)")

    final = run(args.container, args.db, f"""
      select round(sum(amount),2)::text || ':' || count(*)::text
        from public.worker_payments
       where employee_id='{EMPLOYEE_ID}' and status='active';
    """)
    expected = f"{float(due):.2f}:1"
    if final != expected:
        raise RuntimeError(f"expected one active {expected} payout, got {final}")

    print("Concurrent worker payroll race passed: one payout committed; duplicate payout was blocked.")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        print(f"CONCURRENT WORKER PAYROLL TEST FAILED: {exc}", file=sys.stderr)
        raise SystemExit(1)
