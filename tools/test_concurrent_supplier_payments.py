#!/usr/bin/env python3
"""Prove concurrent supplier payment retries with one idempotency key create one payout."""
from __future__ import annotations

import argparse
import select
import subprocess
import sys
import time

ADMIN_ID = "11111111-1111-1111-1111-111111111111"
SUPPLIER_ID = "e5000000-0000-0000-0000-000000000099"


def command(container: str, database: str):
    return ["docker", "exec", "-i", container, "psql", "-U", "postgres",
            "-d", database, "-v", "ON_ERROR_STOP=1", "-q", "-tA"]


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
      insert into public.suppliers(id,code,name)
      values ('{SUPPLIER_ID}','CONC-SUP-1','Concurrent supplier QA');
      update public.financial_accounts
         set opening_balance=1000
       where id=(select id from public.financial_accounts order by code limit 1);
    """)
    account_id = run(args.container, args.db,
                     "select id from public.financial_accounts order by code limit 1;")
    claims = f'{{"sub":"{ADMIN_ID}","role":"authenticated"}}'
    payload = (
        f'{{"supplier":"{SUPPLIER_ID}","amount":50,"account":"{account_id}",'
        f'"date":"current_date","method":"cash","notes":"concurrent supplier retry"}}'
    )
    # Use a SQL expression for the date, not the literal token current_date.
    payload_sql = (
        f"jsonb_build_object('supplier','{SUPPLIER_ID}','amount',50,"
        f"'account','{account_id}','date',current_date,'method','cash',"
        f"'notes','concurrent supplier retry')"
    )
    first_sql = f"""
      begin;
      select id from public.suppliers where id='{SUPPLIER_ID}' for update;
      select pg_sleep(1.5);
      set local request.jwt.claims = '{claims}';
      set local role authenticated;
      select public.rpc_pay_supplier({payload_sql},'concurrent-supplier-payment');
      commit;
    """
    second_sql = f"""
      begin;
      set local request.jwt.claims = '{claims}';
      set local role authenticated;
      select public.rpc_pay_supplier({payload_sql},'concurrent-supplier-payment');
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
        raise RuntimeError("first session did not acquire the supplier lock")
    marker = first.stdout.readline().strip()
    if marker != SUPPLIER_ID:
        first.kill()
        raise RuntimeError(f"unexpected supplier lock marker: {marker!r}")

    started = time.monotonic()
    second = subprocess.Popen(command(args.container, args.db), stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    second_out, second_err = second.communicate(second_sql, timeout=20)
    elapsed = time.monotonic() - started
    first_out, first_err = first.communicate(timeout=20)

    if first.returncode != 0:
        raise RuntimeError(f"first supplier payment should succeed\n{first_out}\n{first_err}")
    if second.returncode != 0:
        raise RuntimeError(f"identical concurrent retry should replay\n{second_out}\n{second_err}")
    if elapsed < 0.8:
        raise RuntimeError(f"second session did not wait for supplier lock ({elapsed:.2f}s)")

    final = run(args.container, args.db, f"""
      select (select count(*) from public.supplier_payments
               where idempotency_key='concurrent-supplier-payment')::text || ':' ||
             (select count(*) from public.financial_transactions t
               join public.supplier_payments p on p.id=t.source_id
              where t.source_type='supplier_payment'
                and p.idempotency_key='concurrent-supplier-payment')::text;
    """)
    if final != "1:1":
        raise RuntimeError(f"expected one supplier payment and one cash movement, got {final}")

    print("Concurrent supplier idempotency race passed: one payout and one cash movement.")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        print(f"CONCURRENT SUPPLIER PAYMENT TEST FAILED: {exc}", file=sys.stderr)
        raise SystemExit(1)
