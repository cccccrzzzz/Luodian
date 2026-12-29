"""Run the queue driver against a loopback server with a two-request barrier."""

import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        with lock:
            requests.append(self.path)
            if len(requests) == 2:
                both_started.set()
        # A serial downloader cannot get past this barrier.
        if not both_started.wait(5):
            self.send_error(503)
            return
        body = self.path.encode() * 4096
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


if __name__ == "__main__":
    requests = []
    lock = threading.Lock()
    both_started = threading.Event()
    paths = [f"/sample.bin?secret={i}" for i in range(1, 4)]
    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            with tempfile.TemporaryDirectory(prefix="落点 queue ") as folder:
                url = f"http://127.0.0.1:{server.server_port}/sample.bin"
                subprocess.run([sys.argv[1], url, folder], timeout=15, check=True)
                assert sorted(requests[:2]) == paths[:2] and requests[2:] == paths[2:], requests
                for name, path in zip(("sample.bin", "sample (1).bin", "sample (2).bin"), paths):
                    assert (Path(folder) / name).read_bytes() == path.encode() * 4096, name
                print("Queue OK: two concurrent transfers, names, persistence, URL privacy, cleanup")
        finally:
            server.shutdown()
