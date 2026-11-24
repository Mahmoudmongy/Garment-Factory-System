#!/usr/bin/env python3
"""Guard: every column a PostgREST select asks for must exist on that relation.

check_view_columns.py follows what the screens *read* (`r.accepted_qty`). This
follows what the client *requests* in the query string, which is a different
failure mode and was invisible to every other gate:

    rest('roles?select=code,name_ar,is_superuser')

`roles.id` was missing from that select, so `byRole[r.id]` was always undefined
and every role came back with an empty permission list — for every user, on
every screen, while the sidebar printed "مستخدم" for the administrator. No
error: PostgREST simply omits a column that was not asked for, exactly as it
omits one that does not exist.

Two rules, both read from the migrated schema rather than from a list:

  * every select item names a real column on that table or view;
  * a relation whose primary key is a single column must have that column in
    the select, because the client keys maps and joins on it.

The second rule is the one that would have caught the bug. Composite-key
tables are exempt: their identity is the tuple, and the query usually pins the
remaining key columns in the filter (`user_roles?profile_id=eq.…`), so demanding
every key column would raise an alarm on correct code — and a guard that cries
wolf gets ignored, which is the same as not having it.

    python3 tools/check_select_columns.py --db gf3 --container gfspg
    python3 tools/check_select_columns.py --host 127.0.0.1 --port 5432 --db gf_live
"""
import argparse
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# `rest('relation?query')` and its template-literal form, in db.js only: the
# screens go through view()/table(), whose columns check_view_columns covers.
CALL = re.compile(r"rest\(\s*(?:'([^']*)'|`([^`]*)`)")

# A select item: a bare column, an alias over a column, or an embedded
# resource with its own nested select. Spreads and aggregates are skipped.
EMBED = re.compile(r"([a-z_][a-z_0-9]*)\((.*)\)", re.S)
COLUMN = re.compile(r"^[a-z_][a-z_0-9]*$")

# Items that are PostgREST syntax, not columns.
SYNTAX = {"*", "count"}


def psql(container, db, query, host=None, port=None):
    """Query through docker exec (CI) or a direct connection (a local server).

    PGPASSWORD is the caller's business; without it psql blocks on a prompt and
    a background run hangs with an empty log, which looks like a pass.
    """
    cmd = (["psql", "-h", host, "-p", str(port or 5432), "-U", "postgres", "-d", db, "-tAc", query]
           if host else
           ["docker", "exec", container, "psql", "-U", "postgres", "-d", db, "-tAc", query])
    out = subprocess.run(cmd, capture_output=True, text=True)
    if out.returncode != 0:
        raise SystemExit("psql failed: " + out.stderr.strip())
    return out.stdout


def parse_columns(raw):
    """{"table": {"id", ...}, ...} for every public table and view."""
    cols = {}
    for line in raw.split():
        name, column = line.split(".", 1)
        cols.setdefault(name, set()).add(column)
    return cols


def parse_pkeys(raw):
    """{table: pk} for relations whose primary key is a single NOT NULL column."""
    pkeys = {}
    for line in raw.split():
        name, column = line.split(".", 1)
        pkeys[name] = column
    return pkeys


def split_top_level(items):
    """Split a select list on commas that are not inside parentheses."""
    out, depth, buf = [], 0, []
    for ch in items:
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
        if ch == "," and depth == 0:
            out.append("".join(buf))
            buf = []
        else:
            buf.append(ch)
    if buf:
        out.append("".join(buf))
    return [x.strip() for x in out if x.strip()]


def select_of(path):
    """The select parameter of a PostgREST path, decoded enough to read."""
    query = path.split("?", 1)[1] if "?" in path else ""
    for part in query.split("&"):
        if part.startswith("select="):
            return part.split("=", 1)[1]
    return ""


def relation_of(path):
    return path.split("?", 1)[0]


def analyse(path, cols, pkeys):
    """Problems with one rest() path; empty when every column resolves."""
    relation = relation_of(path)
    select = select_of(path)
    if not select or relation not in cols:
        # An unknown relation is check_ui_contract's job, not this one's.
        return []
    problems = []
    _walk(relation, select, cols, pkeys, problems)
    return problems


