"""Local end-to-end checks: python3 Tests/integration.py .build/transfer-test"""

import random
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


BODY = random.Random(42).randbytes(1024 * 1024)
UPDATED = BODY[::-1]
PAUSE_AT = 128 * 1024
ETAG = '"fixture-v1"'


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        request_range = self.headers.get("Range")
        validator = self.headers.get("If-Range")
        self.server.requests.append((self.path, request_range, validator))
        if self.path == "/redirect":
            self.send_response(302)
            self.send_header("Location", "/full")
            self.end_headers()
            return
        if self.path == "/missing":
            self.send_error(404)
            return

        data, tag, start, status = BODY, ETAG, 0, 200
        if self.path == "/no-tag":
            tag = None
        if request_range:
            if self.path in ("/ignore", "/changed"):
                data, tag = UPDATED, '"fixture-v2"'
            if self.path != "/ignore":
                try:
                    start = int(request_range.removeprefix("bytes=").removesuffix("-"))
                    if not 0 < start < len(data) or request_range != f"bytes={start}-":
                        raise ValueError
                except ValueError:
                    self.send_error(416)
                    return
                status = 206

        self.send_response(status)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(len(data) - start))
        if tag:
            self.send_header("ETag", tag)
        if status == 206:
            self.send_header("Content-Range", f"bytes {start}-{len(data) - 1}/{len(data)}")
        self.end_headers()

        end = len(data) // 2 if self.path == "/truncated" else len(data)
        try:
            for pos in range(start, end, 32768):
                self.wfile.write(data[pos:min(pos + 32768, end)])
                if not request_range and self.path in ("/resume", "/no-tag", "/ignore", "/changed"):
                    time.sleep(0.005)
        except (BrokenPipeError, ConnectionResetError):
            pass  # Pausing intentionally closes the connection.


class TransferTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="落点 integration ")
        self.addCleanup(temp.cleanup)
        self.dest = Path(temp.name) / "测试 文件.bin"
        server.requests.clear()

    def transfer(self, path, *, pause=False, expect=(0,)):
        url = f"http://127.0.0.1:{server.server_port}/{path}"
        cmd = [binary, url, self.dest]
        if pause:
            cmd.append(str(PAUSE_AT))
        proc = subprocess.run(cmd, capture_output=True, timeout=15)
        self.assertIn(proc.returncode, expect, (proc.stdout, proc.stderr))

    def resume(self, path, *, expect=(0,)):
        self.transfer(path, pause=True, expect=(3,))
        self.assertFalse(self.dest.exists())
        server.requests.clear()
        self.transfer(path, expect=expect)
        self.assertTrue(server.requests)
        _, byte_range, validator = server.requests[0]
        if path == "no-tag":
            self.assertIsNone(byte_range)
            self.assertIsNone(validator)
        else:
            self.assertRegex(byte_range or "", r"^bytes=[1-9][0-9]*-$")
            self.assertGreaterEqual(int(byte_range[6:-1]), PAUSE_AT)
            self.assertEqual(validator, ETAG)

    def test_download(self):
        self.transfer("full")
        self.assertEqual(self.dest.read_bytes(), BODY)

    def test_resume_after_process_restart(self):
        self.resume("resume")
        self.assertEqual(self.dest.read_bytes(), BODY)

    def test_restart_without_validator(self):
        self.resume("no-tag")
        self.assertEqual(self.dest.read_bytes(), BODY)

    def test_range_ignored_replaces_partial_file(self):
        self.resume("ignore")
        self.assertEqual(self.dest.read_bytes(), UPDATED)

    def test_reject_mismatched_etag_on_partial_response(self):
        self.resume("changed", expect=(1,))
        self.assertFalse(self.dest.exists())

    def test_redirect(self):
        self.transfer("redirect")
        self.assertEqual(self.dest.read_bytes(), BODY)

    def test_missing(self):
        self.transfer("missing", expect=(1,))
        self.assertFalse(self.dest.exists())

    def test_interrupted_response(self):
        self.transfer("truncated", expect=(1,))
        self.assertFalse(self.dest.exists())

    def test_preserve_existing_file(self):
        original = b"keep this file"
        self.dest.write_bytes(original)
        self.transfer("full", expect=(0, 1))
        self.assertEqual(self.dest.read_bytes(), original)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    binary = Path(sys.argv.pop()).resolve(strict=True)
    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        server.requests = []
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            unittest.main(verbosity=2)
        finally:
            server.shutdown()
