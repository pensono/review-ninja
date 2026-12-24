import AppKit
import SwiftUI

/// Bold, minimal Git state glyphs on a 16x16 coordinate grid (no tiny arrowheads),
/// designed to stay legible at 12-13pt and remain distinguishable without color.
enum GitIconKind {
    case pullOpen
    case pullDraft
    case pullMerged
    case pullClosed
    case branch

    func draw(in cg: CGContext, rect: CGRect, color: CGColor) {
        cg.saveGState()
        cg.translateBy(x: rect.minX, y: rect.minY)
        cg.scaleBy(x: rect.width / 16.0, y: rect.height / 16.0)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        cg.setStrokeColor(color)
        cg.setFillColor(color)

        switch self {
        case .pullOpen:
            cg.setLineWidth(2.1)
            cg.move(to: CGPoint(x: 4.2, y: 3.4))
            cg.addLine(to: CGPoint(x: 4.2, y: 12.6))
            cg.strokePath()
            fillDot(cg, cx: 4.2, cy: 3.4, r: 2.2)
            fillDot(cg, cx: 4.2, cy: 12.6, r: 2.2)

            cg.move(to: CGPoint(x: 11.8, y: 12.0))
            cg.addLine(to: CGPoint(x: 11.8, y: 6.2))
            cg.addQuadCurve(to: CGPoint(x: 9.0, y: 3.6), control: CGPoint(x: 11.8, y: 3.6))
            cg.strokePath()
            fillDot(cg, cx: 11.8, cy: 12.6, r: 2.2)

        case .pullDraft:
            strokeDot(cg, cx: 4.2, cy: 3.4, r: 1.9, lineWidth: 1.75)
            strokeDot(cg, cx: 4.2, cy: 12.6, r: 1.9, lineWidth: 1.75)
            strokeDot(cg, cx: 11.8, cy: 12.6, r: 1.9, lineWidth: 1.75)
            cg.setLineWidth(1.75)
            cg.setLineDash(phase: 0, lengths: [1.5, 2.3])
            cg.move(to: CGPoint(x: 4.2, y: 6.2))
            cg.addLine(to: CGPoint(x: 4.2, y: 9.8))
            cg.move(to: CGPoint(x: 11.8, y: 3.8))
            cg.addLine(to: CGPoint(x: 11.8, y: 9.8))
            cg.strokePath()
            cg.setLineDash(phase: 0, lengths: [])

        case .pullMerged:
            cg.setLineWidth(2.1)
            cg.move(to: CGPoint(x: 3.8, y: 12.2))
            cg.addCurve(
                to: CGPoint(x: 8.0, y: 4.0),
                control1: CGPoint(x: 3.8, y: 7.8),
                control2: CGPoint(x: 8.0, y: 8.0)
            )
            cg.move(to: CGPoint(x: 12.2, y: 12.2))
            cg.addCurve(
                to: CGPoint(x: 8.0, y: 4.0),
                control1: CGPoint(x: 12.2, y: 7.8),
                control2: CGPoint(x: 8.0, y: 8.0)
            )
            cg.strokePath()
            fillDot(cg, cx: 8.0, cy: 3.4, r: 2.35)
            fillDot(cg, cx: 3.8, cy: 12.4, r: 2.15)
            fillDot(cg, cx: 12.2, cy: 12.4, r: 2.15)

        case .pullClosed:
            cg.setLineWidth(2.1)
            cg.move(to: CGPoint(x: 4.2, y: 3.4))
            cg.addLine(to: CGPoint(x: 4.2, y: 12.6))
            cg.strokePath()
            fillDot(cg, cx: 4.2, cy: 3.4, r: 2.2)
            fillDot(cg, cx: 4.2, cy: 12.6, r: 2.2)
            cg.move(to: CGPoint(x: 9.2, y: 5.5))
            cg.addLine(to: CGPoint(x: 14.0, y: 10.3))
            cg.move(to: CGPoint(x: 14.0, y: 5.5))
            cg.addLine(to: CGPoint(x: 9.2, y: 10.3))
            cg.strokePath()

        case .branch:
            cg.setLineWidth(2.1)
            cg.move(to: CGPoint(x: 8.0, y: 12.0))
            cg.addCurve(
                to: CGPoint(x: 3.8, y: 3.8),
                control1: CGPoint(x: 8.0, y: 8.0),
                control2: CGPoint(x: 3.8, y: 8.2)
            )
            cg.move(to: CGPoint(x: 8.0, y: 12.0))
            cg.addCurve(
                to: CGPoint(x: 12.2, y: 3.8),
                control1: CGPoint(x: 8.0, y: 8.0),
                control2: CGPoint(x: 12.2, y: 8.2)
            )
            cg.strokePath()
            fillDot(cg, cx: 8.0, cy: 12.6, r: 2.35)
            fillDot(cg, cx: 3.8, cy: 3.6, r: 2.15)
            fillDot(cg, cx: 12.2, cy: 3.6, r: 2.15)
        }

        cg.restoreGState()
    }

    private struct CacheKey: Hashable {
        let kind: GitIconKind
        let tenths: Int
    }

    @MainActor
    private static var templateCache: [CacheKey: NSImage] = [:]

    /// Cached template `NSImage` for crisp, low-overhead rendering across repeated list rows.
    @MainActor
    func cachedTemplateNSImage(size: CGFloat = 14) -> NSImage {
        let key = CacheKey(kind: self, tenths: Int((size * 10).rounded()))
        if let cached = Self.templateCache[key] { return cached }
        let image = templateNSImage(size: size)
        Self.templateCache[key] = image
        return image
    }

    /// Template `NSImage` for AppKit menus and `Label` slots that expect an `Image(nsImage:)`.
    func templateNSImage(size: CGFloat = 14) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            guard let cg = NSGraphicsContext.current?.cgContext else { return false }
            self.draw(in: cg, rect: rect, color: NSColor.black.cgColor)
            return true
        }
        image.isTemplate = true
        return image
    }

    private func fillDot(_ cg: CGContext, cx: CGFloat, cy: CGFloat, r: CGFloat) {
        cg.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
    }

    private func strokeDot(_ cg: CGContext, cx: CGFloat, cy: CGFloat, r: CGFloat, lineWidth: CGFloat) {
        cg.setLineWidth(lineWidth)
        cg.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
    }
}

/// Renders a `GitIconKind` using the current SwiftUI `.foregroundStyle`.
struct GitIcon: View {
    let kind: GitIconKind
    var size: CGFloat = 13

    init(_ kind: GitIconKind, size: CGFloat = 13) {
        self.kind = kind
        self.size = size
    }

    var body: some View {
        Image(nsImage: kind.cachedTemplateNSImage(size: size))
            .renderingMode(.template)
            .frame(width: size, height: size)
    }
}
