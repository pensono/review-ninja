#!/usr/bin/env swift
// Renders the 1x and 2x Retina background artwork for Review-Ninja.dmg and
// combines them into a single HiDPI TIFF using `tiffutil -cathidpicheck`.
//
// Finder always draws icon labels in black over custom DMG background images
// (even in Dark Mode), so this canvas uses a crisp studio-light surface that
// keeps both icons and labels sharp in Light Mode and Dark Mode alike.
//
// Usage: swift render-dmg-background.swift <output.tiff>

import AppKit
import CoreGraphics
import Foundation

struct Layout {
    static let width: CGFloat = 660
    static let height: CGFloat = 400
    static let appCenter = CGPoint(x: 180, y: 188)
    static let appsCenter = CGPoint(x: 480, y: 188)
}

enum Palette {
    static func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
    }

    static func nsRGBA(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
    }

    static let bgTop = rgba(251, 252, 254)
    static let bgBottom = rgba(241, 244, 249)
    static let glowLeft = rgba(76, 154, 255, 0.065)
    static let glowRight = rgba(86, 211, 100, 0.055)
    static let dotBaseRGB: (CGFloat, CGFloat, CGFloat) = (15 / 255, 23 / 255, 42 / 255)
    static let wellFill = rgba(255, 255, 255, 0.58)
    static let wellStroke = rgba(15, 23, 42, 0.16)
    static let arrowStart = rgba(15, 23, 42, 0.08)
    static let arrowEnd = rgba(15, 23, 42, 0.52)
    static let arrowHead = rgba(15, 23, 42, 0.58)
    static let titleText = nsRGBA(15, 23, 42, 0.92)
    static let subtitleText = nsRGBA(71, 85, 105, 0.86)
    static let badgeBg = rgba(17, 23, 31)
    static let badgeBorder = rgba(15, 23, 42, 0.14)
    static let badgeVisor = rgba(244, 246, 250)
    static let badgeEyes = rgba(17, 23, 31)
}

func drawNinjaMark(in ctx: CGContext, rect: CGRect) {
    ctx.saveGState()
    // Map the 824x824 icon coordinate space (100..924) into `rect`.
    ctx.translateBy(x: rect.minX, y: rect.minY)
    ctx.scaleBy(x: rect.width / 824.0, y: rect.height / 824.0)
    ctx.translateBy(x: -100, y: -100)

    let squircle = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                          cornerWidth: 186, cornerHeight: 186, transform: nil)
    ctx.addPath(squircle)
    ctx.setFillColor(Palette.badgeBg)
    ctx.fillPath()

    ctx.addPath(squircle)
    ctx.setStrokeColor(Palette.badgeBorder)
    ctx.setLineWidth(20)
    ctx.strokePath()

    let visor = CGPath(roundedRect: CGRect(x: 212, y: 420, width: 600, height: 184),
                       cornerWidth: 92, cornerHeight: 92, transform: nil)
    ctx.addPath(visor)
    ctx.setFillColor(Palette.badgeVisor)
    ctx.fillPath()

    // Left eye
    ctx.beginPath()
    ctx.move(to: CGPoint(x: 325, y: 485))
    ctx.addLine(to: CGPoint(x: 475, y: 523))
    ctx.addCurve(to: CGPoint(x: 325, y: 485),
                 control1: CGPoint(x: 471, y: 577),
                 control2: CGPoint(x: 377.5, y: 560))
    ctx.closePath()

    // Right eye
    ctx.move(to: CGPoint(x: 699, y: 485))
    ctx.addLine(to: CGPoint(x: 549, y: 523))
    ctx.addCurve(to: CGPoint(x: 699, y: 485),
                 control1: CGPoint(x: 553, y: 577),
                 control2: CGPoint(x: 646.5, y: 560))
    ctx.closePath()

    ctx.setFillColor(Palette.badgeEyes)
    ctx.fillPath()
    ctx.restoreGState()
}

func drawRadialGlow(in ctx: CGContext, center: CGPoint, radius: CGFloat, color: CGColor) {
    let cs = CGColorSpaceCreateDeviceRGB()
    let clear = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0)
    guard let grad = CGGradient(colorsSpace: cs, colors: [color, clear] as CFArray, locations: [0, 1]) else {
        return
    }
    ctx.saveGState()
    ctx.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    ctx.restoreGState()
}

