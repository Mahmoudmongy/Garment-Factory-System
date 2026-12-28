#!/usr/bin/env python3
"""Puts a Storage snapshot back, proves it, and removes every trace of the rehearsal.

`storage_snapshot.py` proves the archive still contains the right bytes. It cannot prove the bytes
can be written back to Storage — the step that actually fails during a recovery. This drill uploads
the whole snapshot into a throwaway bucket, downloads every object again, compares it with the
manifest, and then deletes the objects and the bucket.

Safety rules, because this talks to the live project:
  * the target bucket name must end with `-restore-drill`;
  * it must not exist — an existing bucket is never reused, emptied or dropped;
  * only the objects listed in the manifest are deleted, and only while cleaning up the bucket the
    drill itself created.

Usage:
  tools/storage_restore_drill.py --url https://<ref>.supabase.co --key "$SERVICE_ROLE" \
      --dir DIR --bucket gfs-restore-drill
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

from storage_snapshot import StorageError, check_key_matches

SUFFIX = "-restore-drill"


def call(url: str, key: str, *, method: str = "GET", payload: bytes | None = None,
         headers: dict | None = None) -> bytes:
    request = urllib.request.Request(
        url,
        data=payload,
        method=method,
        headers={
            "apikey": key,
            "Authorization": f"Bearer {key}",
            **(headers or {}),
        },
    )
    try:
        with urllib.request.urlopen(request, timeout=180) as res:
            return res.read()
    except urllib.error.HTTPError as err:
        detail = err.read().decode("utf-8", "replace")[:300]
        raise StorageError(f"{method} {url} -> {err.code} {detail}") from err


def quoted(path: str) -> str:
    return "/".join(urllib.parse.quote(part) for part in path.split("/"))


def read_manifest(root: str) -> list[tuple[str, str, int, str]]:
    path = os.path.join(root, "storage.manifest.txt")
    if not os.path.isfile(path):
        raise StorageError(f"no manifest at {path} — verify the snapshot before restoring it")
    rows = []
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if not line:
                continue
            bucket, object_path, size, digest = line.split("|")
            rows.append((bucket, object_path, int(size), digest))
    if not rows:
        raise StorageError("the manifest is empty — nothing to prove")
    return rows


def drill(base: str, key: str, root: str, bucket: str) -> int:
    if not bucket.endswith(SUFFIX):
        raise StorageError(f"refusing to touch {bucket}: the drill bucket must end with {SUFFIX}")
    project = check_key_matches(base, key)
    rows = read_manifest(root)
    print(f"== drill against project {project}, {len(rows)} objects ==")

    try:
        call(f"{base}/storage/v1/bucket/{bucket}", key)
    except StorageError as err:
        if "404" not in str(err):
            raise
    else:
        raise StorageError(f"bucket {bucket} already exists — refusing to reuse or drop it")

    call(
        f"{base}/storage/v1/bucket",
        key,
        method="POST",
        payload=json.dumps({"id": bucket, "name": bucket, "public": False}).encode(),
        headers={"Content-Type": "application/json"},
    )
    print(f"   created throwaway bucket {bucket}")

    uploaded: list[str] = []
    try:
        for source_bucket, path, size, _digest in rows:
            local = os.path.join(root, source_bucket, *path.split("/"))
            with open(local, "rb") as fh:
                payload = fh.read()
            if len(payload) != size:
                raise StorageError(f"{source_bucket}/{path} changed on disk after the manifest was taken")
            target = f"{base}/storage/v1/object/{bucket}/{quoted(path)}"
            call(target, key, method="POST", payload=payload,
                 headers={"Content-Type": "application/octet-stream", "x-upsert": "true"})
            uploaded.append(path)
        print(f"   uploaded {len(uploaded)} objects")

        restored = 0
        for source_bucket, path, size, digest in rows:
            back = call(f"{base}/storage/v1/object/{bucket}/{quoted(path)}", key)
            if len(back) != size or hashlib.sha256(back).hexdigest() != digest:
                raise StorageError(f"{source_bucket}/{path} came back different — the restore is not clean")
            restored += 1
        print(f"   downloaded and re-hashed {restored} objects")
    finally:
        for path in uploaded:
            try:
                call(f"{base}/storage/v1/object/{bucket}/{quoted(path)}", key, method="DELETE")
            except StorageError as err:
                print(f"   cleanup warning: {path}: {err}", file=sys.stderr)
        try:
            call(f"{base}/storage/v1/bucket/{bucket}", key, method="DELETE")
            print(f"   deleted throwaway bucket {bucket}")
        except StorageError as err:
            print(f"   cleanup warning: bucket {bucket} could not be deleted: {err}", file=sys.stderr)

    print(f"RESTORE VERIFIED — {len(rows)} objects round-tripped through Storage")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--url", default=os.environ.get("SUPABASE_URL", ""))
    parser.add_argument("--key", default=os.environ.get("SUPABASE_SERVICE_ROLE_KEY", ""))
    parser.add_argument("--dir", required=True)
    parser.add_argument("--bucket", required=True)
    args = parser.parse_args(argv)

    base = args.url.rstrip("/")
    if not base or not args.key:
        print("need --url and --key (or SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY)", file=sys.stderr)
        return 2
    try:
        return drill(base, args.key, args.dir, args.bucket)
    except StorageError as err:
        print(f"restore drill failed: {err}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
