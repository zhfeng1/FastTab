import AppKit
import CoreGraphics

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output_iconset_dir>\n", stderr)
    exit(1)
}

let outputDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

func renderIcon(size: Int) -> Data? {
    let s = CGFloat(size)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    guard let ctx = NSGraphicsContext.current?.cgContext else { return nil }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // macOS standard icon inset (~82% canvas) + continuous squircle corner radius
    let inset = s * 0.09
    let bgRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = bgRect.width * 0.225
    let bgPath = CGPath(roundedRect: bgRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Soft outer shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.02), blur: s * 0.04, color: NSColor.black.withAlphaComponent(0.28).cgColor)
    ctx.addPath(bgPath)
    ctx.setFillColor(NSColor(calibratedRed: 0.10, green: 0.13, blue: 0.24, alpha: 1.0).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Rich indigo -> cobalt gradient background
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()
    let colors = [
        NSColor(calibratedRed: 0.11, green: 0.14, blue: 0.28, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.16, green: 0.34, blue: 0.78, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.26, green: 0.58, blue: 0.98, alpha: 1.0).cgColor
    ] as CFArray
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: bgRect.minX, y: bgRect.minY),
            end: CGPoint(x: bgRect.maxX, y: bgRect.maxY),
            options: []
        )
    }

    // Subtle top specular highlight
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
    ctx.setLineWidth(max(1.0, s * 0.012))
    ctx.addPath(bgPath)
    ctx.strokePath()
    ctx.restoreGState()

    // Back window card (frosted translucent)
    let backRect = CGRect(
        x: bgRect.minX + bgRect.width * 0.16,
        y: bgRect.minY + bgRect.height * 0.34,
        width: bgRect.width * 0.56,
        height: bgRect.height * 0.44
    )
    let backPath = CGPath(roundedRect: backRect, cornerWidth: bgRect.width * 0.08, cornerHeight: bgRect.width * 0.08, transform: nil)
    ctx.saveGState()
    ctx.addPath(backPath)
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.24).cgColor)
    ctx.fillPath()
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.35).cgColor)
    ctx.setLineWidth(max(1.0, s * 0.008))
    ctx.addPath(backPath)
    ctx.strokePath()
    ctx.restoreGState()

    // Front window card (crisp white with tab pills at top)
    let frontRect = CGRect(
        x: bgRect.minX + bgRect.width * 0.28,
        y: bgRect.minY + bgRect.height * 0.18,
        width: bgRect.width * 0.56,
        height: bgRect.height * 0.46
    )
    let frontPath = CGPath(roundedRect: frontRect, cornerWidth: bgRect.width * 0.085, cornerHeight: bgRect.width * 0.085, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.025), blur: s * 0.045, color: NSColor.black.withAlphaComponent(0.32).cgColor)
    ctx.addPath(frontPath)
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.96).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Top tab strip inside front card
    let tabY = frontRect.maxY - frontRect.height * 0.26
    let tabH = frontRect.height * 0.15
    let tab1 = CGRect(x: frontRect.minX + frontRect.width * 0.09, y: tabY, width: frontRect.width * 0.36, height: tabH)
    let tab2 = CGRect(x: tab1.maxX + frontRect.width * 0.06, y: tabY, width: frontRect.width * 0.28, height: tabH)

    ctx.setFillColor(NSColor(calibratedRed: 0.16, green: 0.47, blue: 0.96, alpha: 1.0).cgColor)
    ctx.addPath(CGPath(roundedRect: tab1, cornerWidth: tabH * 0.45, cornerHeight: tabH * 0.45, transform: nil))
    ctx.fillPath()

    ctx.setFillColor(NSColor(calibratedRed: 0.78, green: 0.85, blue: 0.95, alpha: 1.0).cgColor)
    ctx.addPath(CGPath(roundedRect: tab2, cornerWidth: tabH * 0.45, cornerHeight: tabH * 0.45, transform: nil))
    ctx.fillPath()

    // Fast-switch arrow glyph (⇥) inside front card body
    let arrowY = frontRect.minY + frontRect.height * 0.36
    let arrowLeft = frontRect.minX + frontRect.width * 0.18
    let arrowRight = frontRect.maxX - frontRect.width * 0.26
    let strokeW = max(1.5, s * 0.032)

    ctx.saveGState()
    ctx.setStrokeColor(NSColor(calibratedRed: 0.13, green: 0.36, blue: 0.85, alpha: 1.0).cgColor)
    ctx.setLineWidth(strokeW)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    // Shaft
    ctx.move(to: CGPoint(x: arrowLeft, y: arrowY))
    ctx.addLine(to: CGPoint(x: arrowRight, y: arrowY))
    // Arrowhead
    let headSize = frontRect.height * 0.15
    ctx.move(to: CGPoint(x: arrowRight - headSize, y: arrowY + headSize))
    ctx.addLine(to: CGPoint(x: arrowRight, y: arrowY))
    ctx.addLine(to: CGPoint(x: arrowRight - headSize, y: arrowY - headSize))
    // Vertical tab stop bar
    let barX = frontRect.maxX - frontRect.width * 0.16
    ctx.move(to: CGPoint(x: barX, y: arrowY - headSize * 1.05))
    ctx.addLine(to: CGPoint(x: barX, y: arrowY + headSize * 1.05))
    ctx.strokePath()
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, px) in specs {
    guard let data = renderIcon(size: px) else {
        fputs("Failed to render \(filename)\n", stderr)
        exit(1)
    }
    try data.write(to: outputDir.appendingPathComponent(filename))
}
