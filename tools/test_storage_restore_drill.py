#!/usr/bin/env python3
"""Proves the Storage restore drill against a stub of the Storage API — no network, no project.

The drill writes to a live project, so the tests care as much about what it leaves behind as about
what it proves: a rehearsal that forgets to clean up, or that touches a bucket it did not create,
would be worse than no rehearsal at all.
"""

from __future__ import annotations

import hashlib
import json
import os
import tempfile
import threading
import unittest
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import storage_restore_drill


class Stub(BaseHTTPRequestHandler):
    buckets: dict[str, dict[str, bytes]] = {}
    expect_key = "service-role"
    corrupt = False

    def log_message(self, *args):
        pass

    def _send(self, code=200, payload: bytes = b""):
        self.send_response(code)
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def _body(self) -> bytes:
        length = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(length)

    def _authorised(self) -> bool:
        if self.headers.get("apikey") != self.expect_key:
            self._send(401, b'{"message":"unauthorized"}')
            return False
        return True

    def do_GET(self):  # noqa: N802
        if not self._authorised():
            return
        if self.path.startswith("/storage/v1/bucket/"):
            name = urllib.parse.unquote(self.path[len("/storage/v1/bucket/"):])
            if name in self.buckets:
                return self._send(200, json.dumps({"name": name, "public": False}).encode())
            return self._send(404, b'{"message":"not found"}')
        if self.path.startswith("/storage/v1/object/"):
            bucket, _, path = self.path[len("/storage/v1/object/"):].partition("/")
            path = urllib.parse.unquote(path)
            data = self.buckets.get(bucket, {}).get(path)
            if data is None:
                return self._send(404, b'{"message":"not found"}')
            return self._send(200, data + (b"corrupt" if self.corrupt else b""))
        self._send(404, b'{"message":"not found"}')

    def do_POST(self):  # noqa: N802
        if not self._authorised():
            return
        if self.path == "/storage/v1/bucket":
            payload = json.loads(self._body())
            self.buckets[payload["name"]] = {}
            return self._send(200, b"{}")
        if self.path.startswith("/storage/v1/object/"):
            bucket, _, path = self.path[len("/storage/v1/object/"):].partition("/")
            path = urllib.parse.unquote(path)
            if bucket not in self.buckets:
                return self._send(404, b'{"message":"no bucket"}')
            self.buckets[bucket][path] = self._body()
            return self._send(200, b'{"Key":"ok"}')
        self._send(404, b'{"message":"not found"}')

    def do_DELETE(self):  # noqa: N802
        if not self._authorised():
            return
        if self.path.startswith("/storage/v1/bucket/"):
            name = urllib.parse.unquote(self.path[len("/storage/v1/bucket/"):])
            bucket = self.buckets.get(name)
            if bucket is None:
                return self._send(404, b'{"message":"not found"}')
            if bucket:
                return self._send(400, b'{"message":"bucket not empty"}')
            del self.buckets[name]
            return self._send(200, b"{}")
        if self.path.startswith("/storage/v1/object/"):
            bucket, _, path = self.path[len("/storage/v1/object/"):].partition("/")
            path = urllib.parse.unquote(path)
            self.buckets.get(bucket, {}).pop(path, None)
            return self._send(200, b"{}")
        self._send(404, b'{"message":"not found"}')


class DrillTest(unittest.TestCase):
    def setUp(self):
        Stub.buckets = {}
        Stub.expect_key = "service-role"
        Stub.corrupt = False
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Stub)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.base = f"http://127.0.0.1:{self.server.server_port}"
        self.tmp = tempfile.TemporaryDirectory()
        self.root = os.path.join(self.tmp.name, "storage")
        os.makedirs(os.path.join(self.root, "order-models", "orders", "1"))
        files = {
            "orders/1/model.jpg": b"jpeg-bytes",
            "orders/1/photo with space.png": b"png-bytes",
            "صور/موديل عربي.webp": b"webp-bytes",
        }
        lines = []
        for bucket in ("order-models", "employee-documents"):
            for path, payload in files.items():
                local = os.path.join(self.root, bucket, *path.split("/"))
                os.makedirs(os.path.dirname(local), exist_ok=True)
                with open(local, "wb") as fh:
                    fh.write(payload)
                lines.append(f"{bucket}|{path}|{len(payload)}|{hashlib.sha256(payload).hexdigest()}")
        with open(os.path.join(self.root, "storage.manifest.txt"), "w", encoding="utf-8") as fh:
            fh.write("\n".join(sorted(lines)) + "\n")
        self.count = len(lines)

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.tmp.cleanup()

    def run_drill(self, bucket="gfs-restore-drill", key="service-role"):
        return storage_restore_drill.main(
            ["--url", self.base, "--key", key, "--dir", self.root, "--bucket", bucket]
        )

    def test_round_trip_cleans_up_after_itself(self):
        self.assertEqual(self.run_drill(), 0)
        self.assertEqual(Stub.buckets, {}, "the throwaway bucket and every object must be gone")

    def test_a_bucket_without_the_marker_suffix_is_refused(self):
        self.assertEqual(self.run_drill(bucket="order-models"), 1)
        self.assertEqual(Stub.buckets, {})

    def test_an_existing_bucket_is_never_dropped(self):
        Stub.buckets["gfs-restore-drill"] = {"keep/me.jpg": b"mine"}
        self.assertEqual(self.run_drill(), 1)
        self.assertEqual(Stub.buckets["gfs-restore-drill"], {"keep/me.jpg": b"mine"})

    def test_a_file_that_comes_back_different_fails_the_drill(self):
        Stub.corrupt = True
        self.assertEqual(self.run_drill(), 1)
        self.assertEqual(Stub.buckets, {}, "cleanup has to run even when the verdict is a failure")


if __name__ == "__main__":
    unittest.main(verbosity=2)
