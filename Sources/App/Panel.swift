import AppKit

final class DropView: Flipped {
    var onDrop: (String) -> Void = { _ in }
    var layoutControls: () -> Void = {}
    private var over = false { didSet { needsDisplay = true } }
    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.URL, .string])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        layoutControls()
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        over = true
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { over = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        over = false
        let p = sender.draggingPasteboard
        guard let value = p.string(forType: .URL) ?? p.string(forType: .string) else { return false }
        onDrop(value)
        return true
    }
    override func draw(_ dirtyRect: NSRect) {
        if over {
            NSColor.controlAccentColor.setStroke()
            let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 6), xRadius: 16, yRadius: 16)
            p.lineWidth = 2
            p.stroke()
        }
    }
}

final class Panel: NSObject, NSTextFieldDelegate, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation {
    let window: NSWindow
    let queue: DownloadQueue
    let base = DropView()
    private static let filterID = NSToolbarItem.Identifier("Luodian.Filter")
    static let filterNames = ["全部", "未完成", "已完成"]
    private let filter = NSSegmentedControl(labels: Panel.filterNames, trackingMode: .selectOne, target: nil, action: nil)
    private let input = LinkBox()
    private let download = DownloadButton()
    private let empty = EmptyState()
    private let scroll = NSScrollView()
    private let list = Flipped()
    private let folder = ActionButton("folder", help: "选择保存位置", size: 15)
    private let clear = ActionButton("checklist", help: "清除已完成的记录，保留文件")
    private let auto = NSSwitch()
    private let hint = text("完成后自动退出", 12, .regular, .secondaryLabelColor)
    private var rows = [UUID: JobRow]()
    private var idle: Timer?
    private var hadWork = false
    private var endAt: Date?
    private var directory: URL
    private var menuJob: Job?
    private var preferences = UserDefaults.standard
    var notificationPreferenceChanged: (Bool) -> Void = { _ in }

