import Foundation
import CryptoKit

func check(_ ok: Bool, _ description: String, line: Int = #line) {
    if !ok {
        FileHandle.standardError.write(Data("Feature test \(line): \(description)\n".utf8))
        exit(1)
    }
}

func waitFor(_ note: String, seconds: Double = 6, _ done: () -> Bool) {
    let until = Date().addingTimeInterval(seconds)
    while !done() && Date() < until {
        _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    check(done(), note)
}

let base = CommandLine.arguments[1]
let folder = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let valid = SHA256.hash(data: Data(repeating: 0x61, count: 1 << 20)).map { String(format: "%02x", $0) }.joined()
let invalid = String(repeating: "0", count: 64)
let suite = "Nibble.tests." + UUID().uuidString
let prefs = UserDefaults(suiteName: suite)!
defer { prefs.removePersistentDomain(forName: suite) }

var utc = Calendar(identifier: .gregorian)
utc.timeZone = TimeZone(secondsFromGMT: 0)!
let midnight = Date(timeIntervalSince1970: 0)
let night = DailyWindow(start: 23 * 60, end: 7 * 60)!
let day = DailyWindow(start: 7 * 60, end: 23 * 60)!
for m in 0..<1440 {
    let date = midnight.addingTimeInterval(TimeInterval(m * 60))
    let inside = (7 * 60..<23 * 60).contains(m)
    check(night.contains(date, calendar: utc) != inside && day.contains(date, calendar: utc) == inside, "daily boundaries")
}
check(night.nextEdge(after: midnight, calendar: utc) == midnight.addingTimeInterval(7 * 3600), "next closing time")
check(night.nextEdge(after: midnight.addingTimeInterval(7 * 3600), calendar: utc) == midnight.addingTimeInterval(23 * 3600),
      "next opening time")
check(DailyWindow(start: 100, end: 100) == nil && DailyWindow(start: -1, end: 120) == nil, "invalid window accepted")
check(DownloadOptions.load(prefs) == DownloadOptions(), "changed startup defaults")
check(!RetryPolicy.temporary(403) && !RetryPolicy.temporary(404) && RetryPolicy.temporary(429), "HTTP policy")
check(!RetryPolicy.temporary(URLError(.cancelled)) && RetryPolicy.temporary(URLError(.networkConnectionLost)), "network policy")
let minute = Calendar.current.component(.hour, from: Date()) * 60 + Calendar.current.component(.minute, from: Date())
let closed = DailyWindow(start: (minute + 20) % 1440, end: (minute + 40) % 1440)!
var options = DownloadOptions(categorize: true, bytesPerSecond: 1048576, window: closed)
options.save(prefs)
check(DownloadOptions.load(prefs) == options, "settings persistence")
let q = try DownloadQueue(directory: folder, options: options)
q.showError = { check(false, $0.localizedDescription) }
var notified = [UUID]()
q.completed = { notified.append($0.id) }
do {
    try q.add("\(base)/fail.zip\n\(base)/test.txt badsum", folder: folder)
    check(false, "invalid checksum accepted")
} catch QueueIssue.invalidDigest {}
check(q.jobs.isEmpty && !FileManager.default.fileExists(atPath: folder.appendingPathComponent("压缩包").path),
      "batch validation must happen before creating directories")
let first = "\(base)/a.ZIP?secret=test"
let second = "\(base)/b.PDF"
let batch = "\(first)   \(valid.uppercased())\n\(first)\n\(second)\n\(base)/c.dmg \(invalid)"
check(try q.add(batch, folder: folder) == 3, "batch deduplication")
check(try q.add(second, folder: folder) == 0, "existing duplicate")
do {
    try q.add("\(first) \(invalid)", folder: folder)
    check(false, "conflicting SHA-256 accepted")
} catch QueueIssue.conflictingDigest {}
check(q.busy && q.jobs.allSatisfy { $0.phase == .queued && $0.note.hasPrefix("等待") }, "closed schedule did not block")
check(q.jobs.map { $0.target.deletingLastPathComponent().lastPathComponent } == ["压缩包", "文档", "安装包"], "categories")
let good = q.jobs[0], bad = q.jobs[2]
q.prioritize(bad)
check(q.jobs.first === bad, "did not prioritize")
q.pauseAll()
check(!q.busy && q.jobs.allSatisfy { $0.phase == .paused }, "pause all waiting jobs")
q.resumeAll()
q.pause(bad)
options.window = nil
let begin = Date()
q.configure(options)
check(bad.phase == .paused && q.jobs.filter { $0.phase == .active }.count == 2, "manual pause lost")
waitFor("paced files did not finish", seconds: 10) { !q.busy }
let elapsed = Date().timeIntervalSince(begin)
check(elapsed > 1.80 && elapsed < 6.5, "aggregate pacing incorrect: \(elapsed)")
check(notified.count == 2 && Set(notified).count == 2, "completion count")
check(good.complete && good.source == nil, "hash verification did not finish")
check(try FileDigest.sha256(good.target) == valid, "hash bytes")
let persisted = try String(contentsOf: folder.appendingPathComponent("queue.json"), encoding: .utf8)
check(!persisted.contains("secret=test"), "secret retained")
print("Features: cross-midnight schedule, bulk queue, classification, SHA-256 and \(String(format: "%.2f", elapsed)) s for 2 MiB at 1 MiB/s")
options.bytesPerSecond = 0
q.configure(options)
q.retry(bad)
waitFor("bad hash never resolved") { !q.busy }
check(bad.phase == .failed && bad.note.contains("SHA-256") && bad.bytes == 0, "bad hash treated as success")
check(!FileManager.default.fileExists(atPath: bad.target.path) && !FileManager.default.fileExists(atPath: bad.files.part.path),
      "bad hash left corrupt file")
check(notified.count == 2, "failed job notified as success")
q.remove(bad)
q.clearFinished()
try q.add("\(base)/retry\n\(base)/missing\n\(base)/cutoff", folder: folder)
waitFor("automatic retry failed", seconds: 9) { !q.busy }
check(q.jobs.map(\.phase) == [.done, .failed, .done], "retry policy: \(q.jobs.map(\.note))")
check(try FileDigest.sha256(q.jobs[2].target) == valid, "retry resume mismatch")
check(q.jobs[1].note.contains("404"), "permanent errors retried")
for job in q.jobs { q.remove(job) }

try q.add("\(base)/delay", folder: folder)
waitFor("503 Retry-After ignored") { q.jobs[0].phase == .queued }
q.pauseAll()
check(!q.busy && q.jobs[0].phase == .paused, "queued retry escaped manual pause")
q.remove(q.jobs[0])
options.bytesPerSecond = 65536
q.configure(options)
try q.add("\(base)/slow", folder: folder)
waitFor("no throttled bytes", seconds: 3) { q.jobs[0].bytes > 0 }
let beforePause = Date()
options.window = closed
q.configure(options)
waitFor("schedule did not pause", seconds: 1) { q.jobs[0].phase == .queued }
check(Date().timeIntervalSince(beforePause) < 0.6, "rate limiter blocked pause")
check(q.jobs[0].bytes > 0 && q.jobs[0].bytes < 1048576, "missing resume progress")
options.window = nil
options.bytesPerSecond = 0
q.configure(options)
waitFor("window did not resume") { q.allDone }
check(try FileDigest.sha256(q.jobs[0].target) == valid, "window resume corrupt")
q.clearFinished()
let external = folder.appendingPathComponent("outside")
try FileManager.default.createDirectory(at: external, withIntermediateDirectories: false)
try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("视频"), withDestinationURL: external)
do {
    try q.add("\(base)/test.mov", folder: folder)
    check(false, "symlinked category accepted")
} catch QueueIssue.unsafeFolder {}
try q.add("\(base)/check", folder: folder, expectedSize: 19)
waitFor("expected size not checked") { !q.busy }
check(q.jobs[0].phase == .failed && !FileManager.default.fileExists(atPath: q.jobs[0].target.path), "mismatched browser size")
q.remove(q.jobs[0])
options.retry = false
q.configure(options)
try q.add("\(base)/no-retry", folder: folder)
waitFor("disabled retry ignored", seconds: 2) { !q.busy }
check(q.jobs[0].phase == .failed && q.jobs[0].note.contains("503"), "temporary error not shown when retries disabled")
q.remove(q.jobs[0])
options.window = closed
q.configure(options)
try q.add("\(base)/verify-offline \(valid)", folder: folder)
let pending = q.jobs[0]
try Data(repeating: 0x61, count: 1 << 20).write(to: pending.files.part)
try pending.files.markForCheck(valid)
q.pause(pending)
let restored = try DownloadQueue(directory: folder)
check(restored.jobs[0].phase == .paused && restored.jobs[0].bytes == 1 << 20, "pending verification lost")
restored.retry(restored.jobs[0])
waitFor("offline verification did not finish") { !restored.busy }
check(restored.allDone && !FileManager.default.fileExists(atPath: pending.files.metadata.path), "offline verification sidecar retained")
q.remove(pending)
try q.add("\(base)/never", folder: folder)
var stopped = false
q.stop { stopped = true }
check(stopped && !q.busy && q.jobs[0].phase == .paused, "quit during waiting")
print("Features: retry/resume, permanent errors, pause during throttle, timed resume, symlink, browser size, quit OK")
