import AppKit

class Flipped: NSView {
    override var isFlipped: Bool { true }
}

func text(_ value: String, _ size: CGFloat = 13, _ weight: NSFont.Weight = .regular,
          _ color: NSColor = .labelColor) -> NSTextField {
    let label = NSTextField(labelWithString: value)
    label.font = .systemFont(ofSize: size, weight: weight)
    label.textColor = color
    label.lineBreakMode = .byTruncatingMiddle
    return label
}

func glyph(_ name: String, size: CGFloat = 14, weight: NSFont.Weight = .medium) -> NSImage? {
    NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: size, weight: weight))
}

class ActionButton: NSButton {
    var tapped: () -> Void = {}
    init(_ symbol: String, help: String, size: CGFloat = 14) {
        super.init(frame: .zero)
        title = ""
        image = glyph(symbol, size: size)
        imagePosition = .imageOnly
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        contentTintColor = .secondaryLabelColor
        action = #selector(go)
        target = self
        toolTip = help
        setAccessibilityLabel(help)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func go() { tapped() }
}

final class DownloadButton: ActionButton {
    init() {
        super.init("arrow.down", help: "下载", size: 15)
        isBordered = true
        contentTintColor = nil
        imagePosition = .imageLeading
        imageHugsTitle = true
        if #available(macOS 26.0, *) {
            bezelStyle = .glass
            controlSize = .extraLarge
        } else {
            bezelStyle = .rounded
            controlSize = .large
        }
        bezelColor = .systemBlue
        font = .systemFont(ofSize: 14, weight: .semibold)
        title = "下载"
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class LinkBox: Flipped {
    let field = NSTextField()
    let paste = ActionButton("doc.on.clipboard", help: "粘贴链接", size: 15)
    private let link = NSImageView()
    private let content = Flipped()
    var focused = false {
        didSet {
            link.contentTintColor = focused ? .controlAccentColor : .secondaryLabelColor
            content.layer?.borderWidth = focused ? 1.5 : 0
        }
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: bounds)
            glass.autoresizingMask = [.width, .height]
            glass.style = .regular
            glass.cornerRadius = 22
            #if APPKIT_27
            if #available(macOS 27.0, *) { glass.effectIsInteractive = true }
            #endif
            glass.contentView = content
            addSubview(glass)
        } else {
            addSubview(content)
        }
        content.wantsLayer = true
        content.layer?.cornerRadius = 22
        content.layer?.borderColor = NSColor.keyboardFocusIndicatorColor.cgColor
        field.placeholderString = "粘贴下载链接"
        field.font = .systemFont(ofSize: 14)
        field.isBordered = false
        field.focusRingType = .none
        field.drawsBackground = false
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingMiddle
        field.setAccessibilityLabel("下载链接")
        (field.cell as? NSTextFieldCell)?.isScrollable = true
        link.image = glyph("link", size: 15)
        link.contentTintColor = .secondaryLabelColor
        [link,field,paste].forEach(content.addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }
    // Treat the icon and padding as part of the text field. Leave the editor and
    // paste button alone so text selection, dropping a URL and VoiceOver still work.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === link || hit === content ? self : hit
    }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(field)
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        content.layer?.borderColor = NSColor.keyboardFocusIndicatorColor.cgColor
    }
    override func layout() {
        super.layout()
        content.frame = bounds
        link.frame = .init(x: 13, y: bounds.midY-11, width: 22, height: 22)
        let h = field.intrinsicContentSize.height
        field.frame = .init(x: 42, y: floor(bounds.midY-h/2), width: max(0,bounds.width-88), height: h)
        paste.frame = .init(x: bounds.width-41, y: bounds.midY-16, width: 32, height: 32)
    }
    override func draw(_ dirtyRect: NSRect) {
        if #available(macOS 26.0, *) { return }
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 22, yRadius: 22)
        NSColor.textBackgroundColor.setFill()
        p.fill()
        NSColor.separatorColor.setStroke()
        p.stroke()
    }
}

