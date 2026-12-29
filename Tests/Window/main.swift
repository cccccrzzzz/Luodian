import AppKit
import Foundation
let args = CommandLine.arguments
guard args.count == 3 else { exit(1) }
let out = URL(fileURLWithPath: args[1],isDirectory: true)
let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tmp) }
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
app.finishLaunching()

func snapshot(_ key: String, _ panel: Panel, _ width: CGFloat, _ height: CGFloat, _ appearance: NSAppearance.Name) throws {
    panel.window.appearance = NSAppearance(named: appearance)
    panel.window.setContentSize(.init(width: width,height: height))
    panel.windowDidResize(Notification(name: NSWindow.didResizeNotification))
    panel.window.layoutIfNeeded()
    panel.window.displayIfNeeded()
    let v = panel.base
    v.layoutSubtreeIfNeeded()
    guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { fatalError() }
    v.cacheDisplay(in: v.bounds, to: rep)
    try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(key+".png"))
}
let queue = try DownloadQueue(directory: tmp)
let empty = Panel(queue: queue, initialFolder: tmp)
try snapshot("empty", empty,638,486,.aqua)
try snapshot("empty-dark",empty,510,412,.darkAqua)

let jobs = ["Mac 开发工具.zip","上海赛道.pdf","archive.dmg","地图.png"].map {
    Job(URL(string:"https://example.invalid/fixture")!,target:tmp.appendingPathComponent($0))
}
for job in jobs { job.total = 10_000_000; job.phase = .paused }
jobs[1].source = nil
jobs[1].phase = .done
jobs[2].phase = .failed
jobs[2].note = "HTTP 404 · 请检查链接"
try JSONEncoder().encode(jobs).write(to: tmp.appendingPathComponent("queue.json"))
let other = try DownloadQueue(directory: tmp)
other.jobs[0].phase = .active
other.jobs[0].bytes = 6_300_000
other.jobs[0].rate = 2_300_000
other.jobs[1].bytes = 10_000_000
other.jobs[3].bytes = 2_700_000
let populated = Panel(queue: other)
try snapshot("items",populated,638,558,.aqua)
try snapshot("items-dark",populated,510,471,.darkAqua)
let filter = populated.base.subviews.compactMap { $0 as? NSSegmentedControl }.first!
filter.selectedSegment = 2
filter.performClick(nil)
let scroll = populated.base.subviews.compactMap { $0 as? NSScrollView }.first!
let drawn = scroll.documentView!.subviews.compactMap { $0 as? JobRow }
precondition(drawn.count == 1 && drawn[0].job.complete)
let clear = populated.base.subviews.compactMap { $0 as? ActionButton }.first { $0.title.contains("清除记录") }!
clear.performClick(nil)
precondition(other.jobs.count == 3 && !other.jobs.contains(where: { $0.complete }))
let box = empty.base.subviews.compactMap { $0 as? LinkBox }.first!
let button = empty.base.subviews.compactMap { $0 as? DownloadButton }.first!
box.field.stringValue = args[2]
button.performClick(nil)
let deadline = Date().addingTimeInterval(6)
while queue.busy && Date() < deadline { _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
precondition(queue.allDone && queue.jobs.count == 1 && box.field.stringValue.isEmpty)
let payload = try Data(contentsOf: tmp.appendingPathComponent("sample.bin"))
precondition(payload == Data("Luodian window test".utf8))
print("Window checks passed: filter, clear, download action, received bytes")

