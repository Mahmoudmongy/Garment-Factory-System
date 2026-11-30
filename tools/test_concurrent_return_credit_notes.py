#!/usr/bin/env python3
"""Prove concurrent return-credit approvals cannot credit the same quantity twice."""
from __future__ import annotations

import argparse
import select
import subprocess
import sys
import time

ADMIN_ID = "11111111-1111-1111-1111-111111111111"
CUSTOMER_ID = "e1000000-0000-0000-0000-000000000001"
ORDER_ID = "e2000000-0000-0000-0000-000000000001"
DELIVERY_ID = "e3000000-0000-0000-0000-000000000001"
DELIVERY_LINE_ID = "e4000000-0000-0000-0000-000000000001"
RETURN_ID = "e5000000-0000-0000-0000-000000000001"
RETURN_LINE_ID = "e6000000-0000-0000-0000-000000000001"


def psql_command(container: str, database: str):
    return [
        "docker", "exec", "-i", container, "psql", "-U", "postgres",
        "-d", database, "-v", "ON_ERROR_STOP=1", "-q", "-tA",
    ]


def docker_psql(container: str, database: str, sql: str):
    result = subprocess.run(psql_command(container, database), input=sql,
                            capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError(
            f"psql failed ({result.returncode})\nstdout: {result.stdout}\nstderr: {result.stderr}"
        )
    return result


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--container", default="gfspg")
    parser.add_argument("--db", default="gf3")
    args = parser.parse_args()

    setup = f"""
    begin;
    insert into public.customers (id, code, name, op_letter)
    values ('{CUSTOMER_ID}', 'CONC_RETCR_CUS', 'Concurrent return-credit QA', 'Z');

    insert into public.production_orders
      (id, code, customer_id, model, unit_price, quantity, order_date, status, created_by)
    values ('{ORDER_ID}', 'CONC_RETCR_PO', '{CUSTOMER_ID}', 'Concurrent credit test',
            100, 5, current_date, 'open', '{ADMIN_ID}');

    insert into public.deliveries
      (id, order_id, code, quantity, delivery_date, unit_price, created_by)
    values ('{DELIVERY_ID}', '{ORDER_ID}', 'CONC_RETCR_DLV', 5,
            current_date, 100, '{ADMIN_ID}');

    insert into public.delivery_lines
      (id, delivery_id, color, size, quantity)
    values ('{DELIVERY_LINE_ID}', '{DELIVERY_ID}', 'Black', 'M', 5);

    insert into public.customer_returns
      (id, code, order_id, delivery_id, returned_on, created_by)
    values ('{RETURN_ID}', 'CONC_RETCR_RET', '{ORDER_ID}', '{DELIVERY_ID}',
            current_date, '{ADMIN_ID}');

    insert into public.customer_return_lines
      (id, return_id, delivery_line_id, color, size, quantity, reason, disposition)
    values ('{RETURN_LINE_ID}', '{RETURN_ID}', '{DELIVERY_LINE_ID}',
            'Black', 'M', 5, 'concurrent credit test', 'scrap');
    commit;
    """
    docker_psql(args.container, args.db, setup)

    claims = f'{{"sub":"{ADMIN_ID}","role":"authenticated"}}'
    lines = f"""'[{{"return_line_id":"{RETURN_LINE_ID}","quantity":4}}]'::jsonb"""
    first_sql = f"""
    begin;
    -- Hold the parent-order lock before the RPC. Session B must queue behind it.
    select id from public.production_orders where id='{ORDER_ID}' for update;
    select pg_sleep(1.5);
    set local request.jwt.claims = '{claims}';
    set local role authenticated;
    select public.rpc_create_return_credit_note(
      '{RETURN_ID}', {lines}, 'concurrent approval A', current_date, 'concurrent_ret_credit_A');
    commit;
    """
    second_sql = f"""
    begin;
    set local request.jwt.claims = '{claims}';
    set local role authenticated;
    select public.rpc_create_return_credit_note(
      '{RETURN_ID}', {lines}, 'concurrent approval B', current_date, 'concurrent_ret_credit_B');
    commit;
    """

    command = psql_command(args.container, args.db)
    first = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                             stderr=subprocess.PIPE, text=True)
    assert first.stdin is not None
    first.stdin.write(first_sql)
    first.stdin.close()
    first.stdin = None

    assert first.stdout is not None
    ready, _, _ = select.select([first.stdout], [], [], 5)
    if not ready:
        first.kill()
        raise RuntimeError("first session did not acquire the order lock")
    marker = first.stdout.readline().strip()
    if marker != ORDER_ID:
        first.kill()
        raise RuntimeError(f"unexpected order lock marker: {marker!r}")

    started = time.monotonic()
    second = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, text=True)
    second_out, second_err = second.communicate(second_sql, timeout=15)
    elapsed = time.monotonic() - started
    first_out, first_err = first.communicate(timeout=15)

    if first.returncode != 0:
        raise RuntimeError(f"first approval should succeed\n{first_out}\n{first_err}")
    if second.returncode == 0:
        raise RuntimeError("second concurrent approval unexpectedly succeeded")
    if "uncredited quantity" not in second_err.lower():
        raise RuntimeError(f"second approval failed for an unexpected reason\n{second_out}\n{second_err}")
    if elapsed < 0.8:
        raise RuntimeError(f"second session did not wait on the order lock ({elapsed:.2f}s)")

    result = docker_psql(args.container, args.db, f"""
      select coalesce(sum(crcl.quantity), 0)::integer::text || ':' ||
             count(distinct crcl.credit_note_id)::text || ':' ||
             coalesce(sum(crcl.amount), 0)::numeric(14,2)::text
        from public.customer_return_credit_lines crcl
        join public.credit_notes cn on cn.id=crcl.credit_note_id and cn.status='active'
       where crcl.return_line_id='{RETURN_LINE_ID}';
    """)
    if result.stdout.strip() != "4:1:400.00":
        raise RuntimeError(f"expected one active 4-piece / 400 credit, got {result.stdout.strip()}")

    print("Concurrent return-credit test passed: first 4-piece approval committed; second waited and was rejected; active credited quantity = 4/5.")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        print(f"CONCURRENT RETURN-CREDIT TEST FAILED: {exc}", file=sys.stderr)
        raise SystemExit(1)
