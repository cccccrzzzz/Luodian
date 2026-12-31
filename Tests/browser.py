"""Native Messaging wire format, link admission, anonymous HEAD and live status."""
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import threading
import time
import uuid


class Source(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_HEAD(self):
        assert not self.headers.get("Cookie") and not self.headers.get("Authorization")
        if self.path == "/redirect":
            self.send_response(302)
            self.send_header("Location", "/sample.bin")
        elif self.path == "/private":
            self.send_response(401)
            self.send_header("WWW-Authenticate", 'Basic realm="test"')
        else:
            self.send_response(200)
            self.send_header("Content-Type", "text/html" if self.path == "/form" else "application/octet-stream")
            self.send_header("Content-Length", str(len(payload)))
        self.end_headers()

    def do_GET(self):
        assert not self.headers.get("Cookie") and not self.headers.get("Authorization")
        self.do_HEAD()
        self.wfile.write(payload)


def until(predicate):
    deadline = time.monotonic() + 9
    while time.monotonic() < deadline:
        if predicate():
            return
        time.sleep(0.06)
    raise RuntimeError("Native Messaging timeout")


def send(verb, **params):
    data = json.dumps(dict(type=verb, **params)).encode()
    wire = struct.pack("=I", len(data)) + data
    # A frame is not guaranteed to arrive in a single read.
    for chunk in (wire[:2], wire[2:12], wire[12:]):
        host.stdin.write(chunk)
        host.stdin.flush()
    header = host.stdout.read(4)
    assert len(header) == 4, host.poll()
    length, = struct.unpack("=I", header)
    assert 0 < length < 2**20
    reply = host.stdout.read(length)
    assert b"secret=" not in reply and bytes(str(folder), "utf8") not in reply
    return json.loads(reply)


payload = b"nibble!!" * 131072
origin = "chrome-extension://algiahdmicglfchgckhoahhphmlopaoe/"
with tempfile.TemporaryDirectory(prefix="Nibble bridge ") as root, ThreadingHTTPServer(("127.0.0.1", 0), Source) as server:
    folder = Path(root)
    bridge = folder / "Browser"
    bridge.mkdir()
    (bridge / "channel").write_text(str(uuid.uuid4()))
    (bridge / "application").write_text(str(folder / "Nibble.app"))
    exe = str(bridge / "NibbleBridge")
    shutil.copy2(sys.argv[1], exe)
    assert subprocess.run([exe, "chrome-extension://invalid/"], input=b"", timeout=5).returncode == 2
    assert subprocess.run([exe, origin], input=struct.pack("=I", 65537), timeout=5).returncode == 4
    host = subprocess.Popen([exe, origin], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    app = None
    try:
        assert send("status") == {"ok": True, "running": False}
        app = subprocess.Popen([sys.argv[2], root])
        until(lambda: (folder / "ready").exists())
        assert send("status")["count"] == 0
        for invalid in ["file:///etc/hosts", "data:example", "http://name:secret@localhost/a", "https://a/a\nhttps://b/b"]:
            assert send("add", url=invalid)["ok"] is False
        base = f"http://127.0.0.1:{server.server_port}"
        for path in ["/redirect", "/form", "/private"]:
            assert send("prepare", url=base + path, size=len(payload))["ok"] is False
        link = base + "/sample.bin?secret=only-for-the-download"
        assert not send("prepare", url=link, size=len(payload) + 1)["ok"]
        assert send("prepare", url=link, size=len(payload))["ok"]
        assert send("take", url=link, size=len(payload))["added"]
        assert not send("take", url=link, size=len(payload))["added"]
        assert send("add", url=base + "/manual.bin")["added"]
        status = send("status")
        assert status["count"] == 2 and status["jobs"][0]["phase"] == "active", status
        until(lambda: send("status")["count"] == 0)
        assert (folder / "sample.bin").read_bytes() == (folder / "manual.bin").read_bytes() == payload
        assert "secret=" not in (folder / "queue.json").read_text()
        (folder / "stop").touch()
        assert app.wait(timeout=5) == 0
        host.stdin.close()
        assert host.wait(timeout=3) == 0
        print("Native Messaging OK: framing, origin, anonymous checks, live progress, dedup, byte checks, disconnect")
    finally:
        for process in [host, app]:
            if process and process.poll() is None:
                process.terminate()
                process.wait(timeout=5)
        server.shutdown()