    init(queue: DownloadQueue, initialFolder: URL? = nil) {
        self.queue = queue
        let fallback = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
        directory = initialFolder ?? UserDefaults.standard.url(forKey: "destination") ?? fallback
        let frame = NSRect(x: 0, y: 0, width: 638, height: 486)
        window = NSWindow(contentRect: frame,
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = AppIdentity.name
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.contentView = base
        filter.selectedSegment = 0
        filter.segmentStyle = .automatic
        filter.segmentDistribution = .fillEqually
        filter.setAccessibilityLabel("筛选下载任务")
        filter.target = self
        filter.action = #selector(filterList)
        let toolbar = NSToolbar(identifier: "Luodian.Toolbar")
        toolbar.displayMode = .iconOnly
        toolbar.delegate = self
        window.toolbar = toolbar
        // Size the whole window. AppKit owns the title bar and toolbar geometry.
        window.minSize = .init(width: 510, height: 412)
        window.setFrame(frame, display: false)
        window.delegate = self
        window.center()
        input.field.delegate = self
        input.field.target = self
        input.field.action = #selector(submit)
        (input.field.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = false
        input.paste.tapped = { [weak self] in self?.pasteLink() }
        base.onDrop = { [weak self] raw in self?.add(raw) }
        base.layoutControls = { [weak self] in self?.layout() }
        download.tapped = { [weak self] in self?.submit() }
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = list
        scroll.automaticallyAdjustsContentInsets = false
        folder.imagePosition = .imageLeading
        folder.font = .systemFont(ofSize: 12, weight: .medium)
        folder.alignment = .left
        folder.lineBreakMode = .byTruncatingMiddle
        folder.tapped = { [weak self] in self?.chooseFolder() }
        clear.imagePosition = .imageLeading
        clear.title = " 清除记录"
        clear.font = .systemFont(ofSize: 12)
        clear.tapped = { [weak self] in self?.clearFinished() }
        auto.controlSize = .small
        auto.state = preferences.object(forKey: "autoQuit") as? Bool == false ? .off : .on
        auto.target = self
        auto.action = #selector(toggleAuto)
        auto.toolTip = "本次所有任务成功后，空闲 60 秒自动退出"
        auto.setAccessibilityLabel("全部完成后空闲 60 秒自动退出")
        hint.alignment = .right
        hint.toolTip = auto.toolTip
        let views: [NSView] = [input,download,scroll,empty,folder,clear,hint,auto]
        views.forEach(base.addSubview)
        queue.changed = { [weak self] in self?.reload() }
        queue.updated = { [weak self] job in self?.rows[job.id]?.update() }
        queue.showError = { [weak self] error in self?.alert(error.localizedDescription) }
        window.initialFirstResponder = input.field
        reload()
    }

    func show() {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.filterID]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard identifier == Self.filterID else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = "筛选下载任务"
        item.view = filter
        item.visibilityPriority = .high
        item.autovalidates = false
        return item
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if !queue.busy { NSApp.terminate(nil) }
        return true
    }

    private func layout() {
        let w = base.bounds.width, h = base.bounds.height
        // Respect the content safe area even when the system toolbar changes size.
        let top = base.safeAreaInsets.top
        let buttonWidth = max(100, ceil(download.intrinsicContentSize.width))
        input.frame = .init(x: 22, y: top+12, width: w-buttonWidth-54, height: 44)
        download.frame = .init(x: w-buttonWidth-22, y: top+12, width: buttonWidth, height: 44)
        scroll.frame = .init(x: 24, y: top+72, width: w-48, height: h-top-128)
        empty.frame = .init(x: 12, y: top+60, width: w-24, height: h-top-114)
        let width = scroll.contentSize.width
        list.frame = .init(x: 0, y: 0, width: width, height: max(scroll.contentSize.height, CGFloat(rows.count)*81))
        for (index,job) in visible.enumerated() {
            rows[job.id]?.frame = .init(x: 0, y: CGFloat(index)*81, width: width, height: 81)
        }
        let folderSpace = clear.isHidden ? w-234 : w-338
        folder.frame = .init(x: 23, y: h-41, width: min(folderSpace,folder.intrinsicContentSize.width+6), height: 28)
        clear.frame = .init(x: w-310, y: h-41, width: 95, height: 28)
        hint.frame = .init(x: w-211, y: h-36, width: 142, height: 20)
        auto.frame = .init(x: w-57, y: h-38, width: 33, height: 22)
    }

    private var visible: [Job] {
        switch filter.selectedSegment {
        case 1: return queue.jobs.filter { !$0.complete }
        case 2: return queue.jobs.filter { $0.complete }
        default: return queue.jobs.filter { !$0.complete } + queue.jobs.reversed().filter { $0.complete }
        }
    }

    @objc private func filterList() {
        reload()
        list.scroll(.zero)
    }

    @objc func selectFilter(_ item: NSMenuItem) {
        guard Self.filterNames.indices.contains(item.tag) else { return }
        if !window.isVisible || window.isMiniaturized { show() }
        filter.selectedSegment = item.tag
        filterList()
    }

    @objc func clearFinished() { queue.clearFinished() }
    @objc func pauseAll() { queue.pauseAll() }
    @objc func resumeAll() { queue.resumeAll() }

    @objc func showSettings() {
        show()
        let sheet = SettingsSheet(queue.options)
        sheet.apply = { [weak self, weak sheet] in
            guard let self, let sheet else { return }
            let options = try sheet.options()
            let changed = self.queue.options.notify != options.notify
            options.save(self.preferences)
            self.queue.configure(options)
            if changed { self.notificationPreferenceChanged(options.notify) }
        }
        sheet.present(in: window)
    }

    @objc func showBatch() { batch(input.field.stringValue) }

    private func batch(_ initial: String) {
        show()
        let sheet = BatchSheet(initial)
        sheet.apply = { [weak self, weak sheet] in
            guard let self, let sheet else { return }
            guard try self.enqueue(sheet.editor.string) > 0 else {
                throw DownloadSheet.Notice("这些链接已在队列里。")
            }
            self.input.field.stringValue = ""
        }
        sheet.present(in: window)
    }

    @objc func toggleAutoFromMenu() {
        auto.state = auto.state == .on ? .off : .on
        toggleAuto()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(selectFilter(_:)):
            item.state = item.tag == filter.selectedSegment ? .on : .off
        case #selector(toggleAutoFromMenu):
            item.state = auto.state
        case #selector(clearFinished):
            return window.attachedSheet == nil && !clear.isHidden
        case #selector(pauseAll):
            return window.attachedSheet == nil && queue.busy
        case #selector(resumeAll):
            return window.attachedSheet == nil && queue.canResume
        default: break
        }
        return window.attachedSheet == nil
    }

