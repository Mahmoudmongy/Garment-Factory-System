#!/usr/bin/env python3
"""Prove two concurrent allocations cannot spend the same customer receipt twice.

Runs only against the disposable Postgres container used by the CI workflow.
"""
from __future__ import annotations

import argparse
import select
import subprocess
import sys
import time

ADMIN_ID = "11111111-1111-1111-1111-111111111111"
CUSTOMER_ID = "d1000000-0000-0000-0000-000000000001"
ORDER_ID = "d2000000-0000-0000-0000-000000000001"
DELIVERY_ID = "d3000000-0000-0000-0000-000000000001"
LINE_ID = "d4000000-0000-0000-0000-000000000001"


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
    insert into public.customers(id,code,name)
    values ('{CUSTOMER_ID}','CONC_PAY_CUS','Concurrent payment QA');

    insert into public.production_orders
      (id,code,customer_id,model,unit_price,quantity,order_date)
    values ('{ORDER_ID}','CONC_PAY_PO','{CUSTOMER_ID}','Concurrent payment',100,10,current_date);

    insert into public.deliveries
      (id,order_id,code,quantity,delivery_date,unit_price)
    values ('{DELIVERY_ID}','{ORDER_ID}','CONC_PAY_DLV',10,current_date,100);

    insert into public.delivery_lines(id,delivery_id,color,size,quantity)
    values ('{LINE_ID}','{DELIVERY_ID}','Navy','M',10);

    set request.jwt.claims = '{{"sub":"{ADMIN_ID}","role":"authenticated"}}';
    select public.rpc_create_delivery_invoice(
      '{CUSTOMER_ID}', array['{DELIVERY_ID}']::uuid[], current_date,
      'Concurrent allocation invoice','concurrent-allocation-invoice');

    -- Insert a deliberately unallocated receipt fixture. Normal RPC-created
    -- receipts auto-allocate to open invoices, so a direct fixture is needed
    -- to exercise the explicit allocation RPC race.
    insert into public.customer_payments
      (code,employee_id) values ('never-used', null);
    """)

    account_id = run(args.container, args.db,
                     "select id from public.financial_accounts order by code limit 1;")
    run(args.container, args.db, f"""
      insert into public.customer_payments
        (code, customer_id, account_id, amount, payment_date, method_code, notes, created_by)
      values ('CONC-PAY-1','{CUSTOMER_ID}','{account_id}',1000,current_date,'cash',
              'Concurrent allocation receipt','{ADMIN_ID}');
      insert into public.financial_transactions
        (account_id, transaction_date, direction, amount, description, source_type, source_id, created_by)
      select p.account_id, p.payment_date, 'in', p.amount, 'Concurrent allocation receipt',
             'customer_payment', p.id, '{ADMIN_ID}'
        from public.customer_payments p where p.code='CONC-PAY-1';
    """)

    invoice_id = run(args.container, args.db, f"""
      select id from public.invoices where customer_id='{CUSTOMER_ID}'
       and notes='Concurrent allocation invoice' order by created_at desc limit 1;
    """)
    payment_id = run(args.container, args.db, f"""
      select id from public.customer_payments where customer_id='{CUSTOMER_ID}'
       and code='CONC-PAY-1' order by created_at desc limit 1;
    """)
    if not invoice_id or not payment_id:
        raise RuntimeError("failed to create the isolated invoice/payment fixtures")

    claims = f'{{"sub":"{ADMIN_ID}","role":"authenticated"}}'
    first_sql = f"""
    begin;
    select id from public.customers where id='{CUSTOMER_ID}' for update;
    select pg_sleep(1.5);
    set local request.jwt.claims = '{claims}';
    set local role authenticated;
    select public.rpc_allocate_payment('{payment_id}','{invoice_id}',1000,'concurrent-allocation-A');
    commit;
    """
    second_sql = f"""
    begin;
    set local request.jwt.claims = '{claims}';
    set local role authenticated;
    select public.rpc_allocate_payment('{payment_id}','{invoice_id}',1000,'concurrent-allocation-B');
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
        raise RuntimeError("first session did not acquire the customer lock")
    marker = first.stdout.readline().strip()
    if marker != CUSTOMER_ID:
        first.kill()
        raise RuntimeError(f"unexpected customer lock marker: {marker!r}")

    started = time.monotonic()
    second = subprocess.Popen(command(args.container, args.db), stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    second_out, second_err = second.communicate(second_sql, timeout=15)
    elapsed = time.monotonic() - started
    first_out, first_err = first.communicate(timeout=15)

    if first.returncode != 0:
        raise RuntimeError(f"first allocation should succeed\n{first_out}\n{first_err}")
    if second.returncode == 0:
        raise RuntimeError("second allocation unexpectedly succeeded")
    if "still unallocated" not in second_err.lower():
        raise RuntimeError(f"second allocation failed for an unexpected reason\n{second_out}\n{second_err}")
    if elapsed < 0.8:
        raise RuntimeError(f"second session did not wait for the customer lock ({elapsed:.2f}s)")

    final = run(args.container, args.db, f"""
      select round(sum(amount),2)::text || ':' || count(*)::text
        from public.payment_allocations where payment_id='{payment_id}';
    """)
    if final != "1000.00:1":
        raise RuntimeError(f"expected exactly one 1000 allocation, got {final}")

    print("Concurrent payment allocation race passed: one 1000 allocation committed; duplicate allocation was blocked.")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        print(f"CONCURRENT PAYMENT TEST FAILED: {exc}", file=sys.stderr)
        raise SystemExit(1)
