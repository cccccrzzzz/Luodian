"""Render both appearances without taking keyboard focus. Test the actual Download button."""
from http.server import BaseHTTPRequestHandler, HTTPServer
import subprocess
import threading


class Local(BaseHTTPRequestHandler):
    def do_GET(self):
        assert self.path == "/sample.bin"
        data = b"Luodian window test"
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        pass


with HTTPServer(("127.0.0.1", 0), Local) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        subprocess.run([".build/window-test", ".build/previews",
                        f"http://127.0.0.1:{server.server_port}/sample.bin"], check=True, timeout=15)
    finally:
        server.shutdown()
