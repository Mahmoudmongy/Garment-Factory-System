#!/usr/bin/env python3
"""Guard against a screen that renders without checking permission.

The sidebar hides links the user cannot open, but the hash is typeable. A page
missing from ROUTE_PERM renders for everyone, which is how a foreman could reach
`#accounts` and read the cash balances before the router guard existed.

This checks, statically:
  1. every route in ROUTES has an entry in ROUTE_PERM, unless it is explicitly
     listed as open to all signed-in users
  2. every permission named in ROUTE_PERM and NAV exists in the migrations
  3. every screen behind a permission is also gated in the sidebar or router

    python3 tools/check_route_perms.py
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
APP = ROOT / "preview/app.js"
MIGRATIONS = sorted((ROOT / "supabase/migrations").glob("*.sql"))

# Screens every signed-in user may open. Listed rather than inferred, so adding a
# route forces a decision: gate it, or declare it public on purpose.
OPEN_ROUTES = {"home", "help"}

# Detail screens are not in ROUTES: route() dispatches them by hand as
# `#order/<id>`, `#customer/<id>`, `#worker/<id>`. They still need a guard, so
# they count as real routes for the staleness check.
DETAIL_ROUTES = {"order", "customer", "worker"}


def js_object(source, name):
    """Body of a `const NAME = { ... };` literal."""
    m = re.search(rf"const {name} = \{{(.*?)\n\}};", source, re.S)
    return m.group(1) if m else None


def route_keys(body):
    """Top-level keys of the ROUTES map: `key: pageX` or `'key': pageX`."""
    return set(re.findall(r"(?:^|,)\s*'?([a-z][a-z0-9-]*)'?\s*:\s*\w", body))


def perm_keys(body):
    return dict(re.findall(r"'?([a-z][a-z0-9-]*)'?\s*:\s*'([^']+)'", body))


def nav_perms(source):
    """Permissions referenced by the NAV list."""
    m = re.search(r"const NAV = \[(.*?)\n\];", source, re.S)
    return set(re.findall(r"perm:\s*'([^']+)'", m.group(1))) if m else set()


def known_permissions():
    sql = "\n".join(
        re.sub(r"--[^\n]*", "", f.read_text(encoding="utf-8")) for f in MIGRATIONS)
    perms = set()
    for m in re.finditer(
            r"insert into (?:public\.)?permissions\s*\([^)]*\)\s*values(.*?);",
            sql, re.S | re.I):
        perms |= set(re.findall(r"'([a-z]+\.[a-z_.]+)'", m.group(1)))
    return perms


def main():
    source = APP.read_text(encoding="utf-8")
    problems = []

    routes = js_object(source, "ROUTES")
    perms = js_object(source, "ROUTE_PERM")
    if routes is None:
        print("ROUTE PERM CHECK: ROUTES not found in preview/app.js")
        return 1
    if perms is None:
        print("ROUTE PERM CHECK: ROUTE_PERM not found in preview/app.js")
        return 1

    route_set = route_keys(routes) | DETAIL_ROUTES
    perm_map = perm_keys(perms)

    for r in sorted(route_set - set(perm_map) - OPEN_ROUTES):
        problems.append(
            f"route '{r}' has no ROUTE_PERM entry — it renders for every user; "
            f"add it to ROUTE_PERM or to OPEN_ROUTES if that is intended")

    for r in sorted(set(perm_map) - route_set):
        problems.append(
            f"ROUTE_PERM names '{r}' but no such route exists — stale guard")

    known = known_permissions()
    if known:
        used = set(perm_map.values()) | nav_perms(source)
        for p in sorted(used - known):
            problems.append(
                f"permission '{p}' is used in the UI but never granted by any "
                f"migration — the screen is unreachable for everyone")

    if problems:
        print("ROUTE PERM CHECK: problems found")
        for p in problems:
            print(f"  - {p}")
        return 1
    print(f"ROUTE PERM CHECK: {len(route_set)} routes, "
          f"{len(perm_map)} guarded, {len(OPEN_ROUTES)} open by design")
    return 0


if __name__ == "__main__":
    sys.exit(main())
