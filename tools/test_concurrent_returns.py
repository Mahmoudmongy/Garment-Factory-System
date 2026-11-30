#!/usr/bin/env python3
"""Exercise concurrent customer returns against the isolated CI Postgres only."""
from __future__ import annotations

import argparse
import select
import subprocess
import sys
import time


ADMIN_ID = "11111111-1111-1111-1111-111111111111"
CUSTOMER_ID = "c1000000-0000-0000-0000-000000000001"
EMPLOYEE_ID = "c2000000-0000-0000-0000-000000000001"
ORDER_ID = "c3000000-0000-0000-0000-000000000001"
STAGE_ID = "c4000000-0000-0000-0000-000000000001"
BUNDLE_ID = "c5000000-0000-0000-0000-000000000001"
ASSIGNMENT_ID = "c6000000-0000-0000-0000-000000000001"
RECEIPT_ID = "c7000000-0000-0000-0000-000000000001"
DELIVERY_ID = "c8000000-0000-0000-0000-000000000001"
DELIVERY_LINE_ID = "c9000000-0000-0000-0000-000000000001"


def docker_psql(container: str, database: str, sql: str, *, check: bool = True):
    command = [
        "docker", "exec", "-i", container, "psql", "-U", "postgres",
        "-d", database, "-v", "ON_ERROR_STOP=1", "-q", "-tA",
    ]
    result = subprocess.run(command, input=sql, capture_output=True, text=True)
    if check and result.returncode:
        raise RuntimeError(
            f"psql failed ({result.returncode})\nstdout: {result.stdout}\nstderr: {result.stderr}"
        )
    return result


