import Foundation

public struct FloatingPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct FloatingWindowInput: Equatable, Sendable {
    public var id: String
    /// Vertical center of the anchored code line in document coordinates, or `nil` for whole-file / outdated threads.
    public var anchorY: Double?
    public var side: DiffSide
    public var height: Double
    /// User drag offset relative to the window's natural anchor position, when moved manually.
    public var dragOffset: FloatingPoint?

    public init(
        id: String, anchorY: Double?, side: DiffSide, height: Double, dragOffset: FloatingPoint? = nil
    ) {
        self.id = id
        self.anchorY = anchorY
        self.side = side
        self.height = height
        self.dragOffset = dragOffset
    }
}

/// Cubic Bezier curve from the anchored code line to the floating window's title bar.
public struct FloatingConnector: Equatable, Sendable {
    public var anchor: FloatingPoint
    public var target: FloatingPoint
    public var control1: FloatingPoint
    public var control2: FloatingPoint

    public init(
        anchor: FloatingPoint, target: FloatingPoint, control1: FloatingPoint, control2: FloatingPoint
    ) {
        self.anchor = anchor
        self.target = target
        self.control1 = control1
        self.control2 = control2
    }
}

public struct FloatingWindowPlacement: Equatable, Sendable {
    public var id: String
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var defaultX: Double
    public var defaultY: Double
    public var isDragged: Bool
    public var connector: FloatingConnector?

    public var maxY: Double { y + height }
}

private func clamp(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
    min(max(value, lower), max(lower, upper))
}

public func floatingCardWidth(
    viewportWidth: Double, mode: ViewMode, side: DiffSide, splitX: Double, gutterWidth: Double
) -> Double {
    let maxInViewport = max(200, viewportWidth - 24)
    if mode == .split {
        // In split view, comments sit across the divider on the opposite half so the commented code stays unobstructed.
        let oppositeHalf = side == .right ? splitX : max(0, viewportWidth - splitX)
        let preferred = clamp(oppositeHalf - 28, 240, 380)
        return min(preferred, maxInViewport)
    }
    let preferred = clamp(viewportWidth - gutterWidth - 44, 260, 400)
    return min(preferred, maxInViewport)
}

