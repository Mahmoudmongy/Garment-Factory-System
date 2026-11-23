#!/usr/bin/env python3
"""Guard: every table('name') the UI calls must be in the TABLES allowlist.

The error log screen asked for `app_errors` while the table was live on the
server, but `app_errors` was missing from the allowlist, so the client threw
E_UNKNOWN_TABLE before making a request. The screen showed "not enabled yet"
for a table that was enabled — a bug that no SQL check or contract check saw,
because the client refused to talk to the server at all.

A second dead call, `operational_codes`, pointed at a table that never existed.
Scanning an unknown barcode left the spinner up forever instead of saying the
bundle was not found.

This reads both sides out of preview/db.js and preview/app.js, so it fails at
build time instead of in front of a user.
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DB = os.path.join(ROOT, "preview", "db.js")
APP = os.path.join(ROOT, "preview", "app.js")


def read(path):
    with open(path, encoding="utf8") as fh:
        return fh.read()


def allowlisted_tables(src):
    m = re.search(r"const TABLES = new Set\(\[(.*?)\]\)", src, re.S)
    if not m:
        sys.exit("FAIL: could not find `const TABLES = new Set([...])` in db.js")
    return set(re.findall(r"'([a-z0-9_]+)'", m.group(1)))


def called_tables(src):
    return set(re.findall(r"\btable\(\s*'([a-z0-9_]+)'", src))


def main():
    allowed = allowlisted_tables(read(DB))
    called = called_tables(read(DB)) | called_tables(read(APP))
    missing = sorted(called - allowed)
    if missing:
        print("FAIL: table() called with names missing from the TABLES allowlist:")
        for name in missing:
            print("  - %s" % name)
        print("\nAdd them to `const TABLES = new Set([...])` in preview/db.js,")
        print("or remove the call if the table does not exist.")
        return 1

    print("TABLE CALL CHECK: %d table() names, all allowlisted" % len(called))
    return 0


if __name__ == "__main__":
    sys.exit(main())
