// Run `swift Tools/RenderAppIcons.swift` from the project root after editing InkStar.svg.
import AppKit
import UniformTypeIdentifiers

let icons = URL(fileURLWithPath: "Wisp/Assets.xcassets/AppIcon.appiconset", isDirectory: true)
guard let mark = NSImage(contentsOfFile: "Transfer/Brand.xcassets/InkStar.imageset/InkStar.svg") else {
    fatalError("Missing InkStar.svg")
}

func render(_ filename: String, pixels: Int, mac: Bool) throws {
    let side = CGFloat(pixels)
    let alpha: CGImageAlphaInfo = mac ? .premultipliedLast : .noneSkipLast
    let bitmap = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                           bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: alpha.rawValue)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
    let bounds = NSRect(x: 0, y: 0, width: side, height: side)
    let margin = mac ? (side * 0.098).rounded() : 0
    let paper = bounds.insetBy(dx: margin, dy: margin)
    NSColor.white.setFill()
    if mac {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = side * 0.022
        shadow.shadowOffset = NSSize(width: 0, height: -side * 0.014)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.24)
        shadow.set()
        let radius = paper.width * 0.225
        NSBezierPath(roundedRect: paper, xRadius: radius, yRadius: radius).fill()
        NSGraphicsContext.restoreGraphicsState()
    } else {
        paper.fill()
    }
    // Give the smallest menu and Finder icons a little more ink.
    let inset = paper.width * (pixels <= 32 ? 0.075 : 0.135)
    let frame = paper.insetBy(dx: inset, dy: inset).offsetBy(dx: 0, dy: -paper.height * 0.018)
    mark.draw(in: frame)
    let url = icons.appendingPathComponent(filename)
    let output = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(output, bitmap.makeImage()!, nil)
    guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
}

try render("Wisp.png", pixels: 1024, mac: false)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        try render("Mac-\(points)-\(scale)x.png", pixels: points * scale, mac: true)
    }
}
