import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("Queue test failed: \(message)\n".utf8))
    exit(1)
}
func check(_ condition: Bool, _ message: String) {
    if !condition { fail(message) }
}

guard CommandLine.arguments.count == 3 else { fail("expected URL and test directory") }
let folder = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let links = (1...3).map { "\(CommandLine.arguments[1])?secret=\($0)" }
let queue = try DownloadQueue(directory: folder)
queue.showError = { fail($0.localizedDescription) }

// A malformed batch must not leave an earlier valid URL in the queue.
do {
    try queue.add(links[0] + "\nfile:///tmp/file", folder: folder)
    fail("file URL accepted")
} catch QueueIssue.invalidLink {}
check(queue.jobs.isEmpty && !queue.busy, "partial batch accepted")

let names = ["sample.bin", "sample (1).bin", "sample (2).bin"]
queue.changed = {
    if let job = queue.jobs.first(where: { $0.phase == .failed }) { fail(job.note) }
    check(queue.jobs.filter { $0.phase == .active }.count <= 2, "too many active jobs")
    guard queue.allDone else { return }
    do {
        let restored = try DownloadQueue(directory: folder)
        check(restored.allDone && restored.jobs.map(\.id) == queue.jobs.map(\.id), "completed jobs lost")
        check(restored.jobs.allSatisfy { $0.source == nil }, "stored source after completion")
        let saved = try String(contentsOf: folder.appendingPathComponent("queue.json"), encoding: .utf8)
        check(!saved.contains("secret="), "signed URL retained")
        restored.clearFinished()
        let empty = try DownloadQueue(directory: folder)
        check(empty.jobs.isEmpty, "finished records not cleared")
        // The Python driver checks all files byte for byte after this process exits.
        exit(0)
    } catch { fail(error.localizedDescription) }
}
try queue.add(links.joined(separator: "\n"), folder: folder)
check(queue.jobs.map(\.name) == names, "incorrect duplicate filenames")
check(queue.jobs.map(\.phase) == [.active, .active, .queued], "initial scheduling")
let snapshot = try DownloadQueue(directory: folder)
check(!snapshot.busy && snapshot.jobs.map(\.phase) == [.paused, .paused, .paused], "restart must pause jobs")
check(snapshot.jobs.compactMap(\.source).map(\.absoluteString) == links, "unfinished sources lost")
dispatchMain()
