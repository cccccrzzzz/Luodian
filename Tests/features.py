"""Queue features on loopback. No browser, notification permission or user queue."""
import collections
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import subprocess
import sys
import tempfile
import threading
import time
from urllib.parse import urlsplit


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        path = urlsplit(self.path).path
        with lock:
            hits[path].append(self.headers.get("Range"))
            first = len(hits[path]) == 1
        if path == "/missing":
            self.send_error(404)
            return
        if (path == "/retry" and first) or path in ("/delay", "/no-retry"):
            self.send_response(503)
            self.send_header("Retry-After", "3" if path == "/retry" else "200")
            self.end_headers()
            return
        data = b"a" * 1048576
        offset = 0
        if "Range" in self.headers:
            assert self.headers.get("If-Range") == '"v1"'
            offset = int(self.headers["Range"][6:-1])
            self.send_response(206)
            self.send_header("Content-Range", f"bytes {offset}-{len(data) - 1}/{len(data)}")
        else:
            self.send_response(200)
        self.send_header("Content-Length", str(len(data) - offset))
        self.send_header("ETag", '"v1"')
        self.end_headers()
        try:
            if path == "/cutoff" and first:
                # Give URLSession time to deliver the prefix before EOF.
                for pos in range(0, 131072, 32768):
                    self.wfile.write(data[pos:pos + 32768])
                    time.sleep(0.04)
                time.sleep(0.25)
            else:
                self.wfile.write(data[offset:])
        except (ConnectionResetError, BrokenPipeError):
            pass


hits = collections.defaultdict(list)
lock = threading.Lock()
with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        with tempfile.TemporaryDirectory(prefix="Nibble features ") as directory:
            subprocess.run([sys.argv[1], f"http://127.0.0.1:{server.server_port}", directory], check=True, timeout=35)
            assert hits["/cutoff"] == [None, "bytes=131072-"], hits
            assert len(hits["/slow"]) == 2 and hits["/slow"][1], hits
            assert hits["/retry"] == [None, None], hits
            assert hits["/missing"] == hits["/a.ZIP"] == hits["/delay"] == [None], hits
            assert hits["/no-retry"] == [None], hits
            assert not any(p in hits for p in ("/never", "/test.mov", "/fail.zip", "/verify-offline")), hits
            print("Features: HTTP request counts and If-Range offsets OK")
    finally:
        server.shutdown()