def psql_command(container: str, database: str):
    return [
        "docker", "exec", "-i", container, "psql", "-U", "postgres",
        "-d", database, "-v", "ON_ERROR_STOP=1", "-q", "-tA",
    ]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--container", default="gfspg")
    parser.add_argument("--db", default="gf3")
    args = parser.parse_args()

    setup = f"""
    begin;
    insert into public.customers (id, code, name, op_letter)
    values ('{CUSTOMER_ID}', 'CONC_RET_CUS', 'Concurrent return QA', 'Q');

    insert into public.employees
      (id, code, full_name, job_title, department, employment_type, phone, status)
    values ('{EMPLOYEE_ID}', 'CONC_RET_EMP', 'Concurrent QA worker',
            'خياط', 'الإنتاج', 'worker', '01000000002', 'active');

    insert into public.production_orders
      (id, code, customer_id, model, unit_price, quantity, order_date, status, created_by)
    values ('{ORDER_ID}', 'CONC_RET_PO', '{CUSTOMER_ID}', 'Concurrent return test',
            100, 10, current_date, 'open', '{ADMIN_ID}');

    insert into public.production_order_stages
      (order_id, seq, stage_code, name_ar, rate, depends_on)
    values ('{ORDER_ID}', 1, 'finish', 'التشطيب', 0, '{{}}');

    insert into public.bundles
      (id, order_id, op_code, quantity, color, size, status, created_by)
    values ('{BUNDLE_ID}', '{ORDER_ID}', 'CONC_RET_BND', 10, 'Navy', 'M',
            'done', '{ADMIN_ID}');

    insert into public.work_assignments
      (id, bundle_id, stage_code, employee_id, quantity, rate, status, created_by)
    values ('{ASSIGNMENT_ID}', '{BUNDLE_ID}', 'finish', '{EMPLOYEE_ID}', 10, 0,
            'open', '{ADMIN_ID}');

    insert into public.work_receipts
      (id, assignment_id, accepted, rejected, rework, amount, receipt_date, created_by)
    values ('{RECEIPT_ID}', '{ASSIGNMENT_ID}', 10, 0, 0, 0, current_date, '{ADMIN_ID}');

    update public.work_assignments set status='received' where id='{ASSIGNMENT_ID}';

    insert into public.deliveries
      (id, order_id, code, quantity, delivery_date, unit_price, notes, created_by)
    values ('{DELIVERY_ID}', '{ORDER_ID}', 'CONC_RET_DLV', 10,
            current_date, 100, 'isolated concurrency test', '{ADMIN_ID}');

    insert into public.delivery_lines
      (id, delivery_id, color, size, quantity, legacy_unallocated)
    values ('{DELIVERY_LINE_ID}', '{DELIVERY_ID}', 'Navy', 'M', 10, false);
    commit;
    """
    docker_psql(args.container, args.db, setup)

    claims = f"{{\"sub\":\"{ADMIN_ID}\",\"role\":\"authenticated\"}}"
    first_sql = f"""
    begin;
    -- Hold the same parent-order row that the RPC locks, then let the second
    -- session queue behind it before this first return commits.
    select id from public.production_orders where id='{ORDER_ID}' for update;
    select pg_sleep(1.5);
    set local request.jwt.claims = '{claims}';
    set local role authenticated;
    select public.rpc_create_customer_return(
      '{DELIVERY_ID}',
      jsonb_build_array(jsonb_build_object(
        'delivery_line_id', '{DELIVERY_LINE_ID}',
        'quantity', 7, 'reason', 'concurrent return A', 'disposition', 'scrap')),
      current_date, 'race A', 'concurrent_return_A');
    commit;
    """
    second_sql = f"""
    begin;
    set local request.jwt.claims = '{claims}';
    set local role authenticated;
    select public.rpc_create_customer_return(
      '{DELIVERY_ID}',
      jsonb_build_array(jsonb_build_object(
        'delivery_line_id', '{DELIVERY_LINE_ID}',
        'quantity', 7, 'reason', 'concurrent return B', 'disposition', 'scrap')),
      current_date, 'race B', 'concurrent_return_B');
    commit;
    """

    command = psql_command(args.container, args.db)
    first = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                             stderr=subprocess.PIPE, text=True)
    assert first.stdin is not None
    first.stdin.write(first_sql)
    first.stdin.close()
    first.stdin = None

    # Wait until psql has returned the locked row; this proves session A holds
    # the parent-order lock before session B is started.
    assert first.stdout is not None
    ready, _, _ = select.select([first.stdout], [], [], 5)
    if not ready:
        first.kill()
        raise RuntimeError("first session did not acquire the production-order lock")
    locked_id = first.stdout.readline().strip()
    if locked_id != ORDER_ID:
        first.kill()
        raise RuntimeError(f"unexpected lock marker from first session: {locked_id!r}")

    second_started = time.monotonic()
    second = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, text=True)
    second_out, second_err = second.communicate(second_sql, timeout=15)
    second_elapsed = time.monotonic() - second_started

    first_out, first_err = first.communicate(timeout=15)
    if first.returncode != 0:
        raise RuntimeError(f"first return should succeed\n{first_out}\n{first_err}")
    if second.returncode == 0:
        raise RuntimeError("second concurrent return unexpectedly succeeded")
    if "unreturned quantity on the original delivery line" not in second_err.lower():
        raise RuntimeError(f"second return failed for an unexpected reason\n{second_out}\n{second_err}")
    if second_elapsed < 0.8:
        raise RuntimeError(f"second session did not wait on the order lock ({second_elapsed:.2f}s)")

    result = docker_psql(
        args.container,
        args.db,
        f"""
        select coalesce(sum(rl.quantity), 0)::integer::text || ':' ||
               count(distinct cr.id)::text
          from public.customer_returns cr
          join public.customer_return_lines rl on rl.return_id=cr.id
         where cr.order_id='{ORDER_ID}' and cr.status='active';
        """,
    )
    if result.stdout.strip() != "7:1":
        raise RuntimeError(f"expected one active 7-piece return, got {result.stdout.strip()}")

    print("Concurrent return race passed: first request committed 7; second waited and was rejected; total active return = 7/10.")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:  # CI must report the actual race failure.
        print(f"CONCURRENT RETURN TEST FAILED: {exc}", file=sys.stderr)
        raise SystemExit(1)