def _walk(relation, select, cols, pkeys, problems, parent="", embed=False):
    here = f"{parent}.{relation}" if parent else relation
    known = cols.get(relation)
    if known is None:
        return
    for item in split_top_level(select):
        if item in SYNTAX:
            continue
        found = EMBED.match(item)
        if found:
            child, nested = found.group(1), found.group(2)
            if child in cols:
                _walk(child, nested, cols, pkeys, problems, here, True)
            continue
        column = item.split(":", 1)[0].strip()
        if column in known:
            continue
        problems.append(f"{here} has no column '{column}' (asked as {item})")
    # Keyed by a single column: the client uses that column as the map key or
    # the join key, so leaving it out turns every lookup into `undefined`.
    pkey = pkeys.get(relation)
    if pkey and not _keys_on(pkey, select):
        problems.append(f"{here} is selected without its primary key '{pkey}', "
                        f"so a lookup built on it is always undefined")


def _keys_on(pkey, select):
    for item in split_top_level(select):
        if item.split(":", 1)[0].strip() == pkey:
            return True
    return False


def rest_paths(dbjs):
    """Every rest() path in db.js, with the line number it came from."""
    out = []
    for m in CALL.finditer(dbjs):
        path = m.group(1) if m.group(1) is not None else m.group(2)
        if path:
            out.append((dbjs.count("\n", 0, m.start()) + 1, path))
    return out


SELF_TEST_CASES = [
    # The bug itself: an embedded role select without its primary key.
    ("roles?select=code,name_ar,is_superuser", "without its primary key 'id'"),
    # A plain select naming a column the table does not have.
    ("permissions?select=key,module,missing_ar", "has no column 'missing_ar'"),
    # Alias over a real column must resolve on the alias target.
    ("role_permissions?select=role_id,permission_key", None),
    # Nested embed keyed correctly must stay quiet.
    ("user_roles?select=role_id,roles(id,code)", None),
]


def self_test():
    """Prove the checker still sees a missing column, so a regression is loud.

    A guard that silently stops matching prints the same message as a clean
    repo, which is how a broken allowlist once shipped a dead screen.
    """
    cols = {
        "roles": {"id", "code", "name_ar", "is_superuser"},
        "permissions": {"key", "module", "description_ar"},
        "role_permissions": {"role_id", "permission_key"},
        "user_roles": {"profile_id", "role_id"},
    }
    pkeys = {"roles": "id", "permissions": "key"}
    failures = 0
    for index, (path, expected) in enumerate(SELF_TEST_CASES, 1):
        problems = analyse(path, cols, pkeys)
        got = " | ".join(problems)
        if expected is None:
            ok = not problems
        else:
            ok = any(expected in p for p in problems)
        print(f"   {'ok  ' if ok else 'FAIL'} case {index}: {path}"
              + ("" if ok else f"\n        wanted {expected!r}, got {got!r}"))
        failures += not ok
    return failures


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--db", default="gf3")
    ap.add_argument("--container", default="gfspg")
    ap.add_argument("--host", default=None, help="connect directly instead of via docker exec")
    ap.add_argument("--port", type=int, default=None)
    ap.add_argument("--self-test", action="store_true",
                    help="check the checker itself, without a database")
    args = ap.parse_args()

    if args.self_test:
        failures = self_test()
        if failures:
            print(f"\nSELF TEST: {failures} case(s) failed")
            return 1
        print("SELF TEST: every known select shape resolves")
        return 0

    dbjs = open(f"{ROOT}/preview/db.js", encoding="utf-8").read()
    paths = rest_paths(dbjs)
    if not paths:
        raise SystemExit("no rest() calls found — the analysis is broken, "
                         "which is not the same as the UI being clean")

    readable = sorted({relation_of(p) for _, p in paths})
    names = ",".join(f"'{t}'" for t in readable)
    cols = parse_columns(psql(
        args.container, args.db,
        "select table_name || '.' || column_name from information_schema.columns "
        f"where table_schema='public' and table_name in ({names})",
        args.host, args.port))
    pkeys = parse_pkeys(psql(
        args.container, args.db,
        "select c.conrelid::regclass::text || '.' || a.attname "
        "from pg_constraint c join pg_attribute a "
        "on a.attrelid = c.conrelid and a.attnum = c.conkey[1] "
        "where c.contype = 'p' and c.connamespace = 'public'::regnamespace "
        "and a.attnotnull and array_length(c.conkey, 1) = 1 "
        f"and c.conrelid::regclass::text in ({names})",
        args.host, args.port))

    problems = []
    for line, path in paths:
        for problem in analyse(path, cols, pkeys):
            problems.append(f"db.js:{line}  {path}\n    {problem}")

    if problems:
        print("The client asks PostgREST for columns the database does not have:")
        for p in problems:
            print("  " + p)
        return 1

    print(f"Select columns ok — {len(paths)} rest() calls over "
          f"{len(readable)} relations, every column resolves")
    return 0


if __name__ == "__main__":
    sys.exit(main())
