#!/usr/bin/env python3
"""Guard: an application error must reach the Arabic translation.

0001_foundation.sql documents the contract fn_raise implements: the stable E_
code travels in the raise DETAIL, and the client reads it from there first.
Two layers have to honour it, and neither is covered by a test that would
notice it breaking:

  * preview/db.js must read `details` before `error`. Reading only `error`
    left every entry in the ERRORS map unreachable, so the user got the generic
    "حصل خطأ ومقدرناش نكمّل" instead of "الكمية أكبر من اللي فاضل في الأمر".
  * tools/preview_server.py must answer with the PostgREST fields (code,
    details, message). Splitting the exception text on an em-dash dropped the
    code entirely and mis-split messages that contain one themselves.

    python3 tools/check_error_contract.py
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
DB_JS = ROOT / "preview" / "db.js"
SERVER = ROOT / "tools" / "preview_server.py"

problems = []


def check_client_reads_details():
    src = DB_JS.read_text(encoding="utf-8")
    if "body.details" not in src and "details ||" not in src:
        problems.append(
            "preview/db.js never reads `details` — the E_ code in a raise's "
            "detail cannot reach the ERRORS map")


def check_server_returns_postgrest_shape():
    src = SERVER.read_text(encoding="utf-8")
    for field in ('"code"', '"details"', '"message"'):
        if field not in src:
            problems.append(
                f"tools/preview_server.py does not return {field} on a raised "
                "error — the client cannot read it")


def error_map_entries():
    """Key → message, parsed from the ERRORS object literal in 00-core.js."""
    src = (ROOT / "preview" / "js" / "00-core.js").read_text(encoding="utf-8")
    body = src.split("const ERRORS = {", 1)[1].split("\n};", 1)[0]
    return re.findall(r"(E_[A-Z_]+)\s*:\s*'([^']*)'", body)


def check_no_duplicate_keys():
    """A repeated key silently shadows the earlier message — last one wins."""
    keys = [k for k, _ in error_map_entries()]
    dups = sorted({k for k in keys if keys.count(k) > 1})
    if dups:
        problems.append("duplicate ERRORS keys (the later entry wins): " + ", ".join(dups))


def check_every_code_is_translated():
    """A code raised by fn_raise with no entry in ERRORS shows the generic text."""
    raised = set()
    for path in sorted((ROOT / "supabase" / "migrations").glob("*.sql")):
        sql = re.sub(r"--[^\n]*", "", path.read_text(encoding="utf-8"))
        raised.update(re.findall(r"fn_raise\(\s*'(E_[A-Z_]+)'", sql))
    mapped = {k for k, _ in error_map_entries()}
    missing = sorted(raised - mapped)
    if missing:
        problems.append("raised but never translated: " + ", ".join(missing))


check_client_reads_details()
check_server_returns_postgrest_shape()
check_no_duplicate_keys()
check_every_code_is_translated()

if problems:
    for p in problems:
        print("ERROR:", p)
    sys.exit(1)

print("ERROR CONTRACT CHECK: code reaches the translation, every code translated")
