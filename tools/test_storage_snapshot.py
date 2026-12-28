#!/usr/bin/env python3
"""Proves tools/storage_snapshot.py against a stub of the Storage API — no network, no project.

The walker is the part that can silently lose files: pagination, folders versus objects, and
paths with spaces or Arabic names. Each of those is asserted here.
"""

from __future__ import annotations

import base64
import hashlib
import json
import os
import tempfile
import threading
import unittest
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import storage_snapshot


def jwt(role: str, ref: str) -> str:
    def seg(payload: dict) -> str:
        return base64.urlsafe_b64encode(json.dumps(payload).encode()).decode().rstrip("=")

    return f"{seg({'alg': 'HS256'})}.{seg({'role': role, 'ref': ref})}.signature"


def content_for(bucket: str, path: str) -> bytes:
    return f"{bucket}/{path}".encode() * 3


class Stub(BaseHTTPRequestHandler):
    files = {}
    expect_key = "service-role"

    def log_message(self, *args):  # keep the test output readable
        pass

    def _json(self, payload, code=200):
        body = json.dumps(payload).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _authorised(self) -> bool:
        if self.headers.get("apikey") != self.expect_key:
            self._json({"message": "unauthorized"}, 401)
            return False
        return True

    def do_GET(self):  # noqa: N802
        if not self._authorised():
            return
        if self.path == "/storage/v1/bucket":
            names = sorted({bucket for bucket, _ in self.files})
            return self._json([{"name": n, "public": False} for n in names])
        if self.path.startswith("/storage/v1/object/"):
            rest = self.path[len("/storage/v1/object/"):]
            bucket, _, path = rest.partition("/")
            path = urllib.parse.unquote(path)
            if (bucket, path) not in self.files:
                return self._json({"message": "not found"}, 404)
            body = content_for(bucket, path)
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        self._json({"message": "not found"}, 404)

    def do_POST(self):  # noqa: N802
        if not self._authorised():
            return
        prefix_path = "/storage/v1/object/list/"
        if not self.path.startswith(prefix_path):
            return self._json({"message": "not found"}, 404)
        bucket = urllib.parse.unquote(self.path[len(prefix_path):])
        length = int(self.headers.get("Content-Length") or 0)
        body = json.loads(self.rfile.read(length) or b"{}")
        prefix = body.get("prefix", "")
        limit = body.get("limit", 100)
        offset = body.get("offset", 0)

        # Build the immediate children of `prefix`: folders first, then objects, by name.
        children: dict[str, dict] = {}
        lead = f"{prefix}/" if prefix else ""
        for b, path in self.files:
            if b != bucket or not path.startswith(lead):
                continue
            tail = path[len(lead):]
            if "/" in tail:
                children.setdefault(tail.split("/")[0], {"name": tail.split("/")[0], "id": None})
            else:
                children.setdefault(tail, {"name": tail, "id": "obj-" + tail, "metadata": {}})
        ordered = sorted(children.values(), key=lambda e: e["name"])
        return self._json(ordered[offset:offset + limit])


class KeyGuardTest(unittest.TestCase):
    def test_matching_project_and_role_passes(self):
        got = storage_snapshot.check_key_matches("https://abcdefgh.supabase.co", jwt("service_role", "abcdefgh"))
        self.assertEqual(got, "abcdefgh")

    def test_another_project_is_refused(self):
        with self.assertRaises(storage_snapshot.StorageError):
            storage_snapshot.check_key_matches("https://abcdefgh.supabase.co", jwt("service_role", "zzzzzzzz"))

    def test_a_publishable_key_is_refused_by_role(self):
        with self.assertRaises(storage_snapshot.StorageError):
            storage_snapshot.check_key_matches("https://abcdefgh.supabase.co", jwt("anon", "abcdefgh"))

    def test_new_style_key_without_claims_is_left_to_the_api(self):
        self.assertEqual(
            storage_snapshot.check_key_matches("https://abcdefgh.supabase.co", "sb_secret_not_a_jwt"),
            "abcdefgh",
        )


class StorageSnapshotTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        files = {}
        # 250 objects in one bucket forces three pages at PAGE=100.
        for i in range(250):
            files[("order-models", f"orders/{i:03d}/model.jpg")] = True
        files[("order-models", "orders/001/photo with space.png")] = True
        files[("order-models", "صور/موديل عربي.webp")] = True
        files[("employee-documents", "emp-1/id.jpg")] = True
        Stub.files = files
        Stub.expect_key = "service-role"
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Stub)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.base = f"http://127.0.0.1:{self.server.server_port}"

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.tmp.cleanup()

    def run_tool(self, key="service-role", *extra):
        return storage_snapshot.main(
            ["--url", self.base, "--key", key, "--out", self.tmp.name, *extra]
        )

    def manifest(self):
        with open(os.path.join(self.tmp.name, "storage.manifest.txt"), encoding="utf-8") as fh:
            return [line for line in fh.read().splitlines() if line]

    def test_every_object_is_downloaded_hashed_and_written_out(self):
        self.assertEqual(self.run_tool(), 0)
        lines = self.manifest()
        self.assertEqual(len(lines), 253, "all objects across both buckets, including nested and non-ASCII")
        for line in lines:
            bucket, path, size, digest = line.split("|")
            self.assertEqual(int(size), len(content_for(bucket, path)))
            self.assertEqual(digest, hashlib.sha256(content_for(bucket, path)).hexdigest())
            on_disk = os.path.join(self.tmp.name, bucket, *path.split("/"))
            self.assertTrue(os.path.isfile(on_disk), on_disk)

    def test_verify_recomputes_the_manifest(self):
        self.assertEqual(self.run_tool(), 0)
        self.assertEqual(storage_snapshot.main(["--verify", self.tmp.name]), 0)
        victim = os.path.join(self.tmp.name, "employee-documents", "emp-1", "id.jpg")
        with open(victim, "wb") as fh:
            fh.write(b"tampered")
        self.assertEqual(storage_snapshot.main(["--verify", self.tmp.name]), 1)

    def test_wrong_key_fails_loudly(self):
        self.assertEqual(self.run_tool("publishable"), 1)

    def test_missing_credentials_are_a_usage_error(self):
        self.assertEqual(self.run_tool(""), 2)


if __name__ == "__main__":
    unittest.main(verbosity=2)
