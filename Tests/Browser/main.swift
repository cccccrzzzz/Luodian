import AppKit

// Real app endpoint, temporary support directory. No real browser profile or download folder.
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
app.finishLaunching()
let queue = try DownloadQueue(directory: directory, options: DownloadOptions(bytesPerSecond: 1 << 20))
let panel = Panel(queue: queue, initialFolder: directory)
guard let link = BrowserLink(directory: directory, panel: panel) else { fatalError("Could not start test connection") }
try Data().write(to: directory.appendingPathComponent("ready"))
let deadline = Date().addingTimeInterval(30)
withExtendedLifetime(link) {
    while !FileManager.default.fileExists(atPath: directory.appendingPathComponent("stop").path) && Date() < deadline {
        _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.04))
    }
}
precondition(queue.allDone && queue.jobs.count == 2)
print("App endpoint: two verified files, isolated queue")
