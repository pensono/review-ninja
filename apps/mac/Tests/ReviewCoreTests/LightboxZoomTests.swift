import CoreGraphics
import Testing
@testable import ReviewCore

@Suite("LightboxZoom")
struct LightboxZoomTests {
    private let viewport = CGSize(width: 1400, height: 900)

    @Test("Invariant: zooming in keeps the exact image point under the cursor frozen anywhere in the viewport")
    func zoomInKeepsAnchorPixelFrozen() {
        // Test arbitrary anchor points including top-left, bottom-right, and small-image edge positions.
        let anchors = [
            CGPoint(x: 200, y: 150),
            CGPoint(x: 1150, y: 760),
            CGPoint(x: 920, y: 310),
            CGPoint(x: viewport.width / 2, y: viewport.height / 2),
        ]

        for anchor in anchors {
            var zoom: CGFloat = 1
            var pan: CGSize = .zero
            let before = LightboxZoom.imagePoint(at: anchor, zoom: zoom, pan: pan, viewportSize: viewport)

            for target in [CGFloat(1.15), 1.5, 2.0, 3.25, 5.0] {
                let next = LightboxZoom.zoom(from: zoom, to: target, pan: pan, anchor: anchor, viewportSize: viewport)
                zoom = next.zoom
                pan = next.pan
                let after = LightboxZoom.imagePoint(at: anchor, zoom: zoom, pan: pan, viewportSize: viewport)
                #expect(abs(after.x - before.x) < 0.0001)
                #expect(abs(after.y - before.y) < 0.0001)
            }
        }
    }

    @Test("Invariant holds across many incremental pinch ticks and moving cursor between pinches")
    func incrementalPinchesPreserveAnchorWithoutDrift() {
        var zoom: CGFloat = 1
        var pan: CGSize = .zero

        // First pinch at bottom-right detail from 1x -> 2.5x across 20 small ticks.
        let firstAnchor = CGPoint(x: 1080, y: 690)
        let firstPixel = LightboxZoom.imagePoint(at: firstAnchor, zoom: zoom, pan: pan, viewportSize: viewport)
        let tick1 = pow(2.5, 1.0 / 20.0)
        for _ in 0..<20 {
            let next = LightboxZoom.zoom(from: zoom, to: zoom * tick1, pan: pan, anchor: firstAnchor, viewportSize: viewport)
            zoom = next.zoom
            pan = next.pan
            let current = LightboxZoom.imagePoint(at: firstAnchor, zoom: zoom, pan: pan, viewportSize: viewport)
            #expect(abs(current.x - firstPixel.x) < 0.0001)
            #expect(abs(current.y - firstPixel.y) < 0.0001)
        }

        // Move mouse to top-left detail and pinch from 2.5x -> 4.5x across 15 ticks.
        let secondAnchor = CGPoint(x: 340, y: 210)
        let secondPixel = LightboxZoom.imagePoint(at: secondAnchor, zoom: zoom, pan: pan, viewportSize: viewport)
        let tick2 = pow(4.5 / 2.5, 1.0 / 15.0)
        for _ in 0..<15 {
            let next = LightboxZoom.zoom(from: zoom, to: zoom * tick2, pan: pan, anchor: secondAnchor, viewportSize: viewport)
            zoom = next.zoom
            pan = next.pan
            let current = LightboxZoom.imagePoint(at: secondAnchor, zoom: zoom, pan: pan, viewportSize: viewport)
            #expect(abs(current.x - secondPixel.x) < 0.0001)
            #expect(abs(current.y - secondPixel.y) < 0.0001)
        }
    }

    @Test("Zooming in and back out at the same cursor point returns cleanly to origin")
    func zoomInThenOutReturnsToOrigin() {
        let anchor = CGPoint(x: 1050, y: 640)
        let zoomedIn = LightboxZoom.zoom(from: 1, to: 3, pan: .zero, anchor: anchor, viewportSize: viewport)
        let zoomedOut = LightboxZoom.zoom(from: zoomedIn.zoom, to: 1, pan: zoomedIn.pan, anchor: anchor, viewportSize: viewport)
        #expect(zoomedOut.zoom == 1)
        #expect(zoomedOut.pan == .zero)
    }