final class EmptyState: Flipped {
    let title = text("把链接拖到这里", 17, .semibold)
    let sub = text("也可以在上方粘贴 HTTP 或 HTTPS 直链，按回车下载", 13, .regular, .secondaryLabelColor)
    override init(frame: NSRect) {
        super.init(frame: frame)
        [title,sub].forEach { $0.alignment = .center; addSubview($0) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        let y = bounds.midY + 25
        title.frame = .init(x: 0, y: y, width: bounds.width, height: 25)
        sub.frame = .init(x: 0, y: y+31, width: bounds.width, height: 22)
    }
    override func draw(_ dirtyRect: NSRect) {
        let x = bounds.midX, y = bounds.midY - 38
        for (radius, alpha) in [(40.0, 0.085), (51.0, 0.045)] {
            NSColor.systemBlue.withAlphaComponent(alpha).setFill()
            NSBezierPath(ovalIn: NSRect(x: x-radius, y: y-radius, width: 2*radius, height: 2*radius)).fill()
        }
        for (dx,dy,r) in [(-60.0,-19.0,2.8),(64.0,12.0,2.2),(-50.0,32.0,1.9),(51.0,-34.0,3.2)] {
            (dx > 0 ? NSColor.systemTeal : NSColor.systemBlue).withAlphaComponent(0.55).setFill()
            NSBezierPath(ovalIn: NSRect(x: x+dx-r, y: y+dy-r, width: 2*r, height: 2*r)).fill()
        }
        Mark.paint(in: .init(x: x-29, y: y-29, width: 58, height: 58), tile: false)
    }
}

final class Track: NSView {
    var fraction: Double = 0 { didSet { needsDisplay = true } }
    var tint = NSColor.systemBlue
    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.09).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 2, yRadius: 2).fill()
        var fill = bounds
        fill.size.width *= min(max(fraction, 0), 1)
        tint.setFill()
        NSBezierPath(roundedRect: fill, xRadius: 2, yRadius: 2).fill()
    }
}

final class JobRow: Flipped {
    let job: Job
    let name = text("", 14, .medium)
    let detail = text("", 12, .regular, .secondaryLabelColor)
    let status = text("", 12, .medium)
    let icon = NSImageView()
    let track = Track()
    let primary = ActionButton("pause.fill", help: "暂停", size: 15)
    let options = ActionButton("ellipsis", help: "更多操作", size: 15)
    init(_ job: Job) {
        self.job = job
        super.init(frame: .zero)
        [name,detail,status,icon,track,primary,options].forEach(addSubview)
        name.stringValue = job.name
        name.toolTip = job.target.path
        status.alignment = .right
        status.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let type: String
        switch job.target.pathExtension.lowercased() {
        case "zip","rar","gz","xz","7z","tar": type = "doc.zipper"
        case "jpeg","png","jpg","webp","heic": type = "photo"
        case "dmg","pkg","iso": type = "shippingbox"
        case "mp4","mov","mkv": type = "film"
        case "pdf": type = "doc.richtext"
        default: type = "doc"
        }
        icon.image = glyph(type, size: 23)
        icon.contentTintColor = .systemBlue
        detail.lineBreakMode = .byTruncatingTail
        primary.contentTintColor = .systemBlue
        update()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        let width = bounds.width-144
        icon.frame = .init(x: 2, y: 22, width: 40, height: 36)
        name.frame = .init(x: 57, y: 13, width: width-75, height: 21)
        status.frame = .init(x: 57+width-72, y: 15, width: 72, height: 18)
        track.frame = .init(x: 59, y: 40, width: width-4, height: 4)
        detail.frame = .init(x: 57, y: 50, width: width, height: 19)
        primary.frame = .init(x: bounds.width-68, y: 24, width: 32, height: 32)
        options.frame = .init(x: bounds.width-31, y: 24, width: 32, height: 32)
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemBlue.withAlphaComponent(0.085).setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 18, width: 44, height: 44), xRadius: 10, yRadius: 10).fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.height-0.5, width: bounds.width, height: 0.5).fill()
    }
    func update() {
        let fmt = { (n: Int64) in ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
        let fraction = job.total > 0 ? Double(job.bytes)/Double(job.total) : 0
        var line = fmt(job.bytes)
        if !job.complete && job.total >= 0 { line += " / " + fmt(job.total) }
        let action: (String,String)
        let color: NSColor
        switch job.phase {
        case .active:
            action = ("pause.fill","暂停")
            status.stringValue = job.total > 0 ? "\(Int(100*fraction))%" : "下载中"
            color = .systemBlue
            if job.rate > 0 { line += "    ·    " + fmt(Int64(job.rate)) + "/s" }
        case .paused:
            action = ("play.fill","继续下载")
            status.stringValue = "已暂停"
            color = .secondaryLabelColor
        case .queued:
            action = ("pause.fill","暂停排队")
            status.stringValue = "排队中"
            color = .secondaryLabelColor
        case .done:
            action = ("magnifyingglass","在访达中显示")
            status.stringValue = "已完成"
            color = .systemGreen
            line += "    ·    " + job.target.deletingLastPathComponent().lastPathComponent
        case .failed:
            action = ("arrow.clockwise","重试")
            status.stringValue = "下载失败"
            color = .systemRed
            line = job.note
        }
        detail.stringValue = line
        detail.toolTip = job.phase == .failed ? job.note : nil
        track.tint = color
        track.fraction = job.complete ? 1 : fraction
        status.textColor = color
        if primary.toolTip != action.1 || primary.image == nil {
            primary.image = glyph(action.0, size: 15)
            primary.toolTip = action.1
        }
        primary.setAccessibilityLabel(action.1 + " " + job.name)
    }
}
