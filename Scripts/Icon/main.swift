import AppKit
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for points in [16,32,128,256,512] {
    for density in [1,2] {
        let px = points * density
        let size = CGFloat(px)
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                     isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        let shadow = NSShadow()
        shadow.shadowBlurRadius = size * 0.025
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.20)
        shadow.shadowOffset = .init(width: 0, height: -size * 0.02)
        shadow.set()
        Mark.paint(in: NSRect(x: size * 0.098, y: size * 0.098, width: size * 0.804, height: size * 0.804))
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(points)x\(points)" + (density == 2 ? "@2x" : "") + ".png"
        try image.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
    }
}
