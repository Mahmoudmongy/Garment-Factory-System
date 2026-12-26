#!/usr/bin/env python3
"""Guard the modal contract and the RTL fraction rule.

The audit found two things a reader hits immediately: modals were plain `<form>`
elements with no dialog role, focus escaped them after the last field, and the
delivered/total fraction flipped ("1,005 / 0") because the two numbers were
separate spans in an RTL paragraph.
"""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
JS = sorted((ROOT / "preview/js").glob("*.js"))
CORE = (ROOT / "preview/js/00-core.js").read_text(encoding="utf-8")

dialogs = [p for p in JS if "mask.className = 'mask'" in p.read_text(encoding="utf-8")]
helper_body = CORE[CORE.index("function openMask(mask) {"):]
helper_body = helper_body[: helper_body.index("\n}\n")]

checks = {
    "the modal helper lives in the core file": "function openMask(mask) {" in CORE,
    "it marks the dialog for assistive technology": "setAttribute('role', 'dialog')" in helper_body,
    "it declares a modal dialog": "setAttribute('aria-modal', 'true')" in helper_body,
    "it names the dialog from its heading": "aria-labelledby" in helper_body and "aria-label" in helper_body,
    "it traps Tab inside the dialog": "'Tab'" in helper_body and "preventDefault" in helper_body,
    "it returns focus to the opener": "returnTo" in helper_body and "isConnected" in helper_body,
    "no screen mounts a mask behind the helper's back": all(
        "openMask(mask)" in p.read_text(encoding="utf-8") for p in dialogs
    ),
    "the helper is the only place that appends a mask": CORE.count("document.body.appendChild(mask)") == 1,
    "no fraction is split across two RTL spans": all(
        "</span> / <span" not in p.read_text(encoding="utf-8") for p in JS
    ),
}

failed = [name for name, ok in checks.items() if not ok]
for name, ok in checks.items():
    print(f"{'OK' if ok else 'FAIL'}: {name}")
if failed:
    print("Dialog contract failed: " + ", ".join(failed), file=sys.stderr)
    raise SystemExit(1)
print(f"OK: {len(checks)}/{len(checks)} dialog checks passed over {len(dialogs)} screens")
