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
        Canvas { context, canvasSize in
            let side = min(canvasSize.width, canvasSize.height)
            let scale = side / 16.0
            let ox = (canvasSize.width - side) / 2
            let oy = (canvasSize.height - side) / 2
            let shading = GraphicsContext.Shading.foreground

            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: ox + x * scale, y: oy + y * scale)
            }

            func fillDot(_ cx: CGFloat, _ cy: CGFloat, r: CGFloat) {
                let d = r * 2 * scale
                let rect = CGRect(x: ox + (cx - r) * scale, y: oy + (cy - r) * scale, width: d, height: d)
                context.fill(Path(ellipseIn: rect), with: shading)
            }

            func strokeDot(_ cx: CGFloat, _ cy: CGFloat, r: CGFloat, lineWidth: CGFloat) {
                let d = r * 2 * scale
                let rect = CGRect(x: ox + (cx - r) * scale, y: oy + (cy - r) * scale, width: d, height: d)
                context.stroke(Path(ellipseIn: rect), with: shading, lineWidth: lineWidth * scale)
            }

            let solidStroke = StrokeStyle(lineWidth: 2.1 * scale, lineCap: .round, lineJoin: .round)

            switch kind {
            case .pullOpen:
                var path = Path()
                path.move(to: pt(4.2, 3.4))
                path.addLine(to: pt(4.2, 12.6))
                path.move(to: pt(11.8, 12.0))
                path.addLine(to: pt(11.8, 6.2))
                path.addQuadCurve(to: pt(9.0, 3.6), control: pt(11.8, 3.6))
                context.stroke(path, with: shading, style: solidStroke)
                fillDot(4.2, 3.4, r: 2.2)
                fillDot(4.2, 12.6, r: 2.2)
                fillDot(11.8, 12.6, r: 2.2)

            case .pullDraft:
                strokeDot(4.2, 3.4, r: 1.9, lineWidth: 1.75)
                strokeDot(4.2, 12.6, r: 1.9, lineWidth: 1.75)
                strokeDot(11.8, 12.6, r: 1.9, lineWidth: 1.75)
                var dashes = Path()
                dashes.move(to: pt(4.2, 6.2))
                dashes.addLine(to: pt(4.2, 9.8))
                dashes.move(to: pt(11.8, 3.8))
                dashes.addLine(to: pt(11.8, 9.8))
                context.stroke(
                    dashes,
                    with: shading,
                    style: StrokeStyle(
                        lineWidth: 1.75 * scale,
                        lineCap: .round,
                        lineJoin: .round,
                        dash: [1.5 * scale, 2.3 * scale]
                    )
                )

            case .pullMerged:
                var path = Path()
                path.move(to: pt(3.8, 12.2))
                path.addCurve(to: pt(8.0, 4.0), control1: pt(3.8, 7.8), control2: pt(8.0, 8.0))
                path.move(to: pt(12.2, 12.2))
                path.addCurve(to: pt(8.0, 4.0), control1: pt(12.2, 7.8), control2: pt(8.0, 8.0))
                context.stroke(path, with: shading, style: solidStroke)
                fillDot(8.0, 3.4, r: 2.35)
                fillDot(3.8, 12.4, r: 2.15)
                fillDot(12.2, 12.4, r: 2.15)

            case .pullClosed:
                var path = Path()
                path.move(to: pt(4.2, 3.4))
                path.addLine(to: pt(4.2, 12.6))
                path.move(to: pt(9.2, 5.5))
                path.addLine(to: pt(14.0, 10.3))
                path.move(to: pt(14.0, 5.5))
                path.addLine(to: pt(9.2, 10.3))
                context.stroke(path, with: shading, style: solidStroke)
                fillDot(4.2, 3.4, r: 2.2)
                fillDot(4.2, 12.6, r: 2.2)

            case .branch:
                var path = Path()
                path.move(to: pt(8.0, 12.0))
                path.addCurve(to: pt(3.8, 3.8), control1: pt(8.0, 8.0), control2: pt(3.8, 8.2))
                path.move(to: pt(8.0, 12.0))
                path.addCurve(to: pt(12.2, 3.8), control1: pt(8.0, 8.0), control2: pt(12.2, 8.2))
                context.stroke(path, with: shading, style: solidStroke)
                fillDot(8.0, 12.6, r: 2.35)
                fillDot(3.8, 3.6, r: 2.15)
                fillDot(12.2, 3.6, r: 2.15)
            }
        }
        .frame(width: size, height: size)
    }
}