    @Test("Zooming back out to fit recenters even if cursor moved")
    func zoomOutToFitRecenters() {
        let zoomedIn = LightboxZoom.zoom(from: 1, to: 2.5, pan: .zero, anchor: CGPoint(x: 1100, y: 700), viewportSize: viewport)
        let zoomedOut = LightboxZoom.zoom(from: zoomedIn.zoom, to: 1, pan: zoomedIn.pan, anchor: CGPoint(x: 150, y: 120), viewportSize: viewport)
        #expect(zoomedOut.zoom == 1)
        #expect(zoomedOut.pan == .zero)
    }

    @Test("Center zoom scales existing pan so the center of the viewport stays fixed")
    func centerZoomPreservesViewportCenter() {
        let center = CGPoint(x: viewport.width / 2, y: viewport.height / 2)
        let result = LightboxZoom.zoom(
            from: 2,
            to: 4,
            pan: CGSize(width: -200, height: 100),
            anchor: center,
            viewportSize: viewport
        )

        #expect(result.zoom == 4)
        #expect(abs(result.pan.width - (-400)) < 0.001)
        #expect(abs(result.pan.height - 200) < 0.001)
    }

    @Test("Drag pan keeps at least a visible strip of the image inside the viewport")
    func dragPanKeepsImageReachable() {
        let fit = CGSize(width: 600, height: 400)
        let clamped = LightboxZoom.clampDragPan(
            CGSize(width: 5000, height: -5000),
            zoom: 2,
            fitSize: fit,
            viewportSize: viewport
        )
        // display = 1200x800, viewport = 1400x900, keepVisible = 80 -> limits = (1220, 770)
        #expect(clamped.width == 1220)
        #expect(clamped.height == -770)
    }

    @Test("Zoom is clamped to minZoom and maxZoom")
    func zoomClamping() {
        #expect(LightboxZoom.clampZoom(0.1) == LightboxZoom.minZoom)
        #expect(LightboxZoom.clampZoom(20) == LightboxZoom.maxZoom)
    }

    @Test("Stepped zoom moves in clean 25% increments and snaps cleanly from pinch zoom levels")
    func steppedZoomUsesClean25PercentSteps() {
        #expect(LightboxZoom.steppedZoom(from: 1.0, direction: 1) == 1.25)
        #expect(LightboxZoom.steppedZoom(from: 1.25, direction: 1) == 1.50)
        #expect(LightboxZoom.steppedZoom(from: 1.50, direction: 1) == 1.75)
        #expect(LightboxZoom.steppedZoom(from: 1.75, direction: 1) == 2.00)
        #expect(LightboxZoom.steppedZoom(from: 1.25, direction: -1) == 1.00)
        #expect(LightboxZoom.steppedZoom(from: 1.00, direction: -1) == 0.75)
        #expect(LightboxZoom.steppedZoom(from: 0.75, direction: -1) == 0.50)
        #expect(LightboxZoom.steppedZoom(from: 0.50, direction: -1) == 0.50)
        #expect(LightboxZoom.steppedZoom(from: 5.00, direction: 1) == 5.00)
        // Snapping from an intermediate pinch level
        #expect(LightboxZoom.steppedZoom(from: 1.37, direction: 1) == 1.50)
        #expect(LightboxZoom.steppedZoom(from: 1.37, direction: -1) == 1.25)
        // Doesn't get stuck on tiny floating-point drift just above a step
        #expect(LightboxZoom.steppedZoom(from: 1.251, direction: -1) == 1.00)
        #expect(LightboxZoom.steppedZoom(from: 1.249, direction: 1) == 1.50)
    }
}
