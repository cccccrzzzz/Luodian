"""Loopback checks for the actual Swift + Rust transfer executable. No network fixtures."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MIB = 1 << 20
TAG = '"fixture-v1"'
SIZE = 12 * MIB + 317
PAYLOAD = hashlib.shake_128(b"position dependent").digest(SIZE)
NEW = PAYLOAD[::-1]


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        server = self.server
        mode, body = server.mode, server.body
        request = self.headers.get("Range")
        with server.lock:
            server.history.append((self.path, request, self.headers.get("If-Range")))
        if self.path == "/redirect":
            self.send_response(302)
            self.send_header("Location", "/real")
            self.end_headers()
            return
        if mode == "changed":
            body = NEW
        tag = '"fixture-v2"' if mode == "changed" else TAG
        if mode == "weak":
            tag = "W/" + tag
        start, end = 0, len(body)
        partial = request and mode not in ("ignored", "changed")
        if partial:
            match = re.fullmatch(r"bytes=(\d+)-(\d+)", request)
            if not match or mode == "416":
                self.send_error(416)
                return
            start, last = map(int, match.groups())
            end = last + 1
            if not 0 <= start < end <= len(body):
                self.send_error(416)
                return
            if mode in ("tag", "bounds", "encoding"):
                # Any data accepted from this bad response would corrupt the result.
                body = NEW
            if mode == "tag":
                tag = '"different"'
        self.send_response(206 if partial else 200)
        if mode != "unadvertised":
            self.send_header("Accept-Ranges", "none" if mode == "none" else "bytes")
        if mode != "no-tag":
            self.send_header("ETag", tag)
        self.send_header("Content-Length", str(end - start))
        if partial:
            advertised = start + 1 if mode == "bounds" else start
            self.send_header("Content-Range", f"bytes {advertised}-{end - 1}/{len(body)}")
            if mode == "encoding":
                self.send_header("Content-Encoding", "gzip")
        self.end_headers()
        try:
            # Give both halves time to advance, even on very fast Macs.
            delay = 0.0015
            if mode == "slow":
                delay = 0.065
            if mode == "queue":
                delay = 0.009  # Allow the UI's quarter-second progress sample before completion.
            if mode == "skew":
                delay = 0.018 if not request else 0.0005
            if mode == "stall" and not request:
                delay = 0.058
            if mode == "stall" and partial and start == SIZE // 2:
                self.wfile.write(body[start:start + 65536])
                self.server.reassigned.wait(timeout=9)
                return
            if mode == "stall" and partial:
                self.server.reassigned.set()
            if mode == "truncated" and partial:
                end = min(end, start + 4096)
            if mode == "slow-probe" and partial:
                time.sleep(0.5)
            for pos in range(start, end, 65536):
                self.wfile.write(body[pos:min(pos + 65536, end)])
                time.sleep(delay)
        except (BrokenPipeError, ConnectionResetError):
            pass  # Retired streams and pauses intentionally close sockets.


class SegmentTests(unittest.TestCase):
    def setUp(self):
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.server.mode = "normal"
        self.server.body = PAYLOAD
        self.server.history = []
        self.server.lock = threading.Lock()
        threading.Thread(target=self.server.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        temp = tempfile.TemporaryDirectory(prefix="落点 multi ")
        self.addCleanup(temp.cleanup)
        self.target = Path(temp.name) / "分段测试.bin"
        self.path = "/file?token=not-for-the-checkpoint"

    @property
    def command(self):
        return [binary, f"http://127.0.0.1:{self.server.server_port}{self.path}", self.target]

    @property
    def requests(self):
        with self.server.lock:
            return list(self.server.history)

    def clear(self):
        with self.server.lock:
            self.server.history.clear()

    def run_transfer(self, pause=0, expect=0, limit=8, cap=0):
        cmd = self.command
        if pause:
            cmd.append(str(pause))
        env = dict(os.environ, LUODIAN_TEST_STREAMS=str(limit), NIBBLE_TEST_MIB_S=str(cap))
        proc = subprocess.run(cmd, text=True, capture_output=True, timeout=15, env=env)
        self.assertEqual(proc.returncode, expect, (proc.stdout, proc.stderr, self.requests))
        return proc.stdout

    def verify(self, body=PAYLOAD):
        self.assertEqual(self.target.stat().st_size, len(body))
        self.assertEqual(hashlib.sha256(self.target.read_bytes()).digest(), hashlib.sha256(body).digest())
        quarantine = subprocess.check_output(["/usr/bin/xattr", "-p", "com.apple.quarantine", self.target])
        self.assertIn(b";Nibble;", quarantine)
        self.assertEqual(list(self.target.parent.glob(".luodian-*")), [])

    def pause(self):
        info = self.run_transfer(3 * MIB, expect=3)
        self.assertFalse(self.target.exists())
        self.part, = self.target.parent.glob("*.part")
        self.meta, = self.target.parent.glob("*.resume")
        self.assertEqual(self.part.stat().st_size, SIZE)
        raw = self.meta.read_text()
        self.assertNotIn("not-for-the-checkpoint", raw)
        self.record = json.loads(raw)["record"]
        self.assertEqual(self.record["inode"], self.part.stat().st_ino)
        self.assertEqual(self.record["tag"], TAG)
        gaps = self.record["missing"]
        self.assertEqual(len(gaps), 2)
        self.assertGreater(gaps[0]["start"], 0)
        self.assertGreater(gaps[1]["start"], gaps[0]["end"])
        actual = SIZE - sum(g["end"] - g["start"] for g in gaps)
        self.assertEqual(actual, int(info.split()[1]))
        self.assertGreaterEqual(actual, 3 * MIB)
        self.assertLess(actual, SIZE)
        self.clear()

    def test_parallel_body_and_redirect(self):
        self.path = "/redirect"
        output = self.run_transfer()
        self.verify()
        self.assertIn("peak 2", output)
        self.assertEqual(self.requests[0][0], self.path)
        self.assertEqual(self.requests[1], ("/real", None, None))
        self.assertTrue(all(p == "/real" and r and t == TAG for p, r, t in self.requests[2:]))

    def test_four_lanes(self):
        self.server.body = hashlib.shake_128(b"four lanes").digest(64 * MIB + 33)
        self.assertIn("peak 4", self.run_transfer())
        self.verify(self.server.body)
        self.assertGreaterEqual(len(self.requests), 4)
        self.assertTrue(all(r and t == TAG for _, r, t in self.requests[1:]))

    def test_only_missing_ranges_after_relaunch(self):
        self.pause()
        self.run_transfer()
        self.verify()
        self.assertEqual(self.record["inode"], self.target.stat().st_ino)
        for _, header, validator in self.requests:
            self.assertEqual(validator, TAG)
            a, b = map(int, re.fullmatch(r"bytes=(\d+)-(\d+)", header).groups())
            self.assertTrue(any(g["start"] <= a <= b < g["end"] for g in self.record["missing"]))
        self.assertTrue(all(any(r.startswith(f"bytes={g['start']}-") for _, r, _ in self.requests)
                            for g in self.record["missing"]))

    def test_after_unclean_shutdown(self):
        self.server.mode = "slow"
        proc = subprocess.Popen(self.command)
        try:
            until = time.monotonic() + 7
            while time.monotonic() < until:
                for path in self.target.parent.glob("*.resume"):
                    record = json.loads(path.read_text())["record"]
                    if len(record["missing"]) > 1 and record["missing"][0]["start"] > 0:
                        break
                else:
                    time.sleep(0.05)
                    continue
                break
            else:
                self.fail("no periodic checkpoint")
        finally:
            proc.kill()
            proc.wait(timeout=5)
        self.assertFalse(self.target.exists())
        self.clear()
        self.server.mode = "normal"
        self.run_transfer()
        self.verify()
        self.assertEqual(self.requests[0][2], TAG)
        self.assertEqual(self.target.stat().st_ino, record["inode"])

    def test_changed_resource_on_resume_uses_clean_body(self):
        self.pause()
        self.server.mode = "changed"
        self.run_transfer()
        self.verify(NEW)
        self.assertEqual(len(self.requests), 2)
        self.assertEqual(self.requests[0][2], TAG)
        self.assertEqual(self.requests[1][1:], (None, None))

    def test_rejected_resumed_range_restarts_once(self):
        self.pause()
        self.server.mode = "bounds"
        self.run_transfer()
        self.verify()
        self.assertEqual(len(self.requests), 2)
        self.assertIsNone(self.requests[-1][1])

    def test_incomplete_ranges_never_publish(self):
        self.pause()
        self.server.mode = "truncated"
        self.run_transfer(expect=1)
        self.assertFalse(self.target.exists())
        self.assertTrue(self.meta.exists())
        self.server.mode = "normal"
        self.run_transfer()
        self.verify()

    def test_discard_bad_map_or_wrong_inode(self):
        for case in ("checksum", "truncated", "absent", "wrong-file"):
            with self.subTest(case=case):
                self.target = self.target.with_name(case + ".bin")
                self.pause()
                if case == "wrong-file":
                    other = self.part.with_name("replacement")
                    other.write_bytes(NEW)
                    other.replace(self.part)
                elif case == "checksum":
                    doc = json.loads(self.meta.read_text())
                    doc["record"]["missing"][0]["start"] += 123
                    self.meta.write_text(json.dumps(doc))
                elif case == "truncated":
                    self.meta.write_text("{")
                else:
                    self.meta.unlink()
                self.run_transfer()
                self.assertIsNone(self.requests[0][1])
                self.verify()
                self.target.unlink()
                self.clear()

    def test_work_stealing(self):
        self.server.mode = "skew"
        self.run_transfer()
        self.verify()
        self.assertGreater(len(self.requests), 2)
        # A fast lane actually took a suffix of the slower first half.
        self.assertTrue(any(int(r.split("-")[1]) < SIZE // 2 for _, r, _ in self.requests[2:]))

    def test_stalled_worker_hands_off_only_unwritten_bytes(self):
        self.server.mode = "stall"
        self.server.reassigned = threading.Event()
        self.run_transfer()
        self.verify()
        self.assertTrue(self.server.reassigned.is_set())
        self.assertEqual(self.requests[2][1], f"bytes={SIZE // 2 + 65536}-{SIZE - 1}")

    def test_bad_probe_keeps_the_original_stream(self):
        for mode in ("ignored", "416", "bounds", "tag", "encoding", "slow-probe"):
            with self.subTest(mode=mode):
                self.target = self.target.with_name(mode + ".bin")
                self.clear()
                self.server.mode = mode
                self.run_transfer()
                self.verify()
                self.assertEqual(len(self.requests), 2)
                self.assertEqual(self.requests[0][1], None)
                self.assertEqual(self.requests[1][2], TAG)
                self.target.unlink()
                self.clear()

    def test_single_stream_and_unadvertised_ranges(self):
        for mode in ("none", "weak", "no-tag", "normal", "unadvertised"):
            with self.subTest(mode=mode):
                self.target = self.target.with_name(mode + ".bin")
                self.clear()
                self.server.mode = mode
                self.run_transfer(limit=1 if mode == "normal" else 8)
                self.verify()
                self.assertEqual(len(self.requests) > 1, mode == "unadvertised")
                self.target.unlink()
                self.clear()

    def test_destination_conflict(self):
        self.target.write_bytes(b"keep")
        self.run_transfer(expect=1)
        self.assertEqual(self.target.read_bytes(), b"keep")

    def test_directory_at_resume_path_is_not_removed(self):
        identifier = hashlib.sha256(f"{self.command[1]}\n{self.target}".encode()).hexdigest()
        directory = self.target.parent / f".luodian-{identifier}.resume"
        directory.mkdir()
        sentinel = directory / "keep"
        sentinel.write_text("do not remove")
        self.run_transfer(expect=1)
        self.assertEqual(sentinel.read_text(), "do not remove")
        self.assertFalse(self.target.exists())

    def test_limited_single_lane_resume(self):
        info = self.run_transfer(3 * MIB, expect=3, cap=4)
        offset = int(info.split()[1])
        self.assertTrue(3 * MIB <= offset < SIZE)
        self.assertIsNone(self.requests[0][1])
        self.assertEqual(self.requests[1][1], f"bytes={2*MIB}-{4*MIB-1}")
        self.clear()
        result = self.run_transfer(cap=4)
        self.assertIn("peak 1", result)
        self.assertTrue(self.requests[0][1].startswith(f"bytes={offset}-"))
        for _, request, etag in self.requests:
            begin, end = map(int, request[6:].split("-"))
            self.assertLessEqual(end + 1 - begin, 2 * MIB)
            self.assertEqual(etag, TAG)
        self.verify()

    def test_queue_quit_restore_and_remove(self):
        self.server.mode = "queue"
        self.target = self.target.with_name("file")
        cmd = [queue_binary, self.command[1], self.target.parent]
        for method in ("discard-ranges", "resume-ranges"):
            paused = int(subprocess.check_output(cmd + ["pause-ranges"], timeout=10))
            record = json.loads((self.target.parent / "queue.json").read_text())[0]
            self.assertEqual((record["bytes"], record["phase"]), (paused, "paused"))
            self.assertTrue(0 < paused < SIZE)
            self.clear()
            subprocess.run(cmd + [method], check=True, timeout=10)
            if method == "discard-ranges":
                self.assertEqual(self.requests, [])
                self.assertEqual(list(self.target.parent.glob(".luodian-*")), [])
            else:
                self.assertTrue(all(r and t == TAG for _, r, t in self.requests))
                self.verify()


if __name__ == "__main__":
    binary = Path(sys.argv.pop(1)).resolve(strict=True)
    queue_binary = Path(sys.argv.pop(1)).resolve(strict=True)
    unittest.main(verbosity=2)
