import AppKit
import Foundation
let args = CommandLine.arguments
guard args.count == 3 else { exit(1) }
let out = URL(fileURLWithPath: args[1],isDirectory: true)
let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let tmp = root.appendingPathComponent("下载", isDirectory: true)
try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
app.finishLaunching()
// The standalone test executable has no application bundle of its own.
let artwork = out.appendingPathComponent("Luodian.iconset/icon_128x128@2x.png")
guard let icon = NSImage(contentsOf: artwork) else { fatalError("Missing static icon") }
app.applicationIconImage = icon

func snapshot(_ key: String, _ panel: Panel, _ width: CGFloat, _ height: CGFloat, _ appearance: NSAppearance.Name) throws {
    panel.window.appearance = NSAppearance(named: appearance)
    panel.window.setContentSize(.init(width: width,height: height))
    panel.window.layoutIfNeeded()
    panel.window.displayIfNeeded()
    let v = panel.base.superview ?? panel.base
    v.layoutSubtreeIfNeeded()
    let box = panel.base.subviews.compactMap { $0 as? LinkBox }.first!
    let button = panel.base.subviews.compactMap { $0 as? DownloadButton }.first!
    precondition(box.field.window === panel.window && box.paste.window === panel.window)
    let toolbarHeight = panel.base.bounds.height - panel.window.contentLayoutRect.maxY
    precondition(toolbarHeight > 0 && box.frame.minY == toolbarHeight + 12,
                 "Incorrect input position \(box.frame), toolbar height \(toolbarHeight)")
    precondition(panel.base.bounds.contains(box.frame) && panel.base.bounds.contains(button.frame))
    precondition(box.frame.maxX < button.frame.minX && button.frame.maxX <= panel.base.bounds.maxX)
    precondition(box.field.frame.width > 128 && button.title == "下载")
    precondition(box.field.frame.maxX < box.paste.frame.minX)
    let emptyState = panel.base.subviews.compactMap { $0 as? EmptyState }.first!
    if !emptyState.isHidden {
        let logo = emptyState.subviews.compactMap { $0 as? NSImageView }.first!
        precondition(logo.image != nil && emptyState.bounds.contains(logo.frame))
        precondition(logo.frame.maxY < emptyState.title.frame.minY)
    }
    precondition(box.hitTest(NSPoint(x: box.frame.minX+20, y: box.frame.midY)) === box)
    let footer = panel.base.subviews.filter {
        $0 is NSControl && !$0.isHidden && $0.frame.midY > panel.base.bounds.height-50
    }.sorted { $0.frame.minX < $1.frame.minX }
    precondition(footer.count >= 3)
    for (left, right) in zip(footer, footer.dropFirst()) {
        precondition(left.frame.maxX <= right.frame.minX, "Footer items overlap at width \(width)")
    }
    if #available(macOS 26.0, *) {
        let glass = box.subviews.compactMap { $0 as? NSGlassEffectView }.first!
        precondition(glass.contentView === box.field.superview && button.bezelStyle == .glass)
        precondition(glass.bounds.size == box.bounds.size)
        #if APPKIT_27
        if #available(macOS 27.0, *) { precondition(glass.effectIsInteractive) }
        #endif
    }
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
other.jobs[0].total = 100_000_000
other.jobs[0].bytes = 63_000_000
other.jobs[0].rate = 2_300_000
other.jobs[0].streams = 4
other.jobs[1].bytes = 10_000_000
other.jobs[3].bytes = 2_700_000
let populated = Panel(queue: other, initialFolder: tmp)
try snapshot("items",populated,638,520,.aqua)
try snapshot("items-dark",populated,510,520,.darkAqua)
let filter = populated.window.toolbar!.items.compactMap { $0.view as? NSSegmentedControl }.first!
let scroll = populated.base.subviews.compactMap { $0 as? NSScrollView }.first!
let activeRow = scroll.documentView!.subviews.compactMap { $0 as? JobRow }.first { $0.job.phase == .active }!
precondition(activeRow.detail.stringValue.contains("4 路"))
filter.selectedSegment = 1
filter.performClick(nil)
let unfinished = scroll.documentView!.subviews.compactMap { $0 as? JobRow }
precondition(unfinished.count == 3 && unfinished.allSatisfy { !$0.job.complete })
filter.selectedSegment = 2
filter.performClick(nil)
let drawn = scroll.documentView!.subviews.compactMap { $0 as? JobRow }
precondition(drawn.count == 1 && drawn[0].job.complete)
let clear = populated.base.subviews.compactMap { $0 as? ActionButton }.first { $0.title.contains("清除记录") }!
clear.performClick(nil)
precondition(other.jobs.count == 3 && !other.jobs.contains(where: { $0.complete }))
precondition(scroll.isHidden && clear.isHidden)
filter.selectedSegment = 0
filter.performClick(nil)
precondition(!scroll.isHidden && scroll.documentView!.subviews.count == 3)
let box = empty.base.subviews.compactMap { $0 as? LinkBox }.first!
let button = empty.base.subviews.compactMap { $0 as? DownloadButton }.first!
box.field.stringValue = args[2]
button.performClick(nil)
let deadline = Date().addingTimeInterval(6)
while queue.busy && Date() < deadline { _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
precondition(queue.allDone && queue.jobs.count == 1 && box.field.stringValue.isEmpty)
let payload = try Data(contentsOf: tmp.appendingPathComponent("sample.bin"))
precondition(payload == Data("Luodian window test".utf8))
print("Window checks passed: native controls, layout, toolbar filter, clear, download action, received bytes")
