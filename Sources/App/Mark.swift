import AppKit

enum Mark {
    static let blue = NSColor(srgbRed: 0.12, green: 0.37, blue: 0.93, alpha: 1)
    static let aqua = NSColor(srgbRed: 0.42, green: 0.96, blue: 0.90, alpha: 1)

    static func paint(in box: NSRect, tile: Bool = true) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let t = NSAffineTransform()
        t.translateX(by: box.minX, yBy: box.minY)
        t.scale(by: box.width / 100)
        if NSGraphicsContext.current?.isFlipped == true {
            t.translateX(by: 0, yBy: 100)
            t.scaleX(by: 1, yBy: -1)
        }
        t.concat()
        if tile {
            let tile = NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: 100, height: 100), xRadius: 23, yRadius: 23)
            NSGradient(colors: [.init(srgbRed: 0.21, green: 0.68, blue: 1, alpha: 1),
                                blue, .init(srgbRed: 0.21, green: 0.18, blue: 0.79, alpha: 1)])!.draw(in: tile, angle: -65)
            NSColor.white.withAlphaComponent(0.18).setStroke()
            tile.lineWidth = 1.2
            tile.stroke()
        }
        let tray = NSBezierPath()
        tray.move(to: .init(x: 20, y: 39))
        tray.line(to: .init(x: 20, y: 31))
        tray.curve(to: .init(x: 31, y: 20), controlPoint1: .init(x: 20, y: 24), controlPoint2: .init(x: 24, y: 20))
        tray.line(to: .init(x: 69, y: 20))
        tray.curve(to: .init(x: 80, y: 31), controlPoint1: .init(x: 76, y: 20), controlPoint2: .init(x: 80, y: 24))
        tray.line(to: .init(x: 80, y: 39))
        tray.lineWidth = 9
        tray.lineCapStyle = .round
        (tile ? aqua : .systemTeal).setStroke()
        tray.stroke()
        let arrow = NSBezierPath()
        arrow.move(to: .init(x: 50, y: 80))
        arrow.line(to: .init(x: 50, y: 41))
        arrow.move(to: .init(x: 32, y: 57))
        arrow.line(to: .init(x: 50, y: 39))
        arrow.line(to: .init(x: 68, y: 57))
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        arrow.lineWidth = 10
        (tile ? NSColor.white : NSColor.systemBlue).setStroke()
        arrow.stroke()
    }
}
