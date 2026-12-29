"""Optional, hash-checked comparisons. By default both servers are loopback only."""
import argparse
import hashlib
import os
from pathlib import Path
import re
import signal
import statistics
import subprocess
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MIB = 1 << 20
STEP = 64 * 1024
PUBLIC = {
    "node": ("https://nodejs.org/dist/v22.14.0/node-v22.14.0-darwin-arm64.tar.gz", 47035396,
             "e9404633bc02a5162c5c573b1e2490f5fb44648345d64a958b17e325729a5e42"),
    "alpine": ("https://dl-cdn.alpinelinux.org/alpine/v3.22/releases/x86_64/alpine-standard-3.22.2-x86_64.iso",
               283115520, "f6a265f0696d328c8f87814a0d6bfa362d1434e500cb80a48796b1c9d204cee0"),
}


def block(index):
    return hashlib.shake_128(str(index).encode()).digest(STEP)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        s = self.server
        header = self.headers.get("Range")
        begin, end = 0, s.size
        if header:
            match = re.fullmatch(r"bytes=(\d+)-(\d+)", header)
            if not match or self.headers.get("If-Range") != '"benchmark"':
                self.send_error(416)
                return
            begin, end = map(int, match.groups())
            end += 1
        self.send_response(206 if header else 200)
        self.send_header("ETag", '"benchmark"')
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(end - begin))
        if header:
            self.send_header("Content-Range", f"bytes {begin}-{end-1}/{s.size}")
        self.end_headers()
        deadline = 0.0
        try:
            while begin < end:
                index, offset = divmod(begin, STEP)
                data = block(index)[offset:offset + end - begin]
                with s.lock:
                    now = time.perf_counter()
                    if s.shared:
                        deadline = s.deadline
                    # Account for scheduler oversleep on the previous block. Charging
                    # it on every send would bias the shared-cap case against one lane.
                    deadline = max(now - 0.03, deadline or now) + len(data) / s.rate
                    if s.shared:
                        s.deadline = deadline
                time.sleep(max(0.0, deadline - time.perf_counter()))
                self.wfile.write(data)
                begin += len(data)
        except (ConnectionResetError, BrokenPipeError):
            pass


def compare(name, url, size, sha, args):
    samples = {1: [], 8: []}
    for i in range(1 if args.check_only else args.pairs):
        order = [1, 8] if i % 2 == 0 else [8, 1]
        for limit in ([8] if args.check_only else order):
            binary = args.baseline if limit == 1 and args.baseline else args.binary
            with tempfile.TemporaryDirectory(prefix="Luodian-bench-") as root:
                out = Path(root) / "sample.bin"
                env = dict(os.environ, LUODIAN_TEST_STREAMS=str(limit))
                start = time.perf_counter()
                with subprocess.Popen(["/usr/bin/time", "-l", binary, url, out], env=env,
                                      start_new_session=True, stdout=subprocess.PIPE,
                                      stderr=subprocess.PIPE, text=True) as proc:
                    try:
                        stdout, stderr = proc.communicate(timeout=300)
                    except BaseException:
                        if proc.poll() is None:
                            os.killpg(proc.pid, signal.SIGTERM)
                        raise
                elapsed = time.perf_counter() - start
                if proc.returncode:
                    raise RuntimeError(stdout + stderr)
                digest = hashlib.sha256()
                with out.open("rb") as f:
                    for chunk in iter(lambda: f.read(MIB), b""):
                        digest.update(chunk)
                if out.stat().st_size != size or digest.hexdigest() != sha:
                    raise RuntimeError("file verification failed")
                memory = re.search(r"(\d+)\s+peak memory footprint", stderr)
                peak = f"{int(memory[1])/MIB:.1f} MiB" if memory else "n/a"
                samples[limit].append(elapsed)
                print(f"{name} {'single' if limit == 1 else 'auto'} {elapsed:.3f}s "
                      f"{size/MIB/elapsed:.2f} MiB/s {stdout.strip()} footprint {peak} SHA-256 OK", flush=True)
    if args.check_only:
        return
    a, b = (statistics.median(v) for v in samples.values())
    print(f"{name} median single={a:.3f}s auto={b:.3f}s throughput={a/b:.3f}x time={(b/a-1)*100:+.1f}%", flush=True)


def local(name, args):
    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        server.lock = threading.Lock()
        server.deadline = 0.0
        server.shared = name == "shared"
        server.rate = args.rate * MIB
        server.size = args.mib * MIB
        digest = hashlib.sha256()
        for i in range(server.size // STEP):
            digest.update(block(i))
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            compare(name, f"http://127.0.0.1:{server.server_port}/sample.bin",
                    server.size, digest.hexdigest(), args)
        finally:
            server.shutdown()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--baseline", type=Path, help="Optional old single-stream executable")
    parser.add_argument("--pairs", type=int, default=2)
    parser.add_argument("--mib", type=int, default=64, help="Local payload size in MiB")
    parser.add_argument("--rate", type=float, default=16, help="Local quota in MiB/s")
    parser.add_argument("--check-only", action="store_true", help="Run the automatic engine once without a baseline")
    parser.add_argument("--public", choices=PUBLIC, help="Opt into real internet traffic instead of loopback")
    args = parser.parse_args()
    if min(args.mib, args.rate, args.pairs) <= 0:
        parser.error("positive parameters required")
    if args.public:
        compare(args.public, *PUBLIC[args.public], args)
    else:
        for case in (["per-request"] if args.check_only else ["per-request", "shared"]):
            local(case, args)
