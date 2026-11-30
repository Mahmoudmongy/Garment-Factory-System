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

from app_source import app_js_text

ROOT = pathlib.Path(__file__).resolve().parent.parent
MIGRATIONS = sorted((ROOT / "supabase/migrations").glob("*.sql"))

# Screens every signed-in user may open. Listed rather than inferred, so adding a
# route forces a decision: gate it, or declare it public on purpose.
OPEN_ROUTES = {"help"}

# Detail screens are not in ROUTES: route() dispatches them by hand as
# `#order/<id>`, `#customer/<id>`, `#worker/<id>`, `#cut-order/<id>`. They still
# need a guard, so they count as real routes for the staleness check.
DETAIL_ROUTES = {"order", "customer", "worker", "cut-order"}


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


def link_problems(source, perm_map):
    """Links that point at a guarded screen from a screen that does not share it.

    The router already blocks the hash, so this is not a security hole — it is a
    dead button. A worker on `#my-work` was shown «تفاصيل الأمر», tapped it, and
    landed on «مالكش صلاحية». A link is fine when it stays inside its own
    permission group (`#order/…` from the orders list); it is a bug when the
    source screen does not require the target's permission.
    """
    # Which permission does each screen itself require?
    screens = {}
    for m in re.finditer(r"async function page(\w+)\(\)\s*\{", source):
        name = m.group(1).lower()
        body = source[m.end():m.end() + 4000]
        screens[name] = body

    route_to_page = {}
    routes = js_object(source, "ROUTES") or ""
    for key, fn in re.findall(r"'?([a-z][a-z0-9-]*)'?\s*:\s*(page\w+)", routes):
        route_to_page.setdefault(fn.lower().replace("page", ""), key)
    # Lazy routes are async wrappers, so their page function is loaded later
    # instead of appearing directly in the ROUTES initializer.
    route_to_page.update({"mywork": "my-work", "workerpay": "worker-pay"})

    problems = []
    for page, body in screens.items():
        own_route = route_to_page.get(page, page)
        own = perm_map.get(own_route)
        for m in re.finditer(r'href="?#([a-z][a-z0-9-]*)', body):
            target = m.group(1)
            if target in OPEN_ROUTES or target not in perm_map:
                continue
            need = perm_map[target]
            if need == own:
                continue
            # A gate anywhere in the preceding 400 chars covers the link.
            # `gate(...)` is the link-shaped wrapper around `can(...)`.
            window = body[max(0, m.start() - 400):m.start()]
            if f"can('{need}')" in window or f"gate('{need}'" in window:
                continue
            problems.append(
                f"{page}: link to '#{target}' needs '{need}' but the screen "
                f"only requires '{own}' — hide it with can('{need}')")
    return problems


def main():
    source = app_js_text()
    problems = []

    routes = js_object(source, "ROUTES")
    perms = js_object(source, "ROUTE_PERM")
    screens = js_object(source, "SCREEN_PERM")
    if routes is None:
        print("ROUTE PERM CHECK: ROUTES not found in preview/app.js")
        return 1
    if perms is None:
        print("ROUTE PERM CHECK: ROUTE_PERM not found in preview/app.js")
        return 1
    if screens is None:
        print("ROUTE PERM CHECK: SCREEN_PERM not found in preview/app.js")
        return 1

    route_set = route_keys(routes) | DETAIL_ROUTES
    perm_map = perm_keys(perms)
    screen_map = perm_keys(screens)
    for r in sorted(route_set - set(screen_map) - OPEN_ROUTES):
        problems.append(f"route '{r}' has no SCREEN_PERM entry — add explicit screen visibility")

    for r in sorted(route_set - set(perm_map) - OPEN_ROUTES):
        problems.append(
            f"route '{r}' has no ROUTE_PERM entry — it renders for every user; "
            f"add it to ROUTE_PERM or to OPEN_ROUTES if that is intended")

    for r in sorted(set(perm_map) - route_set):
        problems.append(
            f"ROUTE_PERM names '{r}' but no such route exists — stale guard")

    known = known_permissions()
    if known:
        used = set(perm_map.values()) | set(screen_map.values()) | nav_perms(source)
        for p in sorted(used - known):
            problems.append(
                f"permission '{p}' is used in the UI but never granted by any "
                f"migration — the screen is unreachable for everyone")

    problems += link_problems(source, perm_map)

    if problems:
        print("ROUTE PERM CHECK: problems found")
        for p in problems:
            print(f"  - {p}")
        return 1
    print(f"ROUTE PERM CHECK: {len(route_set)} routes, "
          f"{len(perm_map)} guarded, {len(OPEN_ROUTES)} open by design, "
          f"cross-screen links gated")
    return 0


if __name__ == "__main__":
    sys.exit(main())