    private func reload() {
        let isDownloads = directory.standardizedFileURL == FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.standardizedFileURL
        let folderName = isDownloads ? "下载" : FileManager.default.displayName(atPath: directory.path)
        folder.title = " 保存到「" + folderName + "」"
        folder.setAccessibilityLabel("选择保存位置，当前为" + folderName)
        folder.toolTip = "保存到 " + directory.path + "，点击选择其他文件夹"
        clear.isHidden = !queue.jobs.contains { $0.complete }
        if queue.busy { hadWork = true }
        refreshTimer()
        let matches = visible
        empty.isHidden = !matches.isEmpty
        scroll.isHidden = matches.isEmpty
        empty.title.stringValue = ["把链接拖到这里","没有未完成的下载","还没有已完成的下载"][max(filter.selectedSegment,0)]
        empty.sub.stringValue = filter.selectedSegment == 2 ? "下载完成后，点放大镜在访达中查看文件" : "也可以在上方粘贴 HTTP 或 HTTPS 直链，按回车下载"
        let ids = Set(matches.map(\.id))
        for key in Array(rows.keys) where !ids.contains(key) { rows.removeValue(forKey: key)?.removeFromSuperview() }
        for job in matches {
            if let row = rows[job.id] { row.update(); continue }
            let row = JobRow(job)
            row.primary.tapped = { [weak self] in self?.apply(job) }
            row.options.tapped = { [weak self, weak row] in
                if let row { self?.menu(job, sender: row.options) }
            }
            list.addSubview(row)
            rows[job.id] = row
        }
        base.needsLayout = true
    }

    private func apply(_ job: Job) {
        switch job.phase {
        case .queued, .active: queue.pause(job)
        case .paused, .failed: queue.retry(job)
        case .done:
            if FileManager.default.fileExists(atPath: job.target.path) {
                NSWorkspace.shared.activateFileViewerSelecting([job.target])
            } else { alert("文件已被移动或删除。") }
        }
    }

