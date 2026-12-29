import AppKit

// Static fallback for Macs without actool. Reuse the Icon Composer artwork
// and paint its front-to-back layer list in reverse order.
struct Document: Decodable {
    // The fallback represents the default appearance. Ignore platform-specific
    // overrides (such as dark and tinted fills) when decoding the source SVGs.
    struct Layer: Decodable {
        let imageName: String
        enum CodingKeys: String, CodingKey { case imageName = "image-name" }
    }
    struct Group: Decodable {
        let layers: [Layer]
    }
    let groups: [Group]
    let fill: [String: [String]]
}

let source = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let folder = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: source.appendingPathComponent("icon.json")))
let layers = document.groups.flatMap(\.layers).reversed().map { layer -> NSImage in
    guard let image = NSImage(contentsOf: source.appendingPathComponent("Assets").appendingPathComponent(layer.imageName))
    else { fatalError("Invalid icon layer: \(layer)") }
    return image
}
let colors = (document.fill["linear-gradient"] ?? []).map { value -> NSColor in
    let parts = value.dropFirst("srgb:".count).split(separator: ",").compactMap { Double($0) }
    precondition(value.hasPrefix("srgb:") && parts.count == 4, "Unsupported icon color: \(value)")
    return NSColor(srgbRed: parts[0], green: parts[1], blue: parts[2], alpha: parts[3])
}
guard let background = NSGradient(colors: colors), !layers.isEmpty else { fatalError("Missing icon artwork") }

for points in [16,32,128,256,512] {
    for density in [1,2] {
        let px = points * density
        let size = CGFloat(px)
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                     isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        let frame = NSRect(x: size * 0.098, y: size * 0.098, width: size * 0.804, height: size * 0.804)
        let radius = frame.width * 0.23
        let tile = NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = size * 0.025
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.20)
        shadow.shadowOffset = .init(width: 0, height: -size * 0.02)
        shadow.set()
        colors[0].setFill()
        tile.fill()
        NSGraphicsContext.restoreGraphicsState()
        tile.addClip()
        background.draw(in: frame, angle: -90)
        for layer in layers { layer.draw(in: frame) }
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(points)x\(points)" + (density == 2 ? "@2x" : "") + ".png"
        try image.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
    }
}
