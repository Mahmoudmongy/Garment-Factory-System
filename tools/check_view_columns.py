#!/usr/bin/env python3
"""Guard: every column the UI reads off a view must exist on that view.

check_ui_contract.py proves the *objects* the UI names exist. It says nothing
about their columns, so a rebuild that renames `accepted_qty` to `accepted`
passes CI and then fails at runtime — the order screen showed "مفيش مراحل" and
the hand-over buttons vanished, because every stage row read undefined.

This tracks which view each local name came from, then checks every property
read on it. Two things make it accurate:

  * Analysis is scoped per function. A short name like `r` is a stage row in one
    screen and a receipt in another, so one global map reports nonsense.
  * Template literals are read as code, not as text. The screens render almost
    every column through `${r.accepted_qty}`, so blanking string bodies would
    hide the very reads this is meant to catch. Only comments and plain quoted
    strings are blanked.

    python3 tools/check_view_columns.py --db gf3 --container gfspg
    python3 tools/check_view_columns.py --host 127.0.0.1 --port 5432 --db gf_live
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

# Property reads that are language or library surface, never a column.
BUILTINS = {
    "length", "map", "filter", "find", "forEach", "reduce", "sort", "slice",
    "join", "some", "every", "includes", "indexOf", "push", "concat", "flat",
    "split", "trim", "toString", "then", "catch", "finally", "toLowerCase",
    "toUpperCase", "startsWith", "endsWith", "replace", "keys", "values",
    "entries", "has", "get", "set", "add", "delete", "findIndex", "reverse",
    "pop", "shift", "unshift", "splice", "fill", "flatMap", "at", "call",
    "apply", "bind", "padStart", "padEnd", "substring", "charAt", "localeCompare",
    "match", "search", "test", "exec", "toFixed", "toLocaleString", "toISOString",
    "getDate", "getMonth", "getFullYear", "getTime", "getDay", "getHours",
    "getMinutes", "getSeconds", "setDate", "setMonth", "setFullYear", "valueOf",
    "constructor", "prototype",
}

ITERATORS = r"forEach|map|filter|find|some|every|reduce|flatMap|sort|findIndex"

# Reads that are correct even though the column is absent, each with a reason.
# Keep this list short and specific: a broad exemption would let the real bug
# through, which is exactly what this check exists to stop.
ALLOWED = {
    # v_ui_costing is keyed by order_id; screens fall back to `id` when the
    # costing function ever starts returning it. Harmless either way.
    ("v_ui_costing", "id"),
    # Expenses carry no reversal link on the view; the guard filters on a
    # column that is simply undefined, so nothing is excluded by mistake.
    ("v_ui_expenses", "reverses_id"),
    # Lines are attached to deliveries in the browser (see pageOrder); they are
    # not a column on the table.
    ("deliveries", "lines"),
}

# A `/` here starts a regular expression, not a division.
REGEX_PRECEDERS = set("(,=:[!&|?{};+-*%~^<>")


def psql(container, db, query, host=None, port=None, user="postgres"):
    """Query through docker exec (CI) or a direct connection (a local server)."""
    if host:
        cmd = ["psql", "-h", host, "-p", str(port or 5432), "-U", user, "-d", db, "-tAc", query]
    else:
        cmd = ["docker", "exec", container, "psql", "-U", "postgres", "-d", db, "-tAc", query]
    out = subprocess.run(cmd, capture_output=True, text=True)
    if out.returncode != 0:
        raise SystemExit("psql failed: " + out.stderr.strip())
    return out.stdout


def block(source, start_marker, end_marker):
    if start_marker not in source:
        return ""
    tail = source.split(start_marker, 1)[1]
    return tail.split(end_marker, 1)[0] if end_marker in tail else tail


def mask_noise(source):
    """Blank comments, quoted strings and regex bodies; keep code and `${}`.

    Offsets and newlines are preserved, so the result lines up with the input.
    """
    out = list(source)
    i, n = 0, len(source)
    prev = ""            # last significant character, to tell / from division
    while i < n:
        c = source[i]
        if c == "/" and i + 1 < n and source[i + 1] == "/":
            while i < n and source[i] != "\n":
                out[i] = " "
                i += 1
            continue
        if c == "/" and i + 1 < n and source[i + 1] == "*":
            while i < n and not (source[i] == "*" and i + 1 < n and source[i + 1] == "/"):
                if source[i] != "\n":
                    out[i] = " "
                i += 1
            for _ in range(2):
                if i < n:
                    out[i] = " "
                    i += 1
            continue
        if c == "`":
            # A template literal: its text is not code, but every ${…} inside is.
            # Blank the literal and recurse into the substitutions, so column
            # reads in the markup survive while the surrounding text does not.
            out[i] = " "
            i += 1
            while i < n and source[i] != "`":
                if source[i] == "\\":
                    out[i] = " "
                    i += 1
                    if i < n:
                        out[i] = " "
                        i += 1
                    continue
                if source[i] == "$" and i + 1 < n and source[i + 1] == "{":
                    depth, j = 1, i + 2
                    while j < n and depth:
                        if source[j] == "{":
                            depth += 1
                        elif source[j] == "}":
                            depth -= 1
                        j += 1
                    inner = mask_noise(source[i + 2:j - 1])
                    out[i + 2:j - 1] = list(inner)
                    i = j
                    continue
                if source[i] != "\n":
                    out[i] = " "
                i += 1
            if i < n:
                out[i] = " "
                i += 1
            continue
        if c in "'\"":
            quote = c
            out[i] = " "
            i += 1
            while i < n and source[i] != quote:
                if source[i] == "\\":
                    out[i] = " "
                    i += 1
                    if i < n:
                        out[i] = " "
                        i += 1
                    continue
                if source[i] != "\n":
                    out[i] = " "
                i += 1
            if i < n:
                out[i] = " "
                i += 1
            continue
        if c == "/" and (prev in REGEX_PRECEDERS or prev == ""):
            out[i] = " "
            i += 1
            in_class = False
            while i < n:
                ch = source[i]
                if ch == "\\":
                    out[i] = " "
                    i += 1
                    if i < n:
                        out[i] = " "
                        i += 1
                    continue
                if ch == "[":
                    in_class = True
                elif ch == "]":
                    in_class = False
                elif ch == "/" and not in_class:
                    out[i] = " "
                    i += 1
                    break
                elif ch == "\n":
                    break
                out[i] = " "
                i += 1
            continue
        if not c.isspace():
            prev = c
        i += 1
    return "".join(out)


def function_scopes(code):
    """Split into per-function chunks at each `function` keyword.

    A chunk runs to the next function, which keeps unrelated screens apart: a
    nested helper stays with the function that declares it.
    """
    starts = [m.start() for m in re.finditer(r"\bfunction\b", code)]
    starts.append(len(code))
    return [code[a:b] for a, b in zip(starts, starts[1:])]



def analyse(scope_src, scope_masked):
    """Walk one function in source order and collect column reads.

    Sequential, not global: a name is whatever it was bound to at that point.
    `bundles.map((b) => b.qty)` binds `b` to a bundle, but a later
    `stageList.sort((a, b) => b.rej - a.rej)` rebinds it to a locally built
    object. Resolving each read against the state at that offset is what keeps
    the check free of false alarms, which is the only way it stays useful.

    Reads are matched on the source but skipped where the masked copy is blank,
    so text inside a string is never mistaken for a column.
    """
    token = re.compile(
        r"(?P<destructure>\b(?:const|let|var)\s*\[(?P<dnames>[^\]]*)\]\s*=\s*await\s+"
        r"Promise\.all\(\s*\[(?P<dcalls>[\s\S]*?)\]\s*\))"
        r"|(?P<declmap>\b(?:const|let|var)\s+(?P<mname>[A-Za-z_$][\w$]*)\s*=\s*"
        r"Object\.fromEntries\(\s*\(?\s*(?P<mcoll>[A-Za-z_$][\w$]*)\s*(?:\|\|\s*\[\s*\]\s*)?\)?"
        r"\s*\.\s*map\(\s*\(?\s*(?P<mpname>[A-Za-z_$][\w$]*)\)?)"
        r"|(?P<declview>\b(?:const|let|var)\s+(?P<vname>[A-Za-z_$][\w$]*)\s*=\s*await\s+"
        r"(?:view|table)\(\s*'(?P<vtarget>[a-z_0-9]+)')"
        r"|(?P<param>\b(?P<coll>[A-Za-z_$][\w$]*)\s*\.\s*(?:" + ITERATORS + r")\s*\(\s*"
        r"(?:function\s*)?\(?\s*(?P<pname>[A-Za-z_$][\w$]*))"
        r"|(?P<arrow>\(\s*(?P<plist>[A-Za-z_$][\w$]*(?:\s*,[^)]*)?)\)\s*=>)"
        r"|(?P<arrow1>(?<![\w$.])(?P<aname>[A-Za-z_$][\w$]*)\s*=>)"
        r"|(?P<declderive>\b(?:const|let|var)\s+(?P<dname>[A-Za-z_$][\w$]*)\s*=\s*"
        r"(?P<dsrc>[A-Za-z_$][\w$]*)\s*\.\s*(?:filter|slice|sort|reverse|concat|"
        r"flatMap|toSorted|toReversed)\s*\()"
        r"|(?P<decl>\b(?:const|let|var)\s+(?P<lname>[A-Za-z_$][\w$]*)\s*=(?!=))"
        r"|(?P<iread>(?<![.\w$])(?P<ivar>[A-Za-z_$][\w$]*)"
        r"(?:\s*\[[^\]]*\])+\s*(?:\|\|[^)]*)?\)?\s*\.\s*(?P<iprop>[A-Za-z_$][\w$]*))"
        r"|(?P<read>(?<![.\w$])(?P<rvar>[A-Za-z_$][\w$]*)\s*\.\s*(?P<rprop>[A-Za-z_$][\w$]*))"
    )

    syms = []          # [name, views-or-None, depth], in source order
    depth = 0
    last = 0
    hits = {}

    def lookup(name):
        for sym_name, sym_views, _ in reversed(syms):
            if sym_name == name:
                return sym_views
        return None

    for m in token.finditer(scope_src):
        depth += (scope_masked.count("{", last, m.start())
                  - scope_masked.count("}", last, m.start()))
        last = m.start()
        # A symbol dies with the block it was declared in.
        syms = [sym for sym in syms if sym[2] <= depth]

        if m.group("destructure"):
            names = [x.strip() for x in m.group("dnames").split(",")]
            calls = re.findall(r"\b(?:view|table)\(\s*'([a-z_0-9]+)'", m.group("dcalls"))
            for name, target in zip(names, calls):
                if re.fullmatch(r"[A-Za-z_$][\w$]*", name):
                    syms.append([name, {target}, depth])
        elif m.group("declmap"):
            # `const byId = Object.fromEntries(rows.map((r) => [r.id, r]))`
            # makes `byId` a lookup over the same rows, so `byId[k].col` reads
            # that view's column and `r` in the callback is one of its rows.
            # Untracked, every column read through the lookup went unchecked.
            views = lookup(m.group("mcoll"))
            syms.append([m.group("mname"), views, depth])
            if views:
                syms.append([m.group("mpname"), views, depth])
        elif m.group("declview"):
            syms.append([m.group("vname"), {m.group("vtarget")}, depth])
        elif m.group("param"):
            coll, param = m.group("coll"), m.group("pname")
            if param and param != coll:
                syms.append([param, lookup(coll), depth])
        elif m.group("arrow") or m.group("arrow1"):
            # An arrow parameter shadows whatever the name meant outside. The
            # render callbacks all use `(r) =>` over rows the screen built, so
            # without this they would inherit a row type from an earlier loop.
            names = (m.group("plist") or m.group("aname") or "").split(",")
            for name in names:
                name = name.strip().split("=")[0].strip()
                if re.fullmatch(r"[A-Za-z_$][\w$]*", name):
                    syms.append([name, None, depth])
        elif m.group("declderive"):
            # `const held = rows.filter(...)` keeps the rows' type: the array is
            # still the same rows, just fewer. Without this the type was dropped
            # and every later read went unchecked — which is how `s.piece_price`
            # survived on a view that only exposes `rate`.
            syms.append([m.group("dname"), lookup(m.group("dsrc")), depth])
        elif m.group("decl"):
            # A name the screen builds by hand is not a row any more.
            syms.append([m.group("lname"), None, depth])
        else:
            # `st[r.id].paid_amount` reads a column off the same view rows the
            # lookup was built from, so an indexed access resolves like a
            # direct one. Matching only `name.prop` missed these reads.
            var = m.group("rvar") or m.group("ivar")
            prop = m.group("rprop") or m.group("iprop")
            at = m.start()
            if prop in BUILTINS or (at < len(scope_masked) and scope_masked[at] == " "):
                continue
            objs = lookup(var)
            if objs:
                hits.setdefault((var, prop), set()).update(objs)

    return hits


SELF_TEST_CASES = [
    # (source, view, column that must be reported)
    # A lookup built from rows keeps their type, and an indexed read off it is
    # a column read of the same view.
    ("""
