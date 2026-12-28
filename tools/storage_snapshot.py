#!/usr/bin/env python3
"""Downloads every object of every private Storage bucket so it can be archived.

The database dump never contains a single byte of the factory's photos and ID documents —
they live in Supabase Storage. This tool walks the buckets through the Storage REST API with
the service-role key (CI only, never the browser), keeps the folder layout, and writes a
manifest of `bucket|path|bytes|sha256` so a restore can be proven object by object.

Usage:
  tools/storage_snapshot.py --url https://<ref>.supabase.co --key "$SERVICE_ROLE" --out DIR
                             [--bucket NAME]...   (default: every bucket the key can see)
  tools/storage_snapshot.py --verify DIR             (recompute the hashes of a snapshot on disk)

Exit code 0 only when every object was listed, downloaded and hashed.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

PAGE = 100
RETRIES = 4


class StorageError(RuntimeError):
    pass


def _request(url: str, key: str, *, method: str = "GET", body: dict | None = None) -> bytes:
    data = json.dumps(body).encode() if body is not None else None
    for attempt in range(1, RETRIES + 1):
        req = urllib.request.Request(
            url,
            data=data,
            method=method,
            headers={
                "apikey": key,
                "Authorization": f"Bearer {key}",
                "Content-Type": "application/json",
            },
        )
        try:
            with urllib.request.urlopen(req, timeout=120) as res:
                return res.read()
        except urllib.error.HTTPError as err:
            detail = err.read().decode("utf-8", "replace")[:300]
            # 4xx is a decision (wrong key, missing bucket), not a hiccup: no point retrying.
            if err.code < 500:
                raise StorageError(f"{method} {url} -> {err.code} {detail}") from err
            if attempt == RETRIES:
                raise StorageError(f"{method} {url} -> {err.code} {detail}") from err
        except (urllib.error.URLError, TimeoutError) as err:
            if attempt == RETRIES:
                raise StorageError(f"{method} {url} -> {err}") from err
        time.sleep(2 ** attempt)
    raise StorageError(f"{method} {url} -> gave up")


def check_key_matches(base: str, key: str) -> str:
    """Refuses a key that belongs to another project or is not the service role.

    Supabase's legacy keys are JWTs whose payload names the project and the role. Snapshotting
    the wrong project would produce a clean, verifiable archive of somebody else's files — the
    most expensive kind of success.
    """
    host = urllib.parse.urlparse(base).hostname or ""
    project_ref = host.split(".")[0]
    parts = key.split(".")
    if len(parts) != 3:
        return project_ref  # new-style sb_secret_… keys carry no claims to compare
    try:
        payload = json.loads(base64.urlsafe_b64decode(parts[1] + "=" * (-len(parts[1]) % 4)))
    except (ValueError, json.JSONDecodeError):
        return project_ref
    role = payload.get("role")
    ref = payload.get("ref")
    if role and role != "service_role":
        raise StorageError(f"the key's role is {role}, not service_role — it cannot read private buckets")
    if ref and project_ref and ref != project_ref:
        raise StorageError(f"the key belongs to project {ref} but --url points at {project_ref}")
    return project_ref


def list_buckets(base: str, key: str) -> list[str]:
    raw = _request(f"{base}/storage/v1/bucket", key)
    buckets = json.loads(raw)
    names = [b["name"] for b in buckets]
    if not names:
        raise StorageError("the key can see no bucket at all — is this the right project?")
    return sorted(names)


def list_folder(base: str, key: str, bucket: str, prefix: str) -> list[dict]:
    entries: list[dict] = []
    offset = 0
    while True:
        body = {
            "prefix": prefix,
            "limit": PAGE,
            "offset": offset,
            "sortBy": {"column": "name", "order": "asc"},
        }
        page = json.loads(_request(f"{base}/storage/v1/object/list/{bucket}", key, method="POST", body=body))
        entries.extend(page)
        if len(page) < PAGE:
            return entries
        offset += PAGE


def walk(base: str, key: str, bucket: str, prefix: str = "") -> list[str]:
    files: list[str] = []
    for entry in list_folder(base, key, bucket, prefix):
        path = f"{prefix}/{entry['name']}" if prefix else entry["name"]
        if entry.get("id") is None:  # folder: Storage marks it by the missing object id
            files.extend(walk(base, key, bucket, path))
        else:
            files.append(path)
    return files


def download(base: str, key: str, bucket: str, path: str, target: str) -> tuple[int, str]:
    quoted = "/".join(urllib.parse.quote(part) for part in path.split("/"))
    payload = _request(f"{base}/storage/v1/object/{bucket}/{quoted}", key)
    os.makedirs(os.path.dirname(target), exist_ok=True)
    with open(target, "wb") as fh:
        fh.write(payload)
    return len(payload), hashlib.sha256(payload).hexdigest()


def verify(root: str) -> int:
    """Recomputes every hash in storage.manifest.txt against the files on disk."""
    manifest_path = os.path.join(root, "storage.manifest.txt")
    if not os.path.isfile(manifest_path):
        print(f"no manifest at {manifest_path}", file=sys.stderr)
        return 2
    with open(manifest_path, encoding="utf-8") as fh:
        lines = [line for line in fh.read().splitlines() if line]
    problems = 0
    for line in lines:
        bucket, path, size, digest = line.split("|")
        on_disk = os.path.join(root, bucket, *path.split("/"))
        if not os.path.isfile(on_disk):
            print(f"MISSING {bucket}/{path}", file=sys.stderr)
            problems += 1
            continue
        with open(on_disk, "rb") as fh:
            payload = fh.read()
        if len(payload) != int(size) or hashlib.sha256(payload).hexdigest() != digest:
            print(f"CHANGED {bucket}/{path}", file=sys.stderr)
            problems += 1
    if problems:
        print(f"snapshot mismatch: {problems} of {len(lines)} objects", file=sys.stderr)
        return 1
    print(f"SNAPSHOT VERIFIED — {len(lines)} objects identical")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--url", default=os.environ.get("SUPABASE_URL", ""))
    parser.add_argument("--key", default=os.environ.get("SUPABASE_SERVICE_ROLE_KEY", ""))
    parser.add_argument("--out")
    parser.add_argument("--verify", metavar="DIR")
    parser.add_argument("--bucket", action="append", default=[])
    args = parser.parse_args(argv)

    if args.verify:
        return verify(args.verify)
    if not args.out:
        print("pass --out DIR (or --verify DIR)", file=sys.stderr)
        return 2

    base = args.url.rstrip("/")
    if not base or not args.key:
        print("need --url and --key (or SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY)", file=sys.stderr)
        return 2

    try:
        project = check_key_matches(base, args.key)
        print(f"== snapshotting project {project} ==")
        buckets = args.bucket or list_buckets(base, args.key)
        manifest: list[str] = []
        for bucket in buckets:
            paths = walk(base, args.key, bucket, "")
            if not paths and not args.bucket:
                print(f"   {bucket}: empty")
                continue
            for path in paths:
                target = os.path.join(args.out, bucket, *path.split("/"))
                size, digest = download(base, args.key, bucket, path, target)
                manifest.append(f"{bucket}|{path}|{size}|{digest}")
            print(f"   {bucket}: {len(paths)} objects")
    except StorageError as err:
        print(f"storage snapshot failed: {err}", file=sys.stderr)
        return 1

    manifest.sort()
    with open(os.path.join(args.out, "storage.manifest.txt"), "w", encoding="utf-8") as fh:
        fh.write("\n".join(manifest) + ("\n" if manifest else ""))
    total = sum(int(line.split("|")[2]) for line in manifest)
    print(f"== {len(manifest)} objects, {total} bytes ==")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
