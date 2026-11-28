#!/usr/bin/env python3
"""Guard: every database object the UI names must exist in the built schema.

The UI calls views, tables and RPCs by name. Nothing type-checks those names, so
a rename in a migration silently breaks a screen at runtime. This walks the
mapping tables in preview/db.js and every rpc(...) call in preview/app.js, then
checks each name against a freshly built database.

Exit code 1 lists every name that resolves to nothing.

    python3 tools/check_ui_contract.py [--db gf3] [--container gfspg]
"""
import argparse
import re
import subprocess
import os
import sys

# Resolved from this file, not hardcoded: CI checks out the repo somewhere
# else and a fixed path made both guards fail before they read anything.
from app_source import app_js_text

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def psql(container, db, query, host=None, port=None):
    """Run a query against the throwaway database.

    CI has the server in a container, so it execs psql inside it. A local run
    has the server on the host, so it calls psql directly instead.
    """
    cmd = (["psql", "-h", host, "-p", str(port), "-U", "postgres", "-d", db, "-tAc", query]
           if host else
           ["docker", "exec", container, "psql", "-U", "postgres", "-d", db, "-tAc", query])
    out = subprocess.run(cmd, capture_output=True, text=True)
    if out.returncode != 0:
        raise SystemExit("psql failed: " + out.stderr.strip())
    return set(out.stdout.split())


def block(source, start_marker, end_marker):
    """The text between two markers, or '' when the markers are absent."""
    if start_marker not in source:
        return ""
    tail = source.split(start_marker, 1)[1]
    return tail.split(end_marker, 1)[0] if end_marker in tail else tail


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--db", default="gf3")
    ap.add_argument("--container", default="gfspg")
    ap.add_argument("--host")
    ap.add_argument("--port", type=int)
    args = ap.parse_args()

    db_objects = psql(args.container, args.db, host=args.host, port=args.port, query=
                      "select table_name from information_schema.views "
                      "where table_schema='public' "
                      "union select table_name from information_schema.tables "
                      "where table_schema='public' "
                      "union select proname from pg_proc p "
                      "join pg_namespace n on n.oid = p.pronamespace "
                      "where n.nspname='public'")

    dbjs = open(f"{ROOT}/preview/db.js", encoding="utf-8").read()
    appjs = app_js_text()

    # view('x') / table('x') go through these two maps, so the targets are what
    # must exist — not the friendly keys the screens use.
    view_targets = set(re.findall(r":\s*'([a-z_][a-z_0-9]*)',",
                                  block(dbjs, "const VIEWS", "};")))
    table_entries = set(re.findall(r"'([a-z_][a-z_0-9]*)'",
                                   block(dbjs, "const TABLES", "]);")))

    # rpc('x') is resolvable when x is implemented, aliased, or deliberately
    # marked as not part of the system. The name does not always sit in the
    # call: `rpc(isReturn ? 'a' : 'b')` and `voidWithReason('rpc_void_x', …)`
    # both reach a function from a literal elsewhere in the expression, so
    # take every rpc_* literal in the file rather than trying to parse calls.
    aliases = dict(re.findall(r"(rpc_[a-z_0-9]+):\s*'(rpc_[a-z_0-9]+)'",
                              block(dbjs, "const RPC_ALIASES", "};")))
    not_system = set(re.findall(r"(rpc_[a-z_0-9]+):\s*'",
                                block(dbjs, "const NOT_IN_SYSTEM", "};")))
    called = set(re.findall(r"'(rpc_[a-z_0-9]+)'", appjs))

    problems = []
    for name in sorted(view_targets - db_objects):
        problems.append(f"view target missing from database: {name}")
    for name in sorted(table_entries - db_objects):
        problems.append(f"table entry missing from database: {name}")
    for name in sorted(set(aliases.values()) - db_objects):
        problems.append(f"alias points at a missing function: {name}")
    for name in sorted(called - db_objects - set(aliases) - not_system):
        problems.append(f"UI calls an RPC that does not exist: {name}")

    # NOT_IN_SYSTEM turns a button into a plain Arabic message instead of a
    # 404. The excuse only holds while the function is genuinely absent, so a
    # shipped implementation must not stay blocked, and a block nobody calls
    # is just stale text.
    for name in sorted(not_system & db_objects):
        problems.append(f"RPC is blocked in db.js but exists in the database: {name}")
    for name in sorted(not_system - called):
        problems.append(f"db.js blocks an RPC nothing calls: {name}")

    if problems:
        print("UI contract broken:")
        for p in problems:
            print("  " + p)
        return 1

    print(f"UI contract ok — {len(view_targets)} views, {len(table_entries)} tables, "
          f"{len(called)} RPC calls all resolve")

    # A blocked RPC still called from a screen is a button that can only fail.
    # That is a product decision (hide the button or implement the call), so it
    # is reported rather than failed — but silence is how these went unnoticed.
    dead = sorted(not_system & called)
    if dead:
        excuses = dict(re.findall(r"(rpc_[a-z_0-9]+):\s*'([^']*)'",
                                  block(dbjs, "const NOT_IN_SYSTEM", "};")))
        print(f"\n{len(dead)} blocked RPCs are still reachable from a screen:")
        for name in dead:
            print(f"  {name} — {excuses.get(name, '')}")
        print("Each one shows an error when the operator presses it, never a result.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
