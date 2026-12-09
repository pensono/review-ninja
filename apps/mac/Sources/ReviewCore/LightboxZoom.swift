import CoreGraphics

/// Pure viewport math for zooming and panning an image centered inside a fixed lightbox stage.
///
/// `pan` is the offset of the image's center from the viewport's center.
/// `anchor` is a point in top-left-origin viewport coordinates (`0...viewport.width`, `0...viewport.height`).
public enum LightboxZoom {
    public static let minZoom: CGFloat = 0.5
    public static let maxZoom: CGFloat = 5.0
    public static let zoomStep: CGFloat = 0.25

    public static func clampZoom(_ value: CGFloat) -> CGFloat {
        min(max(value, minZoom), maxZoom)
    }

    /// Snaps to the next or previous clean `zoomStep` increment (25% per step: 50%, 75%, 100%, 125%, 150%, ...).
    public static func steppedZoom(from currentZoom: CGFloat, direction: Int, step: CGFloat = zoomStep) -> CGFloat {
        guard step > 0, direction != 0 else { return clampZoom(currentZoom) }
        let epsilon: CGFloat = 0.005
        if direction > 0 {
            let nextIndex = floor((currentZoom + epsilon) / step) + 1
            return clampZoom(nextIndex * step)
        } else {
            let prevIndex = ceil((currentZoom - epsilon) / step) - 1
            return clampZoom(prevIndex * step)
        }
    }

    /// Generous pan bounds for dragging/scrolling so the image can be moved freely while keeping a strip visible.
    public static func clampDragPan(
        _ pan: CGSize,
        zoom: CGFloat,
        fitSize: CGSize,
        viewportSize: CGSize
    ) -> CGSize {
        let displayW = fitSize.width * zoom
        let displayH = fitSize.height * zoom
        let keepVisibleW = min(80, displayW / 2)
        let keepVisibleH = min(80, displayH / 2)
        let limitX = max((displayW + viewportSize.width) / 2 - keepVisibleW, 0)
        let limitY = max((displayH + viewportSize.height) / 2 - keepVisibleH, 0)
        return CGSize(
            width: min(max(pan.width, -limitX), limitX),
            height: min(max(pan.height, -limitY), limitY)
        )
    }

    public static func canPan(zoom: CGFloat, pan: CGSize) -> Bool {
        zoom > 1.01 || abs(pan.width) > 0.5 || abs(pan.height) > 0.5
    }

    /// Maps a viewport point into normalized image-center coordinates (`zoom == 1` units).
    public static func imagePoint(
        at viewportPoint: CGPoint,
        zoom: CGFloat,
        pan: CGSize,
        viewportSize: CGSize
    ) -> CGPoint {
        guard zoom > 0 else { return .zero }
        return CGPoint(
            x: (viewportPoint.x - viewportSize.width / 2 - pan.width) / zoom,
            y: (viewportPoint.y - viewportSize.height / 2 - pan.height) / zoom
        )
    }

    /// Updates `(zoom, pan)` so the part of the image under `anchor` stays strictly frozen at `anchor`
    /// while everything else scales around it.
    ///
    /// Never clamps `pan` when zooming in, so the anchor point stays locked even for small images
    /// or anchors near an edge. When zooming all the way back out to Fit (`<= 1`), recenters to `.zero`.
    public static func zoom(
        from currentZoom: CGFloat,
        to targetZoom: CGFloat,
        pan: CGSize,
        anchor: CGPoint,
        viewportSize: CGSize
    ) -> (zoom: CGFloat, pan: CGSize) {
        let nextZoom = clampZoom(targetZoom)
        guard currentZoom > 0 else { return (nextZoom, pan) }
        if nextZoom <= 1.0, nextZoom < currentZoom {
            return (nextZoom, .zero)
        }
        let ratio = nextZoom / currentZoom
        let anchorX = anchor.x - viewportSize.width / 2
        let anchorY = anchor.y - viewportSize.height / 2
        let nextPan = CGSize(
            width: anchorX * (1 - ratio) + pan.width * ratio,
            height: anchorY * (1 - ratio) + pan.height * ratio
        )
        return (nextZoom, nextPan)
    }
}
