import AppKit

/// Constructed only for the duration of a sheet. Keep secondary controls out of the main window.
class DownloadSheet: NSObject {
    let window: NSPanel
    let view = Flipped()
    let warning = text("", 12, .regular, .systemRed)
    private let ok = NSButton()
    var apply: () throws -> Void = {}

    init(_ heading: String, action: String, height: CGFloat) {
        window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 444, height: height),
                         styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        window.contentView = view
        window.title = heading
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        let title = text(heading, 17, .semibold)
        place(title, 24, 18, 396, 25)
        place(warning, 24, height - 83, 396, 21)
        let cancel = NSButton(title: "取消", target: self, action: #selector(dismiss))
        cancel.keyEquivalent = "\u{1b}"
        place(cancel, 242, height - 52, 84, 32)
        ok.title = action
        ok.bezelStyle = .rounded
        ok.keyEquivalent = "\r"
        ok.target = self
        ok.action = #selector(save)
        place(ok, 336, height - 52, 88, 32)
    }

    func place(_ child: NSView, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
        child.frame = NSRect(x: x, y: y, width: width, height: height)
        view.addSubview(child)
    }

    func present(in parent: NSWindow) {
        parent.beginSheet(window) { [self] _ in apply = {} }
    }

    @objc func dismiss() { window.sheetParent?.endSheet(window) }
    @objc func save() {
        do { try apply(); dismiss() }
        catch {
            warning.stringValue = error.localizedDescription
            warning.toolTip = warning.stringValue
            NSAccessibility.post(element: warning, notification: .valueChanged)
        }
    }

    struct Notice: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}

final class SettingsSheet: DownloadSheet {
    let retry = NSButton(checkboxWithTitle: "网络或服务器暂时出错时自动重试", target: nil, action: nil)
    let sort = NSButton(checkboxWithTitle: "按文件类型存入子文件夹", target: nil, action: nil)
    let notify = NSButton(checkboxWithTitle: "下载完成时通知我", target: nil, action: nil)
    let rate = NSTextField()
    let timed = NSButton(checkboxWithTitle: "仅在此时段下载", target: nil, action: nil)
    let start = NSDatePicker()
    let end = NSDatePicker()

    init(_ options: DownloadOptions) {
        super.init("下载设置", action: "保存", height: 362)
        retry.state = options.retry ? .on : .off
        sort.state = options.categorize ? .on : .off
        notify.state = options.notify ? .on : .off
        timed.state = options.window == nil ? .off : .on
        timed.target = self
        timed.action = #selector(updateTimeFields)
        for (i, button) in [retry, sort, notify].enumerated() {
            place(button, 22, 56 + CGFloat(i) * 31, 398, 23)
        }
        let line = NSBox()
        line.boxType = .separator
        place(line, 24, 156, 396, 1)
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.maximumFractionDigits = 4
        rate.formatter = formatter
        if options.bytesPerSecond > 0 { rate.doubleValue = Double(options.bytesPerSecond) / 1048576 }
        rate.placeholderString = "不限"
        rate.alignment = .right
        rate.setAccessibilityLabel("总限速，每秒 MiB")
        place(text("总限速"), 25, 178, 105, 20)
        place(rate, 147, 173, 110, 26)
        place(text("MiB/s", 13, .regular, .secondaryLabelColor), 267, 178, 130, 20)
        place(timed, 22, 213, 124, 24)
        for (picker, minute, x, label) in [(start, options.window?.start ?? 1380, 147, "开始"),
                                           (end, options.window?.end ?? 420, 300, "结束")] {
            picker.datePickerStyle = .textFieldAndStepper
            picker.datePickerElements = .hourMinute
            picker.dateValue = Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60,
                                                     second: 0, of: Date()) ?? Date()
            picker.setAccessibilityLabel(label + "时间")
            place(picker, CGFloat(x), 212, 120, 26)
        }
        place(text("至", 12, .regular, .secondaryLabelColor), 276, 217, 23, 20)
        place(text("可跨午夜。请保持 Nibble 运行，Mac 唤醒后会检查时段。", 12,
                   .regular, .secondaryLabelColor), 25, 249, 397, 21)
        updateTimeFields()
    }

    @objc func updateTimeFields() {
        start.isEnabled = timed.state == .on
        end.isEnabled = timed.state == .on
    }

    func options() throws -> DownloadOptions {
        func minutes(_ picker: NSDatePicker) -> Int {
            let date = picker.dateValue
            return Calendar.current.component(.hour, from: date) * 60 + Calendar.current.component(.minute, from: date)
        }
        let limit = rate.stringValue.isEmpty ? 0 : rate.doubleValue
        guard limit == 0 || (0.0625...10240).contains(limit) else {
            throw Notice("限速范围为 0.0625–10240 MiB/s，留空表示不限速。")
        }
        let window = DailyWindow(start: minutes(start), end: minutes(end))
        if timed.state == .on && window == nil { throw Notice("请选择不同的起止时间。") }
        return DownloadOptions(categorize: sort.state == .on, notify: notify.state == .on,
                               retry: retry.state == .on, bytesPerSecond: Int64(limit * 1048576),
                               window: timed.state == .on ? window : nil)
    }
}

