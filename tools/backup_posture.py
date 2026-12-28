#!/usr/bin/env python3
"""Checks the backup posture: is the archive recent, is the bucket private, is it locked?

An upload that succeeded last month proves nothing today. This reads Backblaze's own API and
answers four questions the owner would otherwise have to remember to ask:

  1. is the bucket private (not world-readable)?
  2. does the nightly database archive exist and is it younger than 48 hours?
  3. does a Storage archive exist and is it younger than 9 days?
  4. is the newest archive under Object Lock, so a stolen key cannot delete it?

Usage:
  B2_KEY_ID=… B2_APP_KEY=… tools/backup_posture.py [--bucket Garment-Factory-system]

Exit code 1 when any answer is wrong — the caller turns that into an issue.
"""

from __future__ import annotations

import argparse
import base64
import json
import os
import sys
import urllib.error
import urllib.request
from datetime import datetime, timezone

DAILY_MAX_HOURS = 48
STORAGE_MAX_DAYS = 9

AUTHORIZE = "https://api.backblazeb2.com/b2api/v3/b2_authorize_account"


def evaluate(state: dict) -> list[str]:
    """Turns the observed facts into a list of problems. No network here, so it is testable."""
    problems: list[str] = []
    if state.get("bucket_type") != "allPrivate":
        problems.append(f"the bucket type is {state.get('bucket_type')!r}, not allPrivate — the archives are readable")

    daily_hours = state.get("daily_age_hours")
    if daily_hours is None:
        problems.append("no database archive under daily/ — the nightly dump is not running")
    elif daily_hours > DAILY_MAX_HOURS:
        problems.append(f"the newest database archive is {daily_hours:.1f} hours old (limit {DAILY_MAX_HOURS})")

    storage_days = state.get("storage_age_days")
    if storage_days is None:
        problems.append("no Storage archive under storage/ — photos and documents are not covered")
    elif storage_days > STORAGE_MAX_DAYS:
        problems.append(f"the newest Storage archive is {storage_days:.1f} days old (limit {STORAGE_MAX_DAYS})")

    # A locked file is the proof that matters; the bucket setting is only how it got that way.
    if state.get("newest_lock"):
        pass
    elif state.get("lock_readable") is False:
        problems.append("this key cannot read the bucket's Object Lock settings and the newest archive is "
                        "not locked — enable Object Lock, and add readBucketRetention to the key so this check "
                        "can confirm it")
    elif not state.get("lock_enabled"):
        problems.append("Object Lock is not configured on the bucket — a stolen key can delete every archive")
    else:
        problems.append("the newest archive carries no file lock — retention is configured but not applied")

    return problems


def _call(url: str, *, token: str = "", payload: dict | None = None, basic: str = "") -> dict:
    headers = {"Content-Type": "application/json"}
    if token:
        headers["Authorization"] = token
    if basic:
        headers["Authorization"] = "Basic " + basic
    data = json.dumps(payload).encode() if payload is not None else None
    request = urllib.request.Request(url, data=data, headers=headers, method="POST" if data else "GET")
    try:
        with urllib.request.urlopen(request, timeout=60) as res:
            return json.loads(res.read() or b"{}")
    except urllib.error.HTTPError as err:
        detail = err.read().decode("utf-8", "replace")[:300]
        raise RuntimeError(f"{url} -> {err.code} {detail}") from err


def pick_newest(files: list[dict], suffix: str) -> dict | None:
    """Ignores the sidecars: a manifest counts as a dump only if it ends like a dump."""
    matching = [f for f in files if f.get("fileName", "").endswith(suffix)]
    if not matching:
        return None
    return max(matching, key=lambda f: f.get("uploadTimestamp", 0))


def newest_file(api_url: str, token: str, bucket_id: str, prefix: str, suffix: str) -> dict | None:
    body = {"bucketId": bucket_id, "prefix": prefix, "maxFileCount": 1000}
    files = _call(f"{api_url}/b2api/v3/b2_list_file_names", token=token, payload=body).get("files", [])
    return pick_newest(files, suffix)


