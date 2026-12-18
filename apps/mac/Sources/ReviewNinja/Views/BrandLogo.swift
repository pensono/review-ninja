import AppKit
import SwiftUI

/// A logo's silhouette, drawn in a 24-point box and scaled to fit the frame it is given.
struct BrandLogo: Shape {
    enum Segment {
        case m(CGFloat, CGFloat)
        case l(CGFloat, CGFloat)
        case c(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)
        case z
    }

    let segments: [Segment]

    init(_ segments: [Segment]) {
        self.segments = segments
    }

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 24
        let origin = CGPoint(x: rect.midX - 12 * scale, y: rect.midY - 12 * scale)
        let point = { (x: CGFloat, y: CGFloat) in CGPoint(x: origin.x + x * scale, y: origin.y + y * scale) }
        var path = Path()
        for segment in segments {
            switch segment {
            case .m(let x, let y): path.move(to: point(x, y))
            case .l(let x, let y): path.addLine(to: point(x, y))
            case .c(let x1, let y1, let x2, let y2, let x, let y):
                path.addCurve(to: point(x, y), control1: point(x1, y1), control2: point(x2, y2))
            case .z: path.closeSubpath()
            }
        }
        return path
    }

    /// The automations' logos, keyed by `BotSummary.name`.
    static let bots: [String: BrandLogo] = [
        "Vercel": vercel, "Supabase": supabase, "TesterArmy": testerArmy, "Codex": openAI,
    ]

    /// Template `NSImage` for macOS menus, which only display SF Symbols or `NSImage` icons.
    func menuImage(size: CGFloat = 14) -> NSImage {
        let box = NSSize(width: 16, height: 16)
        let image = NSImage(size: box, flipped: true) { _ in
            let inset = (16 - size) / 2
            let rect = CGRect(x: inset, y: inset, width: size, height: size)
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.addPath(self.path(in: rect).cgPath)
            NSColor.black.setFill()
            ctx.fillPath()
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func pixels(_ rects: [(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat)]) -> BrandLogo {
        BrandLogo(
            rects.flatMap { r in
                [.m(r.x, r.y), .l(r.x + r.width, r.y), .l(r.x + r.width, r.y + r.height), .l(r.x, r.y + r.height), .z]
            })
    }

    static let vercel = BrandLogo([
        .m(12, 1.608), .l(24, 22.392), .l(0, 22.392), .z,
    ])
    static let supabase = BrandLogo([
        .m(11.9, 1.036), .c(11.885, 0.05, 10.64, -0.374, 10.026, 0.399), .l(0.764, 12.05), .c(-0.33, 13.427, 0.65, 15.455, 2.409, 15.455),
        .l(11.988, 15.455), .l(12.101, 22.965), .c(12.115, 23.95, 13.36, 24.373, 13.974, 23.601), .l(23.236, 11.948),
        .c(24.329, 10.573, 23.349, 8.545, 21.591, 8.545), .l(11.949, 8.545), .z,
    ])
    static let testerArmy = pixels([
        (7.5, 2.25, 9, 1.5), (4.5, 3.75, 15, 1.5), (3, 5.25, 18, 1.5), (1.5, 6.75, 21, 3), (0, 9.75, 24, 1.5),
        (3, 12.75, 18, 1.5), (3, 14.25, 4.5, 3), (10.5, 14.25, 3, 3), (16.5, 14.25, 4.5, 3), (3, 17.25, 18, 1.5),
        (4.5, 18.75, 15, 1.5), (7.5, 20.25, 9, 1.5),
    ])
    static let openAI = BrandLogo([
        .m(22.282, 9.821), .c(22.825, 8.186, 22.637, 6.397, 21.766, 4.91), .c(20.457, 2.632, 17.826, 1.46, 15.256, 2.01), .c(13.808, 0.4, 11.611, -0.317, 9.492, 0.131),
        .c(7.373, 0.579, 5.653, 2.123, 4.981, 4.182), .c(3.293, 4.528, 1.836, 5.585, 0.983, 7.082), .c(-0.34, 9.357, -0.04, 12.227, 1.726, 14.178), .c(1.181, 15.812, 1.367, 17.602, 2.237, 19.089),
        .c(3.547, 21.369, 6.18, 22.541, 8.751, 21.989), .c(9.895, 23.277, 11.538, 24.01, 13.26, 24), .c(15.894, 24.002, 18.227, 22.302, 19.032, 19.794), .c(20.719, 19.447, 22.176, 18.391, 23.029, 16.894),
        .c(24.337, 14.623, 24.035, 11.769, 22.282, 9.821), .z, .m(13.26, 22.429), .c(12.209, 22.431, 11.19, 22.062, 10.384, 21.388),
        .l(10.525, 21.308), .l(15.304, 18.55), .c(15.546, 18.408, 15.695, 18.149, 15.696, 17.869), .l(15.696, 11.132),
        .l(17.716, 12.3), .c(17.737, 12.31, 17.751, 12.33, 17.754, 12.352), .l(17.754, 17.935), .c(17.749, 20.415, 15.74, 22.424, 13.26, 22.429),
        .z, .m(3.599, 18.304), .c(3.072, 17.393, 2.883, 16.326, 3.065, 15.29), .l(3.207, 15.375),
        .l(7.99, 18.134), .c(8.231, 18.275, 8.529, 18.275, 8.77, 18.134), .l(14.613, 14.765), .l(14.613, 17.097),
        .c(14.612, 17.122, 14.6, 17.145, 14.58, 17.159), .l(9.74, 19.95), .c(7.589, 21.189, 4.842, 20.452, 3.599, 18.304), .z,
        .m(2.341, 7.896), .c(2.872, 6.979, 3.71, 6.281, 4.706, 5.923), .l(4.706, 11.6), .c(4.703, 11.879, 4.851, 12.139, 5.094, 12.277),
        .l(10.909, 15.631), .l(8.889, 16.799), .c(8.866, 16.811, 8.84, 16.811, 8.818, 16.799), .l(3.987, 14.013),
        .c(1.841, 12.769, 1.105, 10.023, 2.341, 7.872), .z, .m(18.937, 11.751), .l(13.104, 8.364),
        .l(15.119, 7.2), .c(15.141, 7.188, 15.168, 7.188, 15.19, 7.2), .l(20.021, 9.991), .c(21.528, 10.861, 22.398, 12.523, 22.253, 14.258),
        .c(22.108, 15.993, 20.975, 17.488, 19.344, 18.096), .l(19.344, 12.418), .c(19.335, 12.14, 19.181, 11.886, 18.937, 11.751), .z,
        .m(20.948, 8.728), .l(20.806, 8.643), .l(16.032, 5.861), .c(15.79, 5.719, 15.489, 5.719, 15.247, 5.861),
        .l(9.409, 9.23), .l(9.409, 6.897), .c(9.406, 6.873, 9.417, 6.85, 9.437, 6.836), .l(14.268, 4.049),
        .c(15.779, 3.179, 17.657, 3.26, 19.088, 4.258), .c(20.518, 5.256, 21.243, 6.99, 20.948, 8.709), .z, .m(8.307, 12.863),
        .l(6.287, 11.699), .c(6.266, 11.687, 6.252, 11.666, 6.249, 11.643), .l(6.249, 6.074), .c(6.251, 4.33, 7.26, 2.745, 8.84, 2.005),
        .c(10.419, 1.266, 12.283, 1.506, 13.624, 2.62), .l(13.482, 2.701), .l(8.704, 5.459), .c(8.462, 5.601, 8.313, 5.86, 8.311, 6.14),
        .z, .m(9.404, 10.498), .l(12.006, 8.998), .l(14.613, 10.498),
        .l(14.613, 13.497), .l(12.016, 14.997), .l(9.409, 13.497), .z,
    ])
}
