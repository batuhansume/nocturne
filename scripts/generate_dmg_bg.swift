import AppKit
import CoreGraphics

guard CommandLine.arguments.count >= 3 else {
    fputs("Usage: generate_dmg_bg.swift <out_1x.png> <out_2x.png>\n", stderr)
    exit(1)
}

let out1x = CommandLine.arguments[1]
let out2x = CommandLine.arguments[2]

func makeRoundedRectPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func renderBackground(scale: CGFloat) -> NSBitmapImageRep {
    let ptW: CGFloat = 660
    let ptH: CGFloat = 420
    let pxW = Int(ptW * scale)
    let pxH = Int(ptH * scale)

    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pxW,
        pixelsHigh: pxH,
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

    // 1. Deep nocturnal obsidian-indigo base matching NOCTURNE's AppIcon
    let baseGrad = CGGradient(
        colorsSpace: cs,
        colors: [
            CGColor(red: 0.095, green: 0.118, blue: 0.180, alpha: 1.0),
            CGColor(red: 0.055, green: 0.070, blue: 0.115, alpha: 1.0),
            CGColor(red: 0.032, green: 0.042, blue: 0.072, alpha: 1.0)
        ] as CFArray,
        locations: [0.0, 0.52, 1.0]
    )!
    ctx.drawLinearGradient(
        baseGrad,
        start: CGPoint(x: ptW * 0.5, y: ptH),
        end: CGPoint(x: ptW * 0.5, y: 0),
        options: []
    )

    // 2. Soft zenith nocturnal atmospheric glow
    let zenithGlow = CGGradient(
        colorsSpace: cs,
        colors: [
            CGColor(red: 0.36, green: 0.54, blue: 0.86, alpha: 0.14),
            CGColor(red: 0.24, green: 0.36, blue: 0.62, alpha: 0.05),
            CGColor(red: 0.05, green: 0.07, blue: 0.12, alpha: 0.0)
        ] as CFArray,
        locations: [0.0, 0.45, 1.0]
    )!
    ctx.drawRadialGradient(
        zenithGlow,
        startCenter: CGPoint(x: ptW * 0.5, y: ptH * 0.96),
        startRadius: 0,
        endCenter: CGPoint(x: ptW * 0.5, y: ptH * 0.96),
        endRadius: 380,
        options: []
    )

    // Subtle cool sapphire refraction glow centered behind the transfer arrow
    let centerGlow = CGGradient(
        colorsSpace: cs,
        colors: [
            CGColor(red: 0.42, green: 0.68, blue: 1.0, alpha: 0.11),
            CGColor(red: 0.42, green: 0.68, blue: 1.0, alpha: 0.0)
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(
        centerGlow,
        startCenter: CGPoint(x: ptW * 0.5, y: ptH - 224),
        startRadius: 0,
        endCenter: CGPoint(x: ptW * 0.5, y: ptH - 224),
        endRadius: 130,
        options: []
    )

    // 3. Recessed Liquid Glass landing plates housing icon + Finder label cleanly
    let plateCenterY: CGFloat = ptH - 224
    let plateW: CGFloat = 158
    let plateH: CGFloat = 172
    let leftCenterX: CGFloat = 185
    let rightCenterX: CGFloat = 475

    for cx in [leftCenterX, rightCenterX] {
        let plateRect = CGRect(
            x: cx - plateW / 2,
            y: plateCenterY - plateH / 2,
            width: plateW,
            height: plateH
        )
        let platePath = makeRoundedRectPath(plateRect, radius: 32)

        // Subtle frosted glass fill
        ctx.saveGState()
        ctx.addPath(platePath)
        ctx.clip()
        let plateGrad = CGGradient(
            colorsSpace: cs,
            colors: [
                CGColor(red: 0.80, green: 0.88, blue: 1.0, alpha: 0.075),
                CGColor(red: 0.55, green: 0.68, blue: 0.90, alpha: 0.025)
            ] as CFArray,
            locations: [0.0, 1.0]
        )!
        ctx.drawLinearGradient(
            plateGrad,
            start: CGPoint(x: cx, y: plateRect.maxY),
            end: CGPoint(x: cx, y: plateRect.minY),
            options: []
        )
        ctx.restoreGState()

        // Hairline specular glass border
        ctx.saveGState()
        ctx.addPath(platePath)
        ctx.setLineWidth(1.0)
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        let rimGrad = CGGradient(
            colorsSpace: cs,
            colors: [
                CGColor(red: 0.85, green: 0.93, blue: 1.0, alpha: 0.24),
                CGColor(red: 0.65, green: 0.78, blue: 0.95, alpha: 0.06),
                CGColor(red: 0.75, green: 0.86, blue: 1.0, alpha: 0.10)
            ] as CFArray,
            locations: [0.0, 0.55, 1.0]
        )!
        ctx.drawLinearGradient(
            rimGrad,
            start: CGPoint(x: plateRect.minX, y: plateRect.maxY),
            end: CGPoint(x: plateRect.maxX, y: plateRect.minY),
            options: []
        )
        ctx.restoreGState()
    }

    // 4. Sculpted Liquid Glass directional arrow pill between the two icons
    let arrowCenterX: CGFloat = ptW * 0.5
    let arrowCenterY: CGFloat = plateCenterY

    let pillR: CGFloat = 24
    let pillRect = CGRect(x: arrowCenterX - pillR, y: arrowCenterY - pillR, width: pillR * 2, height: pillR * 2)
    let pillPath = CGPath(ellipseIn: pillRect, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 12, color: CGColor(gray: 0, alpha: 0.35))
    ctx.addPath(pillPath)
    ctx.setFillColor(CGColor(red: 0.14, green: 0.19, blue: 0.30, alpha: 0.72))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(pillPath)
    ctx.setLineWidth(1.0)
    ctx.setStrokeColor(CGColor(red: 0.72, green: 0.86, blue: 1.0, alpha: 0.32))
    ctx.strokePath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(2.4)
    ctx.setStrokeColor(CGColor(red: 0.58, green: 0.80, blue: 1.0, alpha: 0.95))
    ctx.move(to: CGPoint(x: arrowCenterX - 8.5, y: arrowCenterY))
    ctx.addLine(to: CGPoint(x: arrowCenterX + 8.0, y: arrowCenterY))
    ctx.move(to: CGPoint(x: arrowCenterX + 2.0, y: arrowCenterY + 6.5))
    ctx.addLine(to: CGPoint(x: arrowCenterX + 8.5, y: arrowCenterY))
    ctx.addLine(to: CGPoint(x: arrowCenterX + 2.0, y: arrowCenterY - 6.5))
    ctx.strokePath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.setLineWidth(1.0)
    ctx.setStrokeColor(CGColor(red: 0.65, green: 0.80, blue: 1.0, alpha: 0.16))
    ctx.move(to: CGPoint(x: leftCenterX + plateW / 2 + 12, y: arrowCenterY))
    ctx.addLine(to: CGPoint(x: arrowCenterX - pillR - 10, y: arrowCenterY))
    ctx.move(to: CGPoint(x: arrowCenterX + pillR + 10, y: arrowCenterY))
    ctx.addLine(to: CGPoint(x: rightCenterX - plateW / 2 - 12, y: arrowCenterY))
    ctx.strokePath()
    ctx.restoreGState()

    // 5. Refined minimal Helvetica Neue typography (matching Nocturne banner cleanly)
    let centerStyle = NSMutableParagraphStyle()
    centerStyle.alignment = .center

    let titleFont = NSFont(name: "HelveticaNeue-Medium", size: 21) ?? NSFont.systemFont(ofSize: 21, weight: .medium)
    let titleAttrs: [NSAttributedString.Key: Any] = [
        .font: titleFont,
        .foregroundColor: NSColor(calibratedRed: 0.95, green: 0.97, blue: 1.0, alpha: 0.95),
        .kern: 1.2,
        .paragraphStyle: centerStyle
    ]
    NSAttributedString(string: "NOCTURNE", attributes: titleAttrs)
        .draw(in: CGRect(x: 0, y: ptH - 70, width: ptW, height: 30))

    let subFont = NSFont(name: "HelveticaNeue", size: 12.5) ?? NSFont.systemFont(ofSize: 12.5, weight: .regular)
    let subAttrs: [NSAttributedString.Key: Any] = [
        .font: subFont,
        .foregroundColor: NSColor(calibratedRed: 0.72, green: 0.79, blue: 0.90, alpha: 0.72),
        .kern: -0.1,
        .paragraphStyle: centerStyle
    ]
    NSAttributedString(string: "Drag NOCTURNE into Applications to install", attributes: subAttrs)
        .draw(in: CGRect(x: 0, y: ptH - 94, width: ptW, height: 22))

    let monoFont = NSFont(name: "SFMono-Regular", size: 10.0) ?? NSFont.monospacedSystemFont(ofSize: 10.0, weight: .regular)
    let footAttrs: [NSAttributedString.Key: Any] = [
        .font: monoFont,
        .foregroundColor: NSColor(calibratedRed: 0.62, green: 0.70, blue: 0.84, alpha: 0.44),
        .paragraphStyle: centerStyle
    ]
    NSAttributedString(string: "macOS 26+  ·  Apple Silicon & Intel", attributes: footAttrs)
        .draw(in: CGRect(x: 0, y: 24, width: ptW, height: 18))

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let rep1x = renderBackground(scale: 1.0)
let rep2x = renderBackground(scale: 2.0)

try! rep1x.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out1x))
try! rep2x.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out2x))
print("Restored nocturnal Liquid Glass DMG backgrounds.")
