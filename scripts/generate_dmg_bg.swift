import AppKit
import CoreGraphics

guard CommandLine.arguments.count >= 3 else {
    fputs("Usage: generate_dmg_bg.swift <out_1x.png> <out_2x.png>\n", stderr)
    exit(1)
}

let out1x = CommandLine.arguments[1]
let out2x = CommandLine.arguments[2]

func renderBackground(scale: CGFloat) -> NSBitmapImageRep {
    let ptW: CGFloat = 660
    let ptH: CGFloat = 420
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(ptW * scale),
        pixelsHigh: Int(ptH * scale),
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: ptW, height: ptH)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    guard let ctx = NSGraphicsContext.current?.cgContext else { fatalError() }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.setAllowsFontSmoothing(true)
    ctx.setShouldSmoothFonts(true)

    let cs = CGColorSpaceCreateDeviceRGB()

    // Pure matte architectural dark carbon surface (blends seamlessly with macOS Finder dark chrome)
    let baseGrad = CGGradient(
        colorsSpace: cs,
        colors: [
            CGColor(red: 0.094, green: 0.096, blue: 0.104, alpha: 1.0),
            CGColor(red: 0.070, green: 0.072, blue: 0.078, alpha: 1.0)
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        baseGrad,
        start: CGPoint(x: ptW * 0.5, y: ptH),
        end: CGPoint(x: ptW * 0.5, y: 0),
        options: []
    )

    // Quiet Swiss-minimal tonal wells for NOCTURNE.app and Applications (no glow, no blue tint)
    let plateCenterY: CGFloat = ptH - 220
    let plateW: CGFloat = 156
    let plateH: CGFloat = 168
    let leftCenterX: CGFloat = 185
    let rightCenterX: CGFloat = 475

    for cx in [leftCenterX, rightCenterX] {
        let plateRect = CGRect(
            x: cx - plateW / 2,
            y: plateCenterY - plateH / 2,
            width: plateW,
            height: plateH
        )
        let platePath = CGPath(roundedRect: plateRect, cornerWidth: 26, cornerHeight: 26, transform: nil)

        ctx.addPath(platePath)
        ctx.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.032))
        ctx.fillPath()

        ctx.addPath(platePath)
        ctx.setLineWidth(0.75)
        ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.075))
        ctx.strokePath()
    }

    // Single razor-clean monochrome hairline arrow (Dieter Rams / Swiss precision)
    let arrowCenterX: CGFloat = ptW * 0.5
    let arrowCenterY: CGFloat = plateCenterY + 6
    ctx.saveGState()
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(1.6)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.34))
    ctx.move(to: CGPoint(x: arrowCenterX - 18, y: arrowCenterY))
    ctx.addLine(to: CGPoint(x: arrowCenterX + 18, y: arrowCenterY))
    ctx.move(to: CGPoint(x: arrowCenterX + 10.5, y: arrowCenterY + 7.0))
    ctx.addLine(to: CGPoint(x: arrowCenterX + 18.5, y: arrowCenterY))
    ctx.addLine(to: CGPoint(x: arrowCenterX + 10.5, y: arrowCenterY - 7.0))
    ctx.strokePath()
    ctx.restoreGState()

    // Minimal Swiss typography — Helvetica Neue (tight negative tracking, sentence case)
    let centerStyle = NSMutableParagraphStyle()
    centerStyle.alignment = .center

    let titleFont = NSFont(name: "HelveticaNeue-Medium", size: 21) ?? NSFont.systemFont(ofSize: 21, weight: .medium)
    let titleAttrs: [NSAttributedString.Key: Any] = [
        .font: titleFont,
        .foregroundColor: NSColor(calibratedWhite: 0.94, alpha: 1.0),
        .kern: -0.5,
        .paragraphStyle: centerStyle
    ]
    NSAttributedString(string: "Nocturne", attributes: titleAttrs)
        .draw(in: CGRect(x: 0, y: ptH - 68, width: ptW, height: 28))

    let subFont = NSFont(name: "HelveticaNeue", size: 12.5) ?? NSFont.systemFont(ofSize: 12.5, weight: .regular)
    let subAttrs: [NSAttributedString.Key: Any] = [
        .font: subFont,
        .foregroundColor: NSColor(calibratedWhite: 0.56, alpha: 1.0),
        .kern: -0.1,
        .paragraphStyle: centerStyle
    ]
    NSAttributedString(string: "Drag to Applications to install", attributes: subAttrs)
        .draw(in: CGRect(x: 0, y: ptH - 92, width: ptW, height: 20))

    let monoFont = NSFont(name: "SFMono-Regular", size: 10.0) ?? NSFont.monospacedSystemFont(ofSize: 10.0, weight: .regular)
    let footAttrs: [NSAttributedString.Key: Any] = [
        .font: monoFont,
        .foregroundColor: NSColor(calibratedWhite: 0.36, alpha: 1.0),
        .paragraphStyle: centerStyle
    ]
    NSAttributedString(string: "macOS 26+  ·  Universal", attributes: footAttrs)
        .draw(in: CGRect(x: 0, y: 26, width: ptW, height: 16))

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let rep1x = renderBackground(scale: 1.0)
let rep2x = renderBackground(scale: 2.0)

try! rep1x.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out1x))
try! rep2x.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out2x))
print("Generated minimal Swiss DMG backgrounds.")