async function screen() {
  const rows = await view('invoice_status');
  const byId = Object.fromEntries((rows || []).map((r) => [r.id, r]));
  return draw({ render: (x) => fmt((byId[x.id] || {}).paid_amount) });
}
""", "invoice_status", "paid_amount"),
    # Rows iterated directly still resolve through the callback parameter.
    ("""
async function screen() {
  const rows = await view('customers');
  return rows.map((c) => c.name_ar);
}
""", "customers", "name_ar"),
    # A filtered/sliced copy is still the same rows, so reads on it are reads of
    # the view. Dropping the type here hid `s.piece_price` on bundle_queue, which
    # only exposes `rate`, and the screen silently printed "—" for every price.
    ("""
async function screen() {
  const rows = await view('bundle_queue');
  const mine = rows.filter((q) => q.bundle_id === id);
  const available = mine.filter((q) => q.deps_done);
  return available.map((s) => s.piece_price);
}
""", "bundle_queue", "piece_price"),
]


def self_test():
    """Prove the checker still sees columns, so a silent regression is caught.

    Every pattern here was added because a real read was invisible, and an
    invisible read is indistinguishable from a clean file: the checker printed
    "ok" while whole screens were unchecked.
    """
    failures = 0
    for index, (source, view, column) in enumerate(SELF_TEST_CASES, 1):
        hits = analyse(source, mask_noise(source))
        found = {(var, prop) for (var, prop), views in hits.items() if view in views}
        if (None, column) in {(None, prop) for _, prop in found}:
            print(f"   ok   case {index} sees {view}.{column}")
        else:
            print(f"   FAIL case {index} missed {view}.{column} (saw {sorted(found)})")
            failures += 1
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
        print("SELF TEST: every known read shape resolves")
        return 0

    dbjs = open(f"{ROOT}/preview/db.js", encoding="utf-8").read()
    appjs = app_js_text()

    views = dict(re.findall(r"([a-z_][a-z_0-9]*):\s*'(v_[a-z_0-9]+)'",
                            block(dbjs, "const VIEWS", "};")))
    if not views:
        raise SystemExit("could not read the VIEWS map from db.js")

    # Two views of the same text, aligned by offset: the original keeps the
    # quoted view names that bindings need, the masked copy keeps `${…}` code
    # but not literal text, so only real column reads are matched.
    masked = mask_noise(appjs)

    hits = {}   # (variable, property) -> set of view/table keys that variable holds
    for scope_src, scope_masked in zip(function_scopes(appjs), function_scopes(masked)):
        for key, objs in analyse(scope_src, scope_masked).items():
            hits.setdefault(key, set()).update(objs)

    targets = {t for names in hits.values() for t in names}
    if not targets:
        raise SystemExit("no view-backed variables found — the analysis is broken, "
                         "which is not the same as the UI being clean")

    # `targets` holds the keys the screens use; the schema holds the real names.
    # Querying with the friendly key silently returns nothing, which would make
    # every column look present.
    real_names = sorted({views.get(t, t) for t in targets})
    names = ",".join(f"'{t}'" for t in real_names)
    raw = psql(args.container, args.db,
               "select table_name || '.' || column_name from information_schema.columns "
               f"where table_schema='public' and table_name in ({names})",
               args.host, args.port)
    cols = {}
    for line in raw.split():
        table, column = line.split(".", 1)
        cols.setdefault(table, set()).add(column)

    problems = []
    for (var, prop), objs in sorted(hits.items()):
        for obj in sorted(objs):
            real = views.get(obj, obj)
            known = cols.get(real)
            # A missing object is check_ui_contract's job, not this one's.
            if known is not None and prop not in known and (real, prop) not in ALLOWED:
                problems.append(f"{real} has no column '{prop}' (read as {var}.{prop})")

    if problems:
        print("UI reads columns the database does not have:")
        for p in sorted(set(problems)):
            print("  " + p)
        return 1

    print(f"View columns ok — {len(targets)} objects read, every column resolves")
    return 0


if __name__ == "__main__":
    sys.exit(main())
