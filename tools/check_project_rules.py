#!/usr/bin/env python3
"""Fail if the project constitution is missing, truncated or weakened.

AGENTS.md is the binding rulebook for every task on this repository. This check
runs in CI so the rules cannot be deleted or trimmed silently.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
RULES = ROOT / "AGENTS.md"
PR_TEMPLATE = ROOT / ".github" / "pull_request_template.md"

EXPECTED_VERSION = "1.0"

SECTION_ORDINALS = (
    "أولاً",
    "ثانياً",
    "ثالثاً",
    "رابعاً",
    "خامساً",
    "سادساً",
    "سابعاً",
    "ثامناً",
    "تاسعاً",
    "عاشراً",
    "الحادي عشر",
    "الثاني عشر",
    "الثالث عشر",
    "الرابع عشر",
    "الخامس عشر",
    "السادس عشر",
)

REQUIRED_IDENTITY = (
    "Mahmoudmongy/Garment-Factory-System",
    "xfttxitgwqvqztssbxra",
    "garment-factory-system",
    "m.mongy.hr@gmail.com",
)

REQUIRED_TEMPLATE_MARKERS = ("رابعاً", "سابعاً", "ثامناً", "رابع عشر", "ثالث عشر")


def fail(message: str) -> None:
    print(f"FAIL: {message}")
    raise SystemExit(1)


def main() -> int:
    if not RULES.is_file():
        fail("AGENTS.md is the canonical constitution and must exist at the repo root")

    text = RULES.read_text(encoding="utf-8")

    if f"garment-rules: version={EXPECTED_VERSION}" not in text[:400]:
        fail("AGENTS.md must start with the machine-readable version marker")

    headings = set(re.findall(r"^# ([^:\n]+):", text, flags=re.MULTILINE))
    missing = [ordinal for ordinal in SECTION_ORDINALS if ordinal not in headings]
    if missing:
        fail(f"AGENTS.md is missing constitution sections: {missing}")

    for value in REQUIRED_IDENTITY:
        if value not in text:
            fail(f"AGENTS.md no longer pins the project identity value: {value}")

    if "ممنوع تماماً" not in text:
        fail("AGENTS.md lost its absolute prohibitions section")

    if "لا يجوز تنفيذ الإجراءات التالية دون موافقة صريحة" not in text:
        fail("AGENTS.md lost the mandatory-approval gate (section 14)")

    if not PR_TEMPLATE.is_file():
        fail(".github/pull_request_template.md must exist")

    template = PR_TEMPLATE.read_text(encoding="utf-8")
    for marker in REQUIRED_TEMPLATE_MARKERS:
        if marker not in template:
            fail(f"pull request template lost its '{marker}' check")

    print(f"OK: constitution v{EXPECTED_VERSION}, 16 sections, PR template and identity intact")
    return 0


if __name__ == "__main__":
    sys.exit(main())
