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
// The visible app name changed in 0.3.2. User defaults and both on-disk
// resume paths must remain compatible with the previous signed application.
let infoData = try Data(contentsOf: URL(fileURLWithPath: "Resources/Info.plist"))
let info = try PropertyListSerialization.propertyList(from: infoData, format: nil) as! [String: Any]
for key in ["CFBundleDisplayName", "CFBundleName", "CFBundleExecutable"] {
    precondition(info[key] as? String == AppIdentity.name)
}
precondition(info["CFBundleIdentifier"] as? String == "local.chenruizi.Luodian")
precondition(AppIdentity.supportDirectory == "Luodian")
let legacy = PartialFile(target: tmp.appendingPathComponent("nibble.bin"), id: "legacy")
precondition(legacy.part.lastPathComponent == ".luodian-legacy.part")
precondition(legacy.metadata.lastPathComponent == ".luodian-legacy.resume")
// The standalone test executable has no application bundle of its own.
let artwork = out.appendingPathComponent("Nibble.iconset/icon_128x128@2x.png")
guard let icon = NSImage(contentsOf: artwork) else { fatalError("Missing static icon") }
app.applicationIconImage = icon

func snapshot(_ key: String, _ panel: Panel, _ width: CGFloat, _ height: CGFloat, _ appearance: NSAppearance.Name) throws {
    panel.window.appearance = NSAppearance(named: appearance)
    panel.window.setFrame(.init(origin: panel.window.frame.origin, size: .init(width: width, height: height)), display: false)
    panel.window.layoutIfNeeded()
    panel.window.displayIfNeeded()
    let v = panel.base.superview ?? panel.base
    v.layoutSubtreeIfNeeded()
    let box = panel.base.subviews.compactMap { $0 as? LinkBox }.first!
    let button = panel.base.subviews.compactMap { $0 as? DownloadButton }.first!
    precondition(box.field.window === panel.window && box.paste.window === panel.window)
    let content = panel.base.convert(panel.window.contentLayoutRect, from: nil)
    precondition(!panel.window.titlebarAppearsTransparent && panel.window.titlebarSeparatorStyle == .automatic)
    precondition(panel.window.titleVisibility == .visible && panel.window.toolbarStyle == .unified)
    precondition(panel.window.frame.height > content.height && box.frame.minY == content.minY + 12,
                 "Input \(box.frame) overlaps native chrome. Content \(content), safe area \(panel.base.safeAreaInsets)")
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
empty.window.toolbar!.isVisible = false
try snapshot("toolbar-hidden",empty,510,412,.aqua)
empty.window.toolbar!.isVisible = true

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
installMainMenu(for: populated)
let mainMenu = app.mainMenu!
let menus = mainMenu.items.compactMap(\.submenu)
precondition(populated.window.title == "Nibble")
precondition(menus.map(\.title) == ["Nibble", "文件", "编辑", "显示", "窗口", "帮助"])
precondition(["关于 Nibble", "隐藏 Nibble", "退出 Nibble"].allSatisfy { menus[0].item(withTitle: $0) != nil })
precondition(menus[5].item(withTitle: "Nibble 帮助")?.action == #selector(Panel.showHelp))
precondition(app.windowsMenu === menus[4] && app.helpMenu === menus[5])
precondition(app.servicesMenu != nil && app.servicesMenu === menus[0].item(withTitle: "服务")?.submenu)
let edit = menus[2], view = menus[3]
let paste = edit.item(withTitle: "粘贴")!
precondition(paste.target == nil && paste.action == #selector(NSText.paste(_:)) && paste.keyEquivalent == "v")
precondition(edit.item(withTitle: "重做")?.keyEquivalentModifierMask == [.command, .shift])
precondition(view.items.contains { $0.target == nil && $0.action == #selector(NSWindow.toggleToolbarShown(_:)) })
precondition(view.items.contains { $0.target == nil && $0.action == #selector(NSWindow.toggleFullScreen(_:)) })
let filters = view.items.filter { $0.action == #selector(Panel.selectFilter(_:)) }
precondition(filters.map(\.keyEquivalent) == ["1", "2", "3"])
precondition(filters.allSatisfy { $0.target === populated && $0.keyEquivalentModifierMask == .command })
func checkFilter(_ index: Int) {
    view.update()
    precondition(filters.filter { $0.state == .on }.map(\.tag) == [index])
}
let auto = populated.base.subviews.compactMap { $0 as? NSSwitch }.first!
menus[0].update()
precondition(menus[0].item(withTitle: "完成后自动退出")?.state == auto.state)
let clearCommand = menus[1].item(withTitle: "清除已完成的记录")!
menus[1].update()
precondition(clearCommand.isEnabled)
checkFilter(0)
try snapshot("items",populated,638,520,.aqua)
try snapshot("items-dark",populated,510,520,.darkAqua)
let filter = populated.window.toolbar!.items.compactMap { $0.view as? NSSegmentedControl }.first!
let scroll = populated.base.subviews.compactMap { $0 as? NSScrollView }.first!
let activeRow = scroll.documentView!.subviews.compactMap { $0 as? JobRow }.first { $0.job.phase == .active }!
precondition(activeRow.detail.stringValue.contains("4 路"))
filter.selectedSegment = 1
filter.performClick(nil)
checkFilter(1)
let unfinished = scroll.documentView!.subviews.compactMap { $0 as? JobRow }
precondition(unfinished.count == 3 && unfinished.allSatisfy { !$0.job.complete })
filter.selectedSegment = 2
filter.performClick(nil)
checkFilter(2)
let drawn = scroll.documentView!.subviews.compactMap { $0 as? JobRow }
precondition(drawn.count == 1 && drawn[0].job.complete)
let clear = populated.base.subviews.compactMap { $0 as? ActionButton }.first { $0.title.contains("清除记录") }!
clear.performClick(nil)
menus[1].update()
precondition(!clearCommand.isEnabled)
precondition(other.jobs.count == 3 && !other.jobs.contains(where: { $0.complete }))
precondition(scroll.isHidden && clear.isHidden)
filter.selectedSegment = 0
filter.performClick(nil)
checkFilter(0)
precondition(!scroll.isHidden && scroll.documentView!.subviews.count == 3)
let box = empty.base.subviews.compactMap { $0 as? LinkBox }.first!
let button = empty.base.subviews.compactMap { $0 as? DownloadButton }.first!
box.field.stringValue = args[2]
button.performClick(nil)
let deadline = Date().addingTimeInterval(6)
while queue.busy && Date() < deadline { _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
precondition(queue.allDone && queue.jobs.count == 1 && box.field.stringValue.isEmpty)
let payload = try Data(contentsOf: tmp.appendingPathComponent("sample.bin"))
precondition(payload == Data("Nibble window test".utf8))
precondition(menus[0].item(withTitle: "设置…")?.keyEquivalent == ",")
precondition(menus[1].item(withTitle: "批量添加与校验…")?.action == #selector(Panel.showBatch))
// The fixture's .active row has no real Transfer. A queued item can always be paused.
other.jobs[0].phase = .queued
menus[1].update()
precondition(menus[1].item(withTitle: "全部暂停")?.isEnabled == true)
precondition(menus[1].item(withTitle: "继续已暂停的下载")?.isEnabled == true)

func captureSheet(_ sheet: DownloadSheet, _ name: String, _ appearance: NSAppearance.Name) throws {
    sheet.window.appearance = NSAppearance(named: appearance)
    let view = sheet.view.superview ?? sheet.view
    view.layoutSubtreeIfNeeded()
    precondition(sheet.view.subviews.allSatisfy { sheet.view.bounds.contains($0.frame) })
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fatalError() }
    view.cacheDisplay(in: view.bounds, to: rep)
    try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name + ".png"))
}
let defaultsSheet = SettingsSheet(DownloadOptions())
let defaults = try defaultsSheet.options()
precondition(defaults == DownloadOptions() && !defaultsSheet.start.isEnabled)
try captureSheet(defaultsSheet, "preferences", .aqua)
let configured = DownloadOptions(categorize: true, notify: true, retry: false, bytesPerSecond: 2_621_440,
                                 window: DailyWindow(start: 1380, end: 390))
let settings = SettingsSheet(configured)
let options = try settings.options()
precondition(options == configured && settings.start.isEnabled)
try captureSheet(settings, "preferences-dark", .darkAqua)
let batch = BatchSheet("https://example.org/manual.pdf\nhttps://example.org/release.zip")
precondition(batch.editor.string.contains("\n"))
try captureSheet(batch, "batch", .aqua)
let verify = DigestSheet(queue.jobs[0])
_ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.15))
try captureSheet(verify, "digest", .aqua)
print("Window checks passed: system menus, responders, filter state, toolbar geometry, clear, download action, received bytes")
