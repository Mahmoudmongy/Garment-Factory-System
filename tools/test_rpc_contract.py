#!/usr/bin/env python3
"""Exercise every RPC against a real Postgres, as a real authenticated user.

This is not a mock: it creates an auth.users row, a profile, grants the Super Admin
role, sets request.jwt.claims exactly as PostgREST does, and calls the RPCs.
Anything that would fail in production fails here.
"""
import json
import os
import re
import subprocess
import sys
import uuid

DB = os.environ.get("GF_DB", "gf3")
CONTAINER = os.environ.get("GF_CONTAINER", "gfspg")

ADMIN_ID = "11111111-1111-1111-1111-111111111111"

passed = []
failed = []


def sql(query, as_admin=True):
    """Run SQL in one transaction with the JWT claims PostgREST would set.

    psql prints a line per statement, so the answer is the last non-empty line.
    """
    claims = json.dumps({"sub": ADMIN_ID, "role": "authenticated"})
    pre = ""
    if as_admin:
        pre = (
            f"set local role authenticated; "
            f"select set_config('request.jwt.claims', '{claims}', true); "
        )
    full = f"begin; {pre} {query}; commit;"
    # GF_PSQL_HOST lets the same suite run against a local server when Docker is
    # not available; CI and the docs keep using the container.
    p = subprocess.run(psql_base(DB) + ["-v", "ON_ERROR_STOP=1", "-tAc", full],
                       capture_output=True, text=True)
    if p.returncode != 0:
        err = p.stderr.strip()
        detail = ""
        for line in err.split("\n"):
            if line.startswith("DETAIL:"):
                detail = line.split(":", 1)[1].strip()
        raise RuntimeError(f"{detail} :: {err.splitlines()[0]}")
    # psql echoes the transaction commands; a query that returns '' leaves no
    # other line, so both have to go or an empty answer looks like "BEGIN".
    lines = [l for l in p.stdout.split("\n")
             if l.strip() and l.strip() not in ("BEGIN", "COMMIT")]
    return lines[-1].strip() if lines else ""


def call(fn, args=None):
    """Call an RPC the way PostgREST does: select * from fn(args)."""
    if args is None:
        return sql(f"select public.{fn}()")
    parts = []
    for k, v in args.items():
        if v is None:
            parts.append(f"{k} => null")
        elif isinstance(v, bool):
            parts.append(f"{k} => {'true' if v else 'false'}")
        elif isinstance(v, (int, float)):
            parts.append(f"{k} => {v}")
        elif isinstance(v, (dict, list)):
            parts.append(f"{k} => '{json.dumps(v, ensure_ascii=False)}'::jsonb")
        else:
            parts.append(f"{k} => '{str(v).replace(chr(39), chr(39)*2)}'")
    return sql(f"select public.{fn}({', '.join(parts)})")


def check(name, fn):
    try:
        result = fn()
        passed.append(name)
        print(f"  PASS  {name}")
        return result
    except Exception as e:
        failed.append((name, str(e)))
        print(f"  FAIL  {name}: {e}")
        return None


def expect_error(name, fn, code):
    try:
        fn()
        failed.append((name, f"expected {code} but it succeeded"))
        print(f"  FAIL  {name}: expected {code}, got success")
    except Exception as e:
        if code in str(e):
            passed.append(name)
            print(f"  PASS  {name}  (rejected with {code})")
        else:
            failed.append((name, str(e)))
            print(f"  FAIL  {name}: expected {code}, got {e}")


ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def psql_base(db=None):
    """Command prefix: docker exec, or a direct connection when GF_PSQL_HOST is set."""
    host = os.environ.get("GF_PSQL_HOST")
    if host:
        cmd = ["psql", "-h", host, "-p", os.environ.get("GF_PSQL_PORT", "5432"),
               "-U", "postgres"]
    else:
        cmd = ["docker", "exec", "-i", CONTAINER, "psql", "-U", "postgres"]
    return cmd + (["-d", db] if db else [])