    private func menu(_ job: Job, sender: NSView) {
        menuJob = job
        let menu = NSMenu()
        func item(_ title: String, _ action: Selector) {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            entry.target = self
        }
        item("打开所在文件夹", #selector(openFolder))
        if job.source != nil { item("复制下载链接", #selector(copyURL)) }
        if job.phase == .queued { item("移到队首", #selector(prioritize)) }
        if job.complete { item("校验 SHA-256…", #selector(checkDigest)) }
        if job.phase == .paused || job.phase == .failed { item("从头下载…", #selector(restart)) }
        if job.phase != .active { item(job.complete ? "移除记录" : "移除任务…", #selector(remove)) }
        menu.popUp(positioning: nil, at: .init(x: 0,y: sender.bounds.height), in: sender)
    }

    @objc private func openFolder() {
        if let job = menuJob { NSWorkspace.shared.open(job.target.deletingLastPathComponent()) }
    }
    @objc private func prioritize() {
        if let job = menuJob { queue.prioritize(job) }
    }
    @objc private func checkDigest() {
        guard let job = menuJob else { return }
        let sheet = DigestSheet(job)
        sheet.present(in: window)
    }
    @objc private func copyURL() {
        if let url = menuJob?.source {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
        }
    }
    @objc private func restart() {
        guard let job = menuJob else { return }
        confirm("清除已下载的部分并从头下载“\(job.name)”？", "从头下载") { self.queue.retry(job, fromStart: true) }
    }
    @objc private func remove() {
        guard let job = menuJob else { return }
        if job.complete || job.bytes == 0 { queue.remove(job); return }
        confirm("移除“\(job.name)”并清除未完成的部分？", "移除") { self.queue.remove(job) }
    }

    func controlTextDidBeginEditing(_ obj: Notification) { input.focused = true }
    func controlTextDidEndEditing(_ obj: Notification) { input.focused = false }
    func controlTextDidChange(_ obj: Notification) { refreshTimer() }

    @objc func focusURL() { show(); window.makeFirstResponder(input.field); input.field.selectText(nil) }

    @objc func pasteLink() {
        let board = NSPasteboard.general
        guard let value = board.string(forType: .URL) ?? board.string(forType: .string) else {
            show()
            alert("剪贴板里没有链接。"); return
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains(where: \.isNewline) { batch(trimmed); return }
        input.field.stringValue = trimmed
        focusURL()
        refreshTimer()
    }

    @objc private func submit() {
        if input.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { focusURL(); return }
        add(input.field.stringValue)
    }

    private func add(_ raw: String) {
        do {
            if try enqueue(raw) == 0 { alert("链接已在队列里。") }
            input.field.stringValue = ""
        } catch { alert(error.localizedDescription) }
    }

    func enqueue(_ raw: String, expectedSize: Int64? = nil) throws -> Int {
        let added = try queue.add(raw, folder: directory, expectedSize: expectedSize)
        filter.selectedSegment = 0
        filterList()
        return added
    }

    @objc func chooseFolder() {
        show()
        let dialog = NSOpenPanel()
        dialog.directoryURL = directory
        dialog.canChooseFiles = false
        dialog.canChooseDirectories = true
        dialog.canCreateDirectories = true
        dialog.prompt = "选择保存位置"
        dialog.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK, let path = dialog.url else { return }
            self?.directory = path
            self?.preferences.set(path, forKey: "destination")
            self?.reload()
        }
    }

    @objc func showHelp() {
        show()
        let help = NSAlert()
        help.alertStyle = .informational
        help.messageText = "\(AppIdentity.name) 帮助"
        help.informativeText = """
        按 ⌘N 定位到链接框，粘贴 HTTP 或 HTTPS 直链，按回车下载。也可以把链接拖到窗口中。

        按 ⌘O 选择保存位置。用 ⌘1、⌘2、⌘3 查看全部、未完成或已完成的下载。

        按 ⇧⌘N 批量添加链接或指定 SHA-256。用 ⌘, 设置限速、下载时段、分类和通知。「文件」菜单可以全部暂停或继续。

        下载时关闭窗口会在后台继续。按 ⌘L 重新显示窗口。按 ⌘Q 会暂停并退出，下次打开后可继续。
        """
        help.addButton(withTitle: "好")
        help.window.setAccessibilityLabel(help.messageText)
        help.beginSheetModal(for: window)
    }

    func alert(_ message: String) {
        guard window.attachedSheet == nil else { return }
        let a = NSAlert()
        a.messageText = message
        a.addButton(withTitle: "好")
        a.beginSheetModal(for: window)
    }

    private func confirm(_ message: String, _ label: String, proceed: @escaping () -> Void) {
        let a = NSAlert()
        a.messageText = message
        a.addButton(withTitle: "取消")
        a.addButton(withTitle: label)
        a.beginSheetModal(for: window) { if $0 == .alertSecondButtonReturn { proceed() } }
    }

    @objc private func toggleAuto() {
        preferences.set(auto.state == .on, forKey: "autoQuit")
        refreshTimer()
    }
    private func refreshTimer() {
        guard hadWork, queue.allDone, auto.state == .on, input.field.stringValue.isEmpty else {
            idle?.invalidate()
            idle = nil
            endAt = nil
            hint.stringValue = "完成后自动退出"
            return
        }
        guard idle == nil else { return }
        endAt = Date().addingTimeInterval(60)
        idle = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            guard let self, let date = self.endAt else { timer.invalidate(); return }
            if self.window.attachedSheet != nil {
                self.endAt = Date().addingTimeInterval(60)
                return
            }
            let remain = Int(ceil(date.timeIntervalSinceNow))
            self.hint.stringValue = "\(max(0,remain)) 秒后自动退出"
            if remain <= 0 { timer.invalidate(); NSApp.terminate(nil) }
        }
    }
    func noteActivity() { if idle != nil { endAt = Date().addingTimeInterval(60) } }
}