/// Computes non-overlapping default positions, dragged overrides, and anchor connector curves for floating comment
/// windows over a diff viewport.
public func layoutFloatingWindows(
    inputs: [FloatingWindowInput],
    viewportWidth: Double,
    mode: ViewMode,
    splitX: Double,
    gutterWidth: Double
) -> [FloatingWindowPlacement] {
    guard !inputs.isEmpty, viewportWidth > 0 else { return [] }

    let rightMargin = 20.0
    let dividerGap = 14.0
    let topMargin = 8.0
    let fileTop = 12.0
    let headerCenterOffset = 13.0
    let verticalGap = 12.0

    func defaultRectX(width: Double, side: DiffSide, isFileLevel: Bool) -> Double {
        let maxX = max(8, viewportWidth - width - 8)
        if mode == .split && !isFileLevel {
            if side == .right {
                // Add-side comments auto-place just left of the split divider on the remove side.
                return clamp(splitX - width - dividerGap, 8, maxX)
            } else {
                // Remove-side comments auto-place just right of the split divider on the add side.
                return clamp(splitX + dividerGap, 8, maxX)
            }
        }
        return clamp(viewportWidth - width - rightMargin, 8, maxX)
    }

    // In split view, add-side windows (on the left half) and remove-side windows (on the right half)
    // stay in independent lanes whenever their default boxes do not overlap horizontally.
    let splitLanesSeparate: Bool = {
        guard mode == .split else { return false }
        let addSideW = floatingCardWidth(
            viewportWidth: viewportWidth, mode: .split, side: .right, splitX: splitX, gutterWidth: gutterWidth)
        let delSideW = floatingCardWidth(
            viewportWidth: viewportWidth, mode: .split, side: .left, splitX: splitX, gutterWidth: gutterWidth)
        let addSideX = defaultRectX(width: addSideW, side: .right, isFileLevel: false)
        let delSideX = defaultRectX(width: delSideW, side: .left, isFileLevel: false)
        return addSideX + addSideW + 8 <= delSideX
    }()

    // Sort by anchor position for clean top-to-bottom stacking, preserving original index for ties.
    let indexed = inputs.enumerated().sorted { lhs, rhs in
        let la = lhs.element.anchorY ?? -1
        let ra = rhs.element.anchorY ?? -1
        if la != ra { return la < ra }
        return lhs.offset < rhs.offset
    }

    var laneBottom: [DiffSide: Double] = [:]
    var sharedBottom = -Double.infinity
    var results = [FloatingWindowPlacement?](repeating: nil, count: inputs.count)

    for (originalIndex, input) in indexed {
        let isFileLevel = input.anchorY == nil
        let width = floatingCardWidth(
            viewportWidth: viewportWidth, mode: isFileLevel ? .unified : mode, side: input.side, splitX: splitX,
            gutterWidth: gutterWidth)
        let defX = defaultRectX(width: width, side: input.side, isFileLevel: isFileLevel)
        let naturalY = input.anchorY.map { max(topMargin, $0 - headerCenterOffset) } ?? fileTop

        let defY: Double
        if input.dragOffset != nil {
            // Manually dragged windows keep their natural anchor as their snap-back target without shifting auto cards.
            defY = naturalY
        } else if splitLanesSeparate && !isFileLevel {
            let prev = laneBottom[input.side] ?? -Double.infinity
            defY = max(naturalY, prev + verticalGap)
            laneBottom[input.side] = defY + input.height
        } else {
            defY = max(naturalY, sharedBottom + verticalGap)
            sharedBottom = defY + input.height
            if splitLanesSeparate {
                laneBottom[.left] = max(laneBottom[.left] ?? -Double.infinity, sharedBottom)
                laneBottom[.right] = max(laneBottom[.right] ?? -Double.infinity, sharedBottom)
            }
        }

        let x: Double
        let y: Double
        let isDragged: Bool
        if let drag = input.dragOffset {
            let maxX = max(8, viewportWidth - width - 8)
            x = clamp(defX + drag.x, 8, maxX)
            y = max(topMargin, defY + drag.y)
            isDragged = abs(drag.x) > 0.5 || abs(drag.y) > 0.5
        } else {
            x = defX
            y = defY
            isDragged = false
        }

        let connector: FloatingConnector? = input.anchorY.map { anchorY in
            let headerY = y + headerCenterOffset
            if mode == .split {
                if input.side == .right && x + width <= splitX + 4 {
                    // Add-side window positioned on the remove side: connect right edge across divider to add side.
                    let target = FloatingPoint(x: x + width, y: headerY)
                    let anchor = FloatingPoint(x: splitX + 2, y: anchorY)
                    let midX = (anchor.x + target.x) / 2
                    return FloatingConnector(
                        anchor: anchor, target: target,
                        control1: FloatingPoint(x: midX, y: anchor.y),
                        control2: FloatingPoint(x: midX, y: target.y))
                }
                if input.side == .left && x >= splitX - 4 {
                    // Remove-side window positioned on the add side: connect left edge across divider to remove side.
                    let target = FloatingPoint(x: x, y: headerY)
                    let anchor = FloatingPoint(x: splitX - 2, y: anchorY)
                    let midX = (anchor.x + target.x) / 2
                    return FloatingConnector(
                        anchor: anchor, target: target,
                        control1: FloatingPoint(x: midX, y: anchor.y),
                        control2: FloatingPoint(x: midX, y: target.y))
                }
            }
            let codeMinX = (mode == .split && input.side == .right) ? splitX + gutterWidth : gutterWidth
            let codeMaxX = (mode == .split && input.side == .left) ? splitX : viewportWidth
            if x >= codeMinX + 20 {
                let target = FloatingPoint(x: x, y: headerY)
                let dy = abs(headerY - anchorY)
                let lead = dy < 4 ? 22.0 : min(44.0, max(24.0, dy * 0.25))
                let anchor = FloatingPoint(x: max(codeMinX + 4, target.x - lead), y: anchorY)
                let midX = (anchor.x + target.x) / 2
                return FloatingConnector(
                    anchor: anchor, target: target,
                    control1: FloatingPoint(x: midX, y: anchor.y),
                    control2: FloatingPoint(x: midX, y: target.y))
            } else if x + width <= codeMaxX - 20 {
                let target = FloatingPoint(x: x + width, y: headerY)
                let anchor = FloatingPoint(x: min(codeMaxX - 8, target.x + 28), y: anchorY)
                let midX = (anchor.x + target.x) / 2
                return FloatingConnector(
                    anchor: anchor, target: target,
                    control1: FloatingPoint(x: midX, y: anchor.y),
                    control2: FloatingPoint(x: midX, y: target.y))
            } else {
                let anchorX = clamp(x + 24, codeMinX + 4, codeMaxX - 8)
                let targetY: Double
                if anchorY < y {
                    targetY = y
                } else if anchorY > y + input.height {
                    targetY = y + input.height
                } else {
                    targetY = anchorY
                }
                let anchor = FloatingPoint(x: anchorX, y: anchorY)
                let target = FloatingPoint(x: anchorX, y: targetY)
                let midY = (anchor.y + target.y) / 2
                return FloatingConnector(
                    anchor: anchor, target: target,
                    control1: FloatingPoint(x: anchorX, y: midY),
                    control2: FloatingPoint(x: anchorX, y: midY))
            }
        }

        results[originalIndex] = FloatingWindowPlacement(
            id: input.id, x: x, y: y, width: width, height: input.height,
            defaultX: defX, defaultY: defY, isDragged: isDragged, connector: connector)
    }

    return results.compactMap { $0 }
}