final class BatchSheet: DownloadSheet {
    let editor = NSTextView()

    init(_ initial: String) {
        super.init("批量添加与校验", action: "添加", height: 340)
        place(text("每行一个直链。需要校验时，在链接后加空格和 SHA-256。", 12,
                   .regular, .secondaryLabelColor), 24, 50, 400, 21)
        let scroll = NSScrollView()
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        place(scroll, 24, 80, 396, 168)
        editor.frame = NSRect(origin: .zero, size: scroll.contentSize)
        editor.isRichText = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        editor.textContainerInset = NSSize(width: 4, height: 6)
        editor.isVerticallyResizable = true
        editor.autoresizingMask = .width
        editor.textContainer?.widthTracksTextView = true
        editor.setAccessibilityLabel("下载链接和可选的 SHA-256")
        editor.string = initial
        scroll.documentView = editor
        window.initialFirstResponder = editor
    }
}

final class DigestSheet: DownloadSheet, NSTextFieldDelegate {
    private let result = text("正在读取文件…", 12)
    private let expected = NSTextField()
    private let cancellation = BandwidthBudget.Ticket(BandwidthBudget())
    private let copyButton = NSButton(title: "复制", target: nil, action: nil)
    private var digest: String?

    init(_ job: Job) {
        super.init("校验 SHA-256", action: "完成", height: 286)
        place(text(job.name, 12, .medium, .secondaryLabelColor), 24, 51, 396, 19)
        result.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        result.isSelectable = true
        result.usesSingleLineMode = false
        result.maximumNumberOfLines = 2
        result.lineBreakMode = .byCharWrapping
        place(result, 24, 81, 310, 42)
        copyButton.target = self
        copyButton.action = #selector(copyValue)
        copyButton.isEnabled = false
        place(copyButton, 347, 83, 73, 30)
        expected.placeholderString = "粘贴发布方的 SHA-256 进行对比"
        expected.stringValue = job.expectedSHA256 ?? ""
        expected.delegate = self
        expected.usesSingleLineMode = true
        expected.lineBreakMode = .byTruncatingMiddle
        place(expected, 24, 143, 396, 27)
        window.initialFirstResponder = expected
        let url = job.target
        DispatchQueue.global(qos: .utility).async { [weak self, cancellation] in
            let value = try? FileDigest.sha256(url, cancelled: { cancellation.stopped })
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.digest = value
                self.result.stringValue = value ?? "无法读取文件，可能已被移动或删除。"
                self.copyButton.isEnabled = value != nil
                self.compare()
            }
        }
    }

    deinit { cancellation.cancel() }

    @objc private func copyValue() {
        guard let digest else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(digest, forType: .string)
        copyButton.title = "已复制"
    }

    func controlTextDidChange(_ obj: Notification) { compare() }

    private func compare() {
        let input = expected.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !input.isEmpty, let digest else { warning.stringValue = ""; return }
        warning.textColor = digest == input ? .systemGreen : .systemRed
        warning.stringValue = !FileDigest.valid(input) ? "请输入 64 位十六进制字符。" :
            (digest == input ? "SHA-256 一致" : "SHA-256 不匹配，请检查文件来源。")
    }
}