func renderPNG(to url: URL, scale: CGFloat) throws {
    let pixelW = Int(Layout.width * scale)
    let pixelH = Int(Layout.height * scale)

    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelW,
        pixelsHigh: pixelH,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        throw NSError(domain: "render-dmg-background", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap"])
    }
    rep.size = NSSize(width: Layout.width, height: Layout.height)

    guard let baseCtx = NSGraphicsContext(bitmapImageRep: rep) else {
        throw NSError(domain: "render-dmg-background", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create graphics context"])
    }

    let ctx = baseCtx.cgContext
    // Flip to top-left coordinate system (matching Finder's Iloc coordinates) and
    // wrap in a flipped NSGraphicsContext so NSString draws right-side up.
    ctx.translateBy(x: 0, y: Layout.height)
    ctx.scaleBy(x: 1, y: -1)
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx

    let cs = CGColorSpaceCreateDeviceRGB()

    // 1. Clean studio-light vertical gradient.
    if let bgGrad = CGGradient(colorsSpace: cs, colors: [Palette.bgTop, Palette.bgBottom] as CFArray, locations: [0, 1]) {
        ctx.drawLinearGradient(bgGrad,
                               start: CGPoint(x: Layout.width / 2, y: 0),
                               end: CGPoint(x: Layout.width / 2, y: Layout.height),
                               options: [])
    }

    // 2. Soft ambient glows echoing Review Ninja's diff accents.
    drawRadialGlow(in: ctx, center: CGPoint(x: Layout.appCenter.x, y: Layout.appCenter.y - 6), radius: 210, color: Palette.glowLeft)
    drawRadialGlow(in: ctx, center: CGPoint(x: Layout.appsCenter.x, y: Layout.appsCenter.y - 6), radius: 210, color: Palette.glowRight)

    // 3. Subtle architectural micro-dot grid, softly vignetted toward the window edges.
    let spacing: CGFloat = 20
    let cx = Layout.width / 2
    let cy = Layout.height / 2
    let maxDist = hypot(cx, cy)
    var gy: CGFloat = 20
    while gy < Layout.height {
        var gx: CGFloat = 20
        while gx < Layout.width {
            let norm = hypot((gx - cx) / 1.15, gy - cy) / maxDist
            let falloff = max(0, 1 - norm * 1.15)
            let alpha = 0.052 * falloff
            if alpha > 0.004 {
                ctx.setFillColor(CGColor(srgbRed: Palette.dotBaseRGB.0,
                                         green: Palette.dotBaseRGB.1,
                                         blue: Palette.dotBaseRGB.2,
                                         alpha: alpha))
                ctx.fillEllipse(in: CGRect(x: gx - 0.75, y: gy - 0.75, width: 1.5, height: 1.5))
            }
            gx += spacing
        }
        gy += spacing
    }

    // 4. Header wordmark: mini ninja icon + "Review Ninja".
    let titleStr = "Review Ninja"
    let titleFont = NSFont.systemFont(ofSize: 16.5, weight: .semibold)
    let titleAttrs: [NSAttributedString.Key: Any] = [
        .font: titleFont,
        .foregroundColor: Palette.titleText,
        .kern: -0.35,
    ]
    let titleSize = (titleStr as NSString).size(withAttributes: titleAttrs)
    let markSize: CGFloat = 22
    let gap: CGFloat = 8.5
    let lockupW = markSize + gap + titleSize.width
    let lockupX = (Layout.width - lockupW) / 2
    let lockupY: CGFloat = 36

    drawNinjaMark(in: ctx, rect: CGRect(x: lockupX, y: lockupY, width: markSize, height: markSize))

    let titleY = lockupY + (markSize - titleSize.height) / 2 - 0.5
    (titleStr as NSString).draw(at: NSPoint(x: lockupX + markSize + gap, y: titleY), withAttributes: titleAttrs)

    // 5. Crisp dashed drop-target squircle framing the Applications icon.
    let wellW: CGFloat = 148
    let wellH: CGFloat = 140
    let wellRect = CGRect(
        x: Layout.appsCenter.x - wellW / 2,
        y: Layout.appsCenter.y - wellH / 2 + 3,
        width: wellW,
        height: wellH
    )
    let wellPath = CGPath(roundedRect: wellRect, cornerWidth: 28, cornerHeight: 28, transform: nil)
    ctx.saveGState()
    ctx.addPath(wellPath)
    ctx.setFillColor(Palette.wellFill)
    ctx.fillPath()

    ctx.addPath(wellPath)
    ctx.setStrokeColor(Palette.wellStroke)
    ctx.setLineWidth(1.5)
    ctx.setLineDash(phase: 0, lengths: [6, 5])
    ctx.strokePath()
    ctx.restoreGState()

    // 6. Clean directional arrow from Review Ninja.app -> Applications.
    let arrowY = Layout.appCenter.y + 1
    let arrowLeft: CGFloat = 286
    let arrowRight: CGFloat = 374
    let headSize: CGFloat = 9.5

    ctx.saveGState()
    let shaftRect = CGRect(x: arrowLeft, y: arrowY - 1.15, width: arrowRight - arrowLeft - 2, height: 2.3)
    let shaftPath = CGPath(roundedRect: shaftRect, cornerWidth: 1.15, cornerHeight: 1.15, transform: nil)
    ctx.addPath(shaftPath)
    ctx.clip()
    if let arrowGrad = CGGradient(colorsSpace: cs, colors: [Palette.arrowStart, Palette.arrowEnd] as CFArray, locations: [0, 1]) {
        ctx.drawLinearGradient(arrowGrad,
                               start: CGPoint(x: arrowLeft, y: arrowY),
                               end: CGPoint(x: arrowRight, y: arrowY),
                               options: [])
    }
    ctx.restoreGState()

    ctx.saveGState()
    ctx.beginPath()
    ctx.move(to: CGPoint(x: arrowRight - headSize, y: arrowY - headSize * 0.85))
    ctx.addLine(to: CGPoint(x: arrowRight, y: arrowY))
    ctx.addLine(to: CGPoint(x: arrowRight - headSize, y: arrowY + headSize * 0.85))
    ctx.setStrokeColor(Palette.arrowHead)
    ctx.setLineWidth(2.3)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.strokePath()
    ctx.restoreGState()

    // 7. Quiet bottom instruction line.
    let hint = "Drag Review Ninja into Applications to install"
    let hintFont = NSFont.systemFont(ofSize: 12.5, weight: .regular)
    let hintAttrs: [NSAttributedString.Key: Any] = [
        .font: hintFont,
        .foregroundColor: Palette.subtitleText,
        .kern: -0.1,
    ]
    let hintSize = (hint as NSString).size(withAttributes: hintAttrs)
    (hint as NSString).draw(
        at: NSPoint(x: (Layout.width - hintSize.width) / 2, y: 338),
        withAttributes: hintAttrs
    )

    NSGraphicsContext.restoreGraphicsState()

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "render-dmg-background", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    try pngData.write(to: url)
}

func main() throws {
    let args = CommandLine.arguments
    guard args.count >= 2 else {
        fputs("usage: render-dmg-background.swift <output.tiff>\n", stderr)
        exit(64)
    }

    let outputURL = URL(fileURLWithPath: args[1])

    let tmpDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("review-ninja-dmg-bg-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    let png1x = tmpDir.appendingPathComponent("bg@1x.png")
    let png2x = tmpDir.appendingPathComponent("bg@2x.png")
    try renderPNG(to: png1x, scale: 1)
    try renderPNG(to: png2x, scale: 2)

    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/tiffutil")
    proc.arguments = ["-cathidpicheck", png1x.path, png2x.path, "-out", outputURL.path]
    try proc.run()
    proc.waitUntilExit()
    guard proc.terminationStatus == 0 else {
        throw NSError(domain: "render-dmg-background", code: Int(proc.terminationStatus),
                      userInfo: [NSLocalizedDescriptionKey: "tiffutil exited with \(proc.terminationStatus)"])
    }
}

do {
    try main()
} catch {
    fputs("error: \(error.localizedDescription)\n", stderr)
    exit(1)
}