def collect(bucket_name: str, key_id: str, app_key: str) -> dict:
    basic = base64.b64encode(f"{key_id}:{app_key}".encode()).decode()
    auth = _call(AUTHORIZE, basic=basic)
    token = auth["authorizationToken"]
    api_url = auth["apiInfo"]["storageApi"]["apiUrl"]
    account = auth["accountId"]

    buckets = _call(f"{api_url}/b2api/v3/b2_list_buckets", token=token,
                    payload={"accountId": account, "bucketName": bucket_name}).get("buckets", [])
    if not buckets:
        raise RuntimeError(f"bucket {bucket_name} is not visible to this key")
    bucket = buckets[0]
    lock = bucket.get("fileLockConfiguration") or {}
    # "I cannot see the setting" and "the setting is off" are different answers, and telling the
    # owner the wrong one sends them to the wrong screen.
    lock_readable = bool(lock.get("isClientAuthorizedToRead"))
    lock_value = lock.get("value") if lock_readable else None

    now_ms = int(datetime.now(timezone.utc).timestamp() * 1000)
    daily = newest_file(api_url, token, bucket["bucketId"], "daily/", ".dump.gpg")
    storage = newest_file(api_url, token, bucket["bucketId"], "storage/", ".tar.gz.gpg")

    newest_lock = None
    newest = None
    for candidate in (daily, storage):
        if candidate and (newest is None or candidate["uploadTimestamp"] > newest["uploadTimestamp"]):
            newest = candidate
    if newest:
        info = _call(f"{api_url}/b2api/v3/b2_get_file_info", token=token, payload={"fileId": newest["fileId"]})
        newest_lock = bool((info.get("fileLockConfiguration") or {}).get("value"))

    return {
        "bucket_type": bucket.get("bucketType"),
        "lock_readable": lock_readable,
        "lock_enabled": bool(lock_value and lock_value.get("defaultRetention")),
        "lock_mode": (lock_value or {}).get("mode"),
        "lock_days": ((lock_value or {}).get("defaultRetention") or {}).get("period"),
        "daily_name": (daily or {}).get("fileName"),
        "daily_age_hours": ((now_ms - daily["uploadTimestamp"]) / 3_600_000) if daily else None,
        "storage_name": (storage or {}).get("fileName"),
        "storage_age_days": ((now_ms - storage["uploadTimestamp"]) / 86_400_000) if storage else None,
        "newest_lock": newest_lock,
    }


def report(state: dict) -> None:
    def line(label: str, value) -> None:
        print(f"   {label:<26} {value}")

    line("bucket type", state.get("bucket_type"))
    if state.get("lock_readable") is False:
        locked = "unknown (key cannot read bucket settings)"
    elif state.get("lock_enabled"):
        locked = f"{state.get('lock_mode')} · {state.get('lock_days')} day(s)"
    else:
        locked = "off"
    line("Object Lock", locked)
    line("newest db archive", f"{state.get('daily_name')} ({state.get('daily_age_hours') or 0:.1f}h old)")
    line("newest storage archive", f"{state.get('storage_name')} ({state.get('storage_age_days') or 0:.1f}d old)")
    line("newest file locked", "yes" if state.get("newest_lock") else "no")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bucket", default="Garment-Factory-system")
    args = parser.parse_args(argv)

    key_id = os.environ.get("B2_KEY_ID", "")
    app_key = os.environ.get("B2_APP_KEY", "")
    if not key_id or not app_key:
        print("need B2_KEY_ID and B2_APP_KEY in the environment", file=sys.stderr)
        return 2
    try:
        state = collect(args.bucket, key_id, app_key)
    except (RuntimeError, KeyError) as err:
        print(f"could not read the backup posture: {err}", file=sys.stderr)
        return 1

    report(state)
    problems = evaluate(state)
    if problems:
        print("POSTURE FAILED", file=sys.stderr)
        for problem in problems:
            print(f"::error::{problem}", file=sys.stderr)
        return 1
    print("POSTURE OK — recent, private and locked")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