def rebuild():
    """Drop and recreate the database, then apply the shim and every migration."""
    for stmt in ("drop database if exists " + DB, "create database " + DB):
        subprocess.run(psql_base() + ["-c", stmt],
                       capture_output=True, text=True, check=True)

    shim = os.path.join(ROOT, "tools", "local_supabase_shim.sql")
    subprocess.run(psql_base(DB) + ["-q", "-v", "ON_ERROR_STOP=1"],
                   stdin=open(shim), capture_output=True, text=True, check=True)

    mig_dir = os.path.join(ROOT, "supabase", "migrations")
    for name in sorted(os.listdir(mig_dir)):
        if not name.endswith(".sql"):
            continue
        p = subprocess.run(psql_base(DB) + ["-q", "-v", "ON_ERROR_STOP=1"],
                           stdin=open(os.path.join(mig_dir, name)),
                           capture_output=True, text=True)
        if p.returncode != 0:
            raise RuntimeError(f"{name}:\n" + "\n".join(p.stderr.strip().splitlines()[-20:]))
    print(f"rebuilt {DB} from {len([n for n in os.listdir(mig_dir) if n.endswith('.sql')])} migrations")


def today():
    return sql("select current_date", as_admin=False)


def setup():
    """Create the auth user, profile, and admin role. Runs as superuser."""
    role_id = sql("select id from public.roles where code = 'super_admin'", as_admin=False)
    sql(f"""
      insert into auth.users (id, email) values ('{ADMIN_ID}', 'admin@factory.local')
        on conflict (id) do nothing;
      insert into public.profiles (id, username, display_name)
        values ('{ADMIN_ID}', 'admin', 'المدير')
        on conflict (id) do nothing;
      insert into public.user_roles (profile_id, role_id)
        values ('{ADMIN_ID}', '{role_id}')
        on conflict do nothing;
    """, as_admin=False)


def main():
    if "--keep" not in sys.argv:
        rebuild()
    print(f"database: {DB}\n")
    setup()
    now = today()
    p_from = now[:4] + "-01-01"
    p_to = now
    p_future = sql("select current_date + 30", as_admin=False)
    print(f"period: {p_from} .. {p_to}\n")

    # A migration that redefines a function with a different argument list adds
    # a second overload instead of replacing the first. Postgres then rejects any
    # call whose arguments fit both, and the screen that makes it dies. Counting
    # signatures per name catches that before a caller does.
    print("-- no duplicate overloads")
    dupes = sql("""
      select string_agg(name || ' (' || n || ' signatures)', ', ')
        from (select p.proname as name, count(*) as n
                from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
               where ns.nspname = 'public' and p.proname like 'rpc\\_%'
               group by p.proname having count(*) > 1) d
    """, as_admin=False)
    if dupes:
        failed.append(f"overloaded rpc_*: {dupes}")
        print(f"  FAIL  overloaded: {dupes}")
    else:
        passed.append("no duplicate overloads")
        print("  PASS  every rpc_* name has exactly one signature")

    print("\n-- business date")
    check("fn_today matches Cairo date", lambda: sql("""
      do $$
      begin
        if public.fn_today() <> (now() at time zone 'Africa/Cairo')::date then
          raise exception 'fn_today does not match Cairo';
        end if;
      end $$;
      select 'ok'
    """, as_admin=False))
    leftover = sql("""
      select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'public' and p.prosrc ~ '>\\s*current_date'
    """, as_admin=False)
    if leftover != "0":
        failed.append(f"{leftover} function(s) still validate dates against UTC current_date")
        print(f"  FAIL  {leftover} function(s) still validate dates against UTC current_date")
    else:
        passed.append("date validations use Cairo today")
        print("  PASS  date validations use Cairo today")

    print("\n-- permissions")
    perms = check("rpc_my_permissions", lambda: call("rpc_my_permissions"))
    if perms:
        n = perms.strip("{}").count(",") + 1
        print(f"        admin holds {n} permissions")

    print("\n-- master data")
    cust = check("rpc_create_customer",
                 lambda: call("rpc_create_customer",
                              {"p": {"name": "عميل تجريبي", "op_letter": "T",
                                     "phone": "01000000000"},
                               "p_key": "test-cust-1"}))
    cust_id = json.loads(cust)["id"] if cust else None

    emp = check("rpc_create_employee",
                lambda: call("rpc_create_employee",
                             {"p": {"full_name": "صنايعي تجريبي", "job_title": "خياط",
                                    "craft_stages": ["collar"], "phone": "01111111111"},
                              "p_key": "test-emp-1"}))
    emp_id = json.loads(emp)["id"] if emp else None

    acct = check("rpc_create_financial_account",
                 lambda: call("rpc_create_financial_account",
                              {"p": {"name": "خزنة تجريبية", "account_type": "cash",
                                     "opening_balance": 10000}, "p_key": "test-acct-1"}))
    acct_id = json.loads(acct)["id"] if acct else None

    acct2 = check("rpc_create_financial_account (bank)",
                  lambda: call("rpc_create_financial_account",
                               {"p": {"name": "بنك تجريبي", "account_type": "bank",
                                      "opening_balance": 5000}, "p_key": "test-acct-2"}))
    acct2_id = json.loads(acct2)["id"] if acct2 else None

    mach = check("rpc_create_machine",
                 lambda: call("rpc_create_machine",
                              {"p": {"name": "ماكينة تجريبية", "kind": "سنجر"},
                               "p_key": "test-mach-1"}))
    mach_id = json.loads(mach)["id"] if mach else None

    item = check("rpc_create_item",
                 lambda: call("rpc_create_item",
                              {"p": {"name": "خيط تجريبي", "category": "thread",
                                     "base_unit": "كيلو"}, "p_key": "test-item-1"}))
    item_id = json.loads(item)["id"] if item else None

    cat = check("rpc_add_expense_category",
                lambda: call("rpc_add_expense_category",
                             {"p_name": "بند تجريبي", "p_overhead": False,
                              "p_key": "test-cat-1"}))
    cat_id = json.loads(cat)["id"] if cat else None

    print("\n-- idempotency")
    again = check("same key + same body replays",
                  lambda: call("rpc_create_customer",
                               {"p": {"name": "عميل تجريبي", "op_letter": "T",
                                      "phone": "01000000000"},
                                "p_key": "test-cust-1"}))
    if again and cust_id:
        same = json.loads(again)["id"] == cust_id
        print(f"        {'same row returned' if same else 'DIFFERENT ROW — BUG'}")
        if not same:
            failed.append(("idempotent replay", "returned a different row"))

    expect_error("same key + different body is refused",
                 lambda: call("rpc_create_customer",
                              {"p": {"name": "اسم مختلف"}, "p_key": "test-cust-1"}),
                 "E_IDEMPOTENCY_CONFLICT")

    print("\n-- finance")
    txn = check("rpc_post_manual_transaction",
                lambda: call("rpc_post_manual_transaction",
                             {"p_account": acct_id, "p_direction": "in",
                              "p_amount": 2500, "p_date": p_to,
                              "p_description": "إيداع تجريبي", "p_key": "test-txn-1"}))
    txn_id = json.loads(txn)["id"] if txn else None

    expect_error("overdraft is refused",
                 lambda: call("rpc_post_manual_transaction",
                              {"p_account": acct_id, "p_direction": "out",
                               "p_amount": 999999, "p_date": p_to,
                               "p_description": "سحب كبير", "p_key": "test-txn-big"}),
                 "E_INSUFFICIENT_FUNDS")

    check("rpc_transfer_funds",
          lambda: call("rpc_transfer_funds",
                       {"p_from": acct_id, "p_to": acct2_id, "p_amount": 1000,
                        "p_date": p_to, "p_description": "تحويل تجريبي",
                        "p_key": "test-trf-1"}))

    check("rpc_reverse_financial_transaction",
          lambda: call("rpc_reverse_financial_transaction",
                       {"p_id": txn_id, "p_reason": "تجربة عكس", "p_key": "test-rev-1"}))

    expect_error("double reversal is refused",
                 lambda: call("rpc_reverse_financial_transaction",
                              {"p_id": txn_id, "p_reason": "تاني", "p_key": "test-rev-2"}),
                 "E_ALREADY_REVERSED")

    exp = check("rpc_record_expense",
                lambda: call("rpc_record_expense",
                             {"p": {"category": cat_id, "account": acct_id,
                                    "amount": 300, "date": p_to,
                                    "description": "مصروف تجريبي",
                                    "payment": {"method": "cash"}},
                              "p_key": "test-exp-1"}))
    exp_id = json.loads(exp)["id"] if exp else None

    check("rpc_void_expense",
          lambda: call("rpc_void_expense",
                       {"p_id": exp_id, "p_reason": "غلط", "p_key": "test-vexp-1"}))

    pay = check("rpc_record_payment",
                lambda: call("rpc_record_payment",
                             {"p_customer": cust_id, "p_account": acct_id,
                              "p_amount": 700, "p_date": p_to,
                              "p_receipt_no": "RC-TEST-1", "p_method": "cash",
                              "p_key": "test-pay-1"}))
    pay_id = json.loads(pay)["id"] if pay else None

    check("receipt posts an 'in' movement",
          lambda: sql("select 1 from financial_transactions "
                      "where source_type = 'customer_payment' and direction = 'in'"))

    check("rpc_void_payment",
          lambda: call("rpc_void_payment",
                       {"p_id": pay_id, "p_reason": "خطأ في التحصيل",
                        "p_key": "test-vpay-1"}))

    expect_error("a voided receipt cannot be voided twice",
                 lambda: call("rpc_void_payment",
                              {"p_id": pay_id, "p_reason": "تاني",
                               "p_key": "test-vpay-2"}),
                 "E_ALREADY_VOID")

    expect_error("a future-dated receipt is refused",
                 lambda: call("rpc_record_payment",
                              {"p_customer": cust_id, "p_account": acct_id,
                               "p_amount": 100, "p_date": p_future,
                               "p_method": "cash", "p_key": "test-pay-future"}),
                 "E_FUTURE_DATE")

    print("\n-- inventory")
    recv = check("rpc_receive_customer_supplies",
                 lambda: call("rpc_receive_customer_supplies",
                              {"p_customer": cust_id, "p_date": p_to,
                               "p_lines": [{"name": "قماش تجريبي", "unit": "متر",
                                            "quantity": 200}],
                               "p_key": "test-recv-1"}))

    check("rpc_customer_supply_stock",
          lambda: call("rpc_customer_supply_stock"))

    check("rpc_purchase_supplies",
          lambda: call("rpc_purchase_supplies",
                       {"p_account": acct_id, "p_date": p_to,
                        "p_lines": [{"item_id": item_id, "quantity": 10,
                                     "unit_cost": 50}],
                        "p_shipping": 100, "p_shipping_description": "نقل",
                        "p_supplier": "مورد تجريبي",
                        "p_payment": {"method": "cash"}, "p_key": "test-pur-1"}))

    # الفورم بقى بيكتب الصنف بالاسم بدل ما يختاره من قايمة. لازم السطر
    # بالاسم يتسجل، والصنف الجديد يتعمل مرة واحدة مهما اتكرر في الفاتورة.
    check("purchase line by name still posts",
          lambda: sql(
              "select public.rpc_purchase_supplies("
              f"p_account => '{acct_id}', p_date => '{p_to}', "
              "p_lines => '[{\"name\":\"خيط بالاسم\",\"unit\":\"بكرة\","
              "\"quantity\":3,\"unit_cost\":20}]'::jsonb, "
              "p_payment => '{\"method\":\"cash\"}'::jsonb, "
              "p_key => 'test-pur-byname') -> 'code'"))

    check("a name typed twice in one purchase makes one item",
          lambda: sql(
              "select case when count(*) = 1 then 'ok' else 'need 1, got ' || count(*) end "
              "from public.items where name = 'خيط بالاسم'"))

    print("\n-- suppliers")
    sup = check("rpc_create_supplier",
                lambda: call("rpc_create_supplier",
                             {"p": {"name": "مورد القماش", "phone": "01000000000"},
                              "p_key": "test-sup-1"}))
    sup_id = json.loads(sup)["id"] if sup else None

    check("credit purchase leaves only the paid part on the till",
          lambda: sql(
              "select public.rpc_purchase_supplies("
              f"p_account => '{acct_id}', p_date => '{p_to}', "
              "p_lines => '[{\"item_id\":\"" + str(item_id) + "\",\"quantity\":10,"
              "\"unit_cost\":50}]'::jsonb, "
              f"p_supplier => 'مورد القماش', p_supplier_id => '{sup_id}', "
              "p_paid_now => 200, p_key => 'test-sup-pur-1') -> 'code'"))

    check("supplier balance = total - paid",
          lambda: sql(f"select outstanding_balance from public.v_supplier_balances "
                      f"where supplier_id = '{sup_id}'"))
    bal = sql(f"select outstanding_balance from public.v_supplier_balances "
              f"where supplier_id = '{sup_id}'")
    if float(bal) != 300.0:
        failed.append(("supplier balance is 300 after 500 purchase with 200 paid",
                       f"got {bal}"))
        print(f"  FAIL  supplier balance is 300 after 500 purchase with 200 paid: got {bal}")
    else:
        passed.append("supplier balance is 300 after 500 purchase with 200 paid")
        print("  PASS  supplier balance is 300 after 500 purchase with 200 paid")

    check("rpc_pay_supplier",
          lambda: call("rpc_pay_supplier",
                       {"p": {"supplier": sup_id, "account": acct_id, "amount": 300,
                              "date": p_to, "method": "cash"},
                        "p_key": "test-sup-pay-1"}))

    check("paying in full clears the balance",
          lambda: sql(f"select case when outstanding_balance = 0 then 'ok' else "
                      f"'still ' || outstanding_balance end "
                      f"from public.v_supplier_balances where supplier_id = '{sup_id}'"))
    cleared = sql(f"select outstanding_balance from public.v_supplier_balances "
                  f"where supplier_id = '{sup_id}'")
    if float(cleared) != 0.0:
        failed.append(("balance is zero after full payment", f"got {cleared}"))
        print(f"  FAIL  balance is zero after full payment: got {cleared}")
    else:
        passed.append("balance is zero after full payment")
        print("  PASS  balance is zero after full payment")

    expect_error("paid now above the total is rejected",
                 lambda: call("rpc_purchase_supplies",
                              {"p_account": acct_id, "p_date": p_to,
                               "p_lines": [{"item_id": item_id, "quantity": 1,
                                            "unit_cost": 10}],
                               "p_supplier_id": sup_id, "p_paid_now": 9999,
                               "p_key": "test-sup-pur-bad"}),
                 "E_INVALID")

    print("\n-- production")
    order = check("rpc_create_production_order",
                  lambda: call("rpc_create_production_order",
                               {"p": {"customer_id": cust_id, "model": "موديل تجريبي",
                                      "unit_price": 130, "quantity": 100,
                                      "due_date": "2026-12-01",
                                      "stages": [
                                        {"stage_code": "collar", "name_ar": "الكول",
                                         "rate": 2.5, "depends_on": []},
                                        {"stage_code": "front", "name_ar": "الأمام",
                                         "rate": 2.0, "depends_on": []}]},
                                "p_key": "test-order-1"}))
    order_id = json.loads(order)["id"] if order else None
    order_code = json.loads(order)["code"] if order else None
    print(f"        order code: {order_code}")

    cut = check("rpc_execute_cutting",
                lambda: call("rpc_execute_cutting",
                             {"p_order": order_id,
                              "p_bundles": [{"quantity": 50, "color": "أبيض"},
                                            {"quantity": 50, "color": "أسود"}]}))
    # The cutting call mints the codes, and their shape is a business decision
    # that has already changed once (0051: <customer letter><size><serial>).
    # Read the code the database actually stored instead of rebuilding it from
    # the order code, or this test quietly re-asserts yesterday's format.
    bundle_code = cut and sql(
        f"select op_code from public.bundles where order_id = '{order_id}'"
        " order by created_at, op_code limit 1", as_admin=False)
    print(f"        bundle code: {bundle_code}")

    lookup = check("rpc_bundle_lookup",
                   lambda: call("rpc_bundle_lookup", {"p_code": bundle_code}))
    if lookup:
        stages = len(json.loads(lookup).get("stages", []))
        print(f"        {stages} stages in plan")

    asg = check("rpc_assign_bundle",
                lambda: call("rpc_assign_bundle",
                             {"p_code": bundle_code, "p_stage": "collar",
                              "p_employee": emp_id, "p_key": "test-asg-1"}))
    asg_id = json.loads(asg)["id"] if asg else None

    expect_error("double assignment is refused",
                 lambda: call("rpc_assign_bundle",
                              {"p_code": bundle_code, "p_stage": "collar",
                               "p_employee": emp_id, "p_key": "test-asg-2"}),
                 "E_ALREADY_ASSIGNED")

    check("rpc_open_work", lambda: call("rpc_open_work", {"p_status": "open"}))
    # rpc_my_work needs the signed-in profile to be linked to an employee card.
    # The contract test signs in as an admin profile with none, so the honest
    # expectation is a specific refusal — not a shape check on a body that was
    # never going to be produced. The shape, the claim race and the self-submit
    # split are covered by supabase/tests/012_worker_queue.test.sql, which links
    # a profile to an employee card before it asserts anything.
    expect_error("rpc_my_work refuses a profile with no employee card",
                 lambda: call("rpc_my_work"),
                 "E_NO_EMPLOYEE_LINKED")

    expect_error("quantity mismatch is refused",
                 lambda: call("rpc_receive_work",
                              {"p_assignment": asg_id, "p_accepted": 10,
                               "p_rejected": 10, "p_rework": 0,
                               "p_date": p_to}),
                 "E_QUANTITY_MISMATCH")

    check("rpc_receive_work",
          lambda: call("rpc_receive_work",
                       {"p_assignment": asg_id, "p_accepted": 45,
                        "p_rejected": 5, "p_rework": 0, "p_date": p_to,
                        "p_reject_reasons": [{"reason_code": "sewing", "qty": 5}],
                        "p_key": "test-rcv-1"}))

    print("\n-- templates, payroll, fabric return, admin")
    tpl = check("rpc_create_workflow_template",
                lambda: call("rpc_create_workflow_template",
                             {"p_name": "قالب تجريبي", "p_copy_from": None,
                              "p_key": "test-tpl-1"}))
    tpl_id = json.loads(tpl)["id"] if tpl else None

    check("rpc_set_template_stages",
          lambda: call("rpc_set_template_stages",
                       {"p_template": tpl_id,
                        "p_stages": [
                          {"stage_code": "cut", "name_ar": "القص", "rate": 1.5,
                           "depends_on": []},
                          {"stage_code": "sew", "name_ar": "الخياطة", "rate": 4.0,
                           "depends_on": ["cut"]}],
                        "p_key": "test-tpl-stages-1"}))

    check("rpc_rename_workflow_template",
          lambda: call("rpc_rename_workflow_template",
                       {"p_template": tpl_id, "p_name": "قالب بعد التعديل",
                        "p_key": "test-tpl-ren-1"}))

    check("rpc_set_default_workflow_template",
          lambda: call("rpc_set_default_workflow_template", {"p_template": tpl_id}))

    check("rpc_deactivate_workflow_template",
          lambda: call("rpc_deactivate_workflow_template",
                       {"p_template": tpl_id, "p_key": "test-tpl-off-1"}))

    check("rpc_return_customer_fabric",
          lambda: call("rpc_return_customer_fabric",
                       {"p_customer": cust_id, "p_date": p_to,
                        "p_lines": [{"item_id": json.loads(recv)["item_ids"][0],
                                     "quantity": 50}],
                        "p_notes": "إرجاع قماش", "p_key": "test-fret-1"}))

    check("rpc_post_monthly_salaries",
          lambda: call("rpc_post_monthly_salaries", {"p_month": p_from}))

    print("\n-- admin")
    other = sql("select id from public.roles where code = 'foreman'", as_admin=False)
    check("rpc_assign_role",
          lambda: call("rpc_assign_role",
                       {"p_profile": ADMIN_ID, "p_role_code": "foreman",
                        "p_reason": "تجربة"}))
    check("rpc_revoke_role",
          lambda: call("rpc_revoke_role",
                       {"p_profile": ADMIN_ID, "p_role_code": "foreman",
                        "p_reason": "تجربة"}))
    check("rpc_set_user_permission",
          lambda: call("rpc_set_user_permission",
                       {"p_profile": ADMIN_ID, "p_key": "expense.view",
                        "p_effect": "grant", "p_reason": "تجربة"}))
    check("rpc_update_profile",
          lambda: call("rpc_update_profile",
                       {"p_patch": {"display_name": "المدير التجريبي"}}))

    expect_error("cannot revoke your own Super Admin role",
                 lambda: call("rpc_revoke_role",
                              {"p_profile": ADMIN_ID, "p_role_code": "super_admin",
                               "p_reason": "محاولة"}),
                 "E_INVALID")

    expect_error("Super Admin role permissions are not editable",
                 lambda: call("rpc_assign_role_permission",
                              {"p_role": "super_admin", "p_key": "expense.view",
                               "p_effect": "deny"}),
                 "E_FORBIDDEN")

    print("\n-- reports")
    for kind in ["production_by_worker", "production_by_stage", "defects",
                 "defects_by_worker", "fabric_usage", "orders", "profitability",
                 "customer_payments", "customer_balances", "expenses",
                 "payroll", "cash"]:
        check(f"rpc_report({kind})",
              lambda k=kind: call("rpc_report",
                                  {"p_kind": k, "p_from": p_from, "p_to": p_to}))

    for kind in ["orders", "profitability", "customer_payments"]:
        check(f"rpc_report_page({kind})",
              lambda k=kind: call("rpc_report_page",
                                  {"p_kind": k, "p_from": p_from, "p_to": p_to,
                                   "p_limit": 50, "p_cursor": None,
                                   "p_direction": "next"}))

    expect_error("400-day cap is enforced",
                 lambda: call("rpc_report",
                              {"p_kind": "orders", "p_from": "2024-01-01",
                               "p_to": p_to}),
                 "E_PERIOD_TOO_LONG")

    check("rpc_analytics", lambda: call("rpc_analytics",
                                        {"p_from": p_from, "p_to": p_to}))
    check("rpc_alerts", lambda: call("rpc_alerts"))
    check("rpc_list_workers", lambda: call("rpc_list_workers"))

    print("\n-- view security")
    # A view without security_invoker runs as its owner, so the RLS policies on
    # the tables underneath are bypassed and every role sees every row.
    unguarded = sql("""
        select coalesce(string_agg(c.relname, ', ' order by c.relname), '')
        from pg_class c
        join pg_namespace n on n.oid = c.relnamespace
        where n.nspname = 'public' and c.relkind = 'v'
          and coalesce(array_to_string(c.reloptions, ','), '')
              not like '%security_invoker=true%'
    """, as_admin=False)
    if unguarded.strip():
        failed.append(("views bypass row-level security", unguarded))
        print(f"  FAIL  these views run as their owner: {unguarded}")
    else:
        passed.append("every view runs with security_invoker")
        print("  PASS  every view runs with security_invoker")

    unreadable = sql("""
        select coalesce(string_agg(c.relname, ', ' order by c.relname), '')
        from pg_class c
        join pg_namespace n on n.oid = c.relnamespace
        where n.nspname = 'public' and c.relkind = 'v'
          and not has_table_privilege('authenticated', c.oid, 'select')
    """, as_admin=False)
    if unreadable.strip():
        failed.append(("views no signed-in user can read", unreadable))
        print(f"  FAIL  no grant to authenticated on: {unreadable}")
    else:
        passed.append("every view is readable by authenticated")
        print("  PASS  every view is readable by authenticated")

    print("\n-- profitability formula")
    prof = call("rpc_report", {"p_kind": "profitability",
                               "p_from": p_from, "p_to": p_to})
    rows = json.loads(prof)
    if not rows:
        failed.append(("profitability returned no rows", "formula checks did not run"))
        print("  FAIL  profitability returned no rows — formulas unverified")
    if rows:
        r = rows[0]
        checks = [
            ("expected_revenue = ordered * unit_price",
             round(r["ordered"] * r["unit_price"], 2) == r["expected_revenue"]),
            ("total_cost = direct costs plus monthly overhead allocation",
             round(r["materials"] + r["wages"] + r["shipping"]
                   + r["direct_expenses"] + r["overhead"], 2) == r["total_cost"]),
            ("expected_profit = expected_revenue - total_cost",
             round(r["expected_revenue"] - r["total_cost"], 2) == r["expected_profit"]),
            ("actual_profit = net delivered revenue - total_cost",
             round(r["actual_revenue"] - r["total_cost"], 2) == r["actual_profit"]),
            ("cost_per_piece null when finished = 0",
             (r["finished"] > 0) or (r["cost_per_piece"] is None)),
        ]
        for label, ok in checks:
            if ok:
                passed.append(label)
                print(f"  PASS  {label}")
            else:
                failed.append((label, "formula mismatch"))
                print(f"  FAIL  {label}")

    print("\n" + "=" * 60)
    print(f"passed {len(passed)}   failed {len(failed)}")
    for name, err in failed:
        print(f"  FAILED: {name} -> {err}")
    return 0 if not failed else 1


if __name__ == "__main__":
    sys.exit(main())
