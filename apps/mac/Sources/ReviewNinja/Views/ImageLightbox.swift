import AppKit
import ImageIO
import ReviewCore
import SwiftUI

/// An image or Mermaid diagram opened full-size from Markdown.
struct LightboxImage: Equatable {
    let id = UUID()
    /// Overview image shown immediately while any higher-resolution source or SVG rasterization loads.
    let image: NSImage
    /// Raw downloaded bytes of `image`, when available (used to decode the lossless full-res `CGImage`).
    let data: Data?
    let alt: String
    let url: URL?
    /// Optional linked full-resolution image URL when the Markdown image is a clickable thumbnail (`[![](thumb)](full)`).
    let fullResURL: URL?
    /// Raw SVG bytes for vector images and Mermaid diagrams, used to re-rasterize crisply at lightbox/zoom sizes.
    let svgData: Data?

    static func == (lhs: LightboxImage, rhs: LightboxImage) -> Bool {
        lhs.id == rhs.id
    }

    static func looksLikeImageURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return false }
        let ext = url.pathExtension.lowercased()
        if ["png", "jpg", "jpeg", "webp", "gif", "avif", "bmp", "tif", "tiff", "svg"].contains(ext) {
            return true
        }
        let host = (url.host ?? "").lowercased()
        if host == "private-user-images.githubusercontent.com"
            || host == "user-images.githubusercontent.com"
            || host == "camo.githubusercontent.com"
        {
            return true
        }
        return url.path.contains("/user-attachments/assets/")
    }
}

/// Full-window overlay showing an enlarged Markdown image or Mermaid diagram with zoom, pan, copy, and dismiss.
struct ImageLightboxOverlay: View {
    let item: LightboxImage
    let onDismiss: () -> Void

    @State private var zoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var dragStartPan: CGSize?
    @State private var copied = false
    @State private var eventMonitor: Any?
    @State private var metrics = ViewportMetrics()
    @State private var upgradedImage: NSImage?
    @State private var upgradedData: Data?
    @State private var upgradedSVG: Data?
    @State private var crispSVGImage: NSImage?
    @State private var cachedCGImage: CGImage?

    private static let viewportSpace = "ImageLightboxViewport"
    private static let svgPasteboardType = NSPasteboard.PasteboardType("public.svg-image")

    private var activeImage: NSImage {
        crispSVGImage ?? upgradedImage ?? item.image
    }

    private var activeSVGData: Data? {
        upgradedSVG ?? item.svgData
    }

    private var activeRasterData: Data? {
        if activeSVGData != nil { return nil }
        return upgradedData ?? item.data
    }

    var body: some View {
        GeometryReader { geo in
            let viewport = geo.size
            let backingScale = max(NSScreen.main?.backingScaleFactor ?? 2, 1)
            let cgImage = cachedCGImage
            let fit = fitSize(in: viewport, cgImage: cgImage, backingScale: backingScale)
            let display = CGSize(width: fit.width * zoom, height: fit.height * zoom)
            let targetSVGPixels = Int(min(max((display.width * backingScale / 64).rounded(.up) * 64, 64), 4096))

            ZStack {
                Color.black.opacity(0.72)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { onDismiss() }
            }
            // Keep the stage strictly viewport-sized so zoomed images render centered in the viewport
            // instead of expanding the ZStack and getting top-leading aligned by GeometryReader.
            .frame(width: viewport.width, height: viewport.height)
            .overlay {
                renderedImageView(cgImage: cgImage, backingScale: backingScale)
                    .frame(width: display.width, height: display.height)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(nsColor: .textBackgroundColor))
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .shadow(color: .black.opacity(0.45), radius: 28, y: 12)
                    .contentShape(Rectangle())
                    .gesture(
                        SpatialTapGesture(count: 2, coordinateSpace: .named(Self.viewportSpace))
                            .onEnded { value in
                                toggleDoubleClickZoom(at: value.location, viewport: viewport)
                            }
                            .exclusively(before: TapGesture())
                    )
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.viewportSpace))
                            .onChanged { value in
                                guard LightboxZoom.canPan(zoom: zoom, pan: pan) else { return }
                                let start = dragStartPan ?? pan
                                if dragStartPan == nil { dragStartPan = pan }
                                pan = LightboxZoom.clampDragPan(
                                    CGSize(
                                        width: start.width + value.translation.width,
                                        height: start.height + value.translation.height
                                    ),
                                    zoom: zoom,
                                    fitSize: fit,
                                    viewportSize: viewport
                                )
                            }
                            .onEnded { _ in
                                dragStartPan = nil
                            }
                    )
                    .offset(pan)
            }
            .coordinateSpace(name: Self.viewportSpace)
            .background(LightboxViewportBridge(metrics: metrics, viewport: viewport, fit: fit))
            .overlay(alignment: .topTrailing) {
                controls
                    .padding(16)
            }
            .overlay(alignment: .bottom) {
                if !item.alt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(item.alt)
                        .font(.system(size: 12))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .floatingGlass(cornerRadius: 10, shadowRadius: 10)
                        .frame(maxWidth: min(viewport.width - 64, 620))
                        .padding(.bottom, 16)
                }
            }
            .task(id: item.id) {
                upgradedImage = nil
                upgradedData = nil
                upgradedSVG = nil
                crispSVGImage = nil
                cachedCGImage = decodeCGImage(image: item.image, rasterData: item.svgData == nil ? item.data : nil)
                guard let fullResURL = item.fullResURL else { return }
                if case .loaded(let loaded) = await MarkdownImageLoader.shared.load(url: fullResURL),
                   !Task.isCancelled
                {
                    upgradedImage = loaded.image
                    upgradedData = loaded.data
                    upgradedSVG = loaded.isSVG ? loaded.data : nil
                    cachedCGImage = decodeCGImage(image: loaded.image, rasterData: loaded.isSVG ? nil : loaded.data)
                }
            }
            .task(id: "\(item.id)-\(activeSVGData?.count ?? 0)-\(targetSVGPixels)") {
                guard let svg = activeSVGData else { return }
                let existingPixels = activeImage.representations.map(\.pixelsWide).max() ?? 0
                guard existingPixels < targetSVGPixels else { return }
                if let rendered = await MarkdownImageLoader.shared.rasterizeSVG(
                    svg, targetPixelWidth: CGFloat(targetSVGPixels)
                ), !Task.isCancelled {
                    crispSVGImage = rendered
                    cachedCGImage = decodeCGImage(image: rendered, rasterData: nil)
                }
            }
        }
        .onAppear { installEventMonitor() }
        .onDisappear { removeEventMonitor() }
        .onChange(of: item.id) { _, _ in
            zoom = 1
            pan = .zero
            dragStartPan = nil
            copied = false
        }
    }

    @ViewBuilder
    private func renderedImageView(cgImage: CGImage?, backingScale: CGFloat) -> some View {
        if let cgImage {
            Image(decorative: cgImage, scale: backingScale)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
        } else {
            Image(nsImage: activeImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
        }
    }

    private var controls: some View {
        HStack(spacing: 4) {
            Button {
                stepZoomAtViewportCenter(direction: -1)
            } label: {
                Image(systemName: "minus.magnifyingglass")
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.borderless)
            .disabled(zoom <= LightboxZoom.minZoom + 0.01)
            .help("Zoom Out (-)")

            Button {
                withAnimation(.easeOut(duration: 0.14)) {
                    zoom = 1
                    pan = .zero
                }
            } label: {
                Text(abs(zoom - 1) < 0.01 ? "Fit" : "\(Int((zoom * 100).rounded()))%")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .frame(minWidth: 38, minHeight: 24)
            }
            .buttonStyle(.borderless)
            .help("Reset Zoom (0)")

            Button {
                stepZoomAtViewportCenter(direction: 1)
            } label: {
                Image(systemName: "plus.magnifyingglass")
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.borderless)
            .disabled(zoom >= LightboxZoom.maxZoom - 0.01)
            .help("Zoom In (+)")

            Divider().frame(height: 14).padding(.horizontal, 2)

            Button {
                copyImage()
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.borderless)
            .help("Copy Image")

            if let url = item.url {
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Image(systemName: "arrow.up.right.square")
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.borderless)
                .help("Open Image in Browser")
            }

            Divider().frame(height: 14).padding(.horizontal, 2)

            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.borderless)
            .help("Close (Esc)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .floatingGlass(cornerRadius: 10, shadowRadius: 14)
    }

    private func decodeCGImage(image: NSImage, rasterData: Data?) -> CGImage? {
        if let rasterData,
           let source = CGImageSourceCreateWithData(rasterData as CFData, nil),
           let full = CGImageSourceCreateImageAtIndex(source, 0, nil)
        {
            return full
        }
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    private func fitSize(in viewport: CGSize, cgImage: CGImage?, backingScale: CGFloat) -> CGSize {
        let maxW = max(viewport.width - 88, 120)
        let maxH = max(viewport.height - 120, 120)

        if activeSVGData != nil {
            let natural = naturalPointSize(cgImage: cgImage, backingScale: backingScale)
            guard natural.width > 0, natural.height > 0 else { return CGSize(width: maxW, height: maxH) }
            let scale = max(min(maxW / natural.width, maxH / natural.height), 0.05)
            return CGSize(width: floor(natural.width * scale), height: floor(natural.height * scale))
        }

        // For raster images, base Fit size on native pixels (never stretching past 1:1 native pixels on open).
        let nativeSize: CGSize =
            if let cgImage, cgImage.width > 0, cgImage.height > 0 {
                CGSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height))
            } else {
                naturalPointSize(cgImage: nil, backingScale: backingScale)
            }
        guard nativeSize.width > 0, nativeSize.height > 0 else { return CGSize(width: maxW, height: maxH) }
        let fitScale = min(maxW / nativeSize.width, maxH / nativeSize.height)
        let scale = max(min(fitScale, 1.0), 0.05)
        return CGSize(width: floor(nativeSize.width * scale), height: floor(nativeSize.height * scale))
    }

    private func naturalPointSize(cgImage: CGImage?, backingScale: CGFloat) -> CGSize {
        let size = activeImage.size
        if size.width > 0, size.height > 0 { return size }
        if let cgImage, cgImage.width > 0, cgImage.height > 0 {
            return CGSize(width: CGFloat(cgImage.width) / backingScale, height: CGFloat(cgImage.height) / backingScale)
        }
        return CGSize(width: 600, height: 400)
    }

    private func applyZoom(
        to targetZoom: CGFloat,
        anchor: CGPoint,
        viewport: CGSize,
        animated: Bool
    ) {
        let next = LightboxZoom.zoom(
            from: zoom,
            to: targetZoom,
            pan: pan,
            anchor: anchor,
            viewportSize: viewport
        )
        if animated {
            withAnimation(.easeOut(duration: 0.14)) {
                zoom = next.zoom
                pan = next.pan
            }
        } else {
            zoom = next.zoom
            pan = next.pan
        }
    }

    private func stepZoomAtViewportCenter(direction: Int) {
        let viewport = metrics.viewport
        let center = CGPoint(x: viewport.width / 2, y: viewport.height / 2)
        let target = LightboxZoom.steppedZoom(from: zoom, direction: direction)
        applyZoom(to: target, anchor: center, viewport: viewport, animated: true)
    }

    private func stepZoomAtCursorOrCenter(direction: Int) {
        let viewport = metrics.viewport
        let anchor = metrics.cursorInStage() ?? CGPoint(x: viewport.width / 2, y: viewport.height / 2)
        let target = LightboxZoom.steppedZoom(from: zoom, direction: direction)
        applyZoom(to: target, anchor: anchor, viewport: viewport, animated: true)
    }

    private func toggleDoubleClickZoom(at location: CGPoint, viewport: CGSize) {
        if zoom > 1.05 {
            withAnimation(.easeOut(duration: 0.16)) {
                zoom = 1
                pan = .zero
            }
        } else {
            applyZoom(to: 2, anchor: location, viewport: viewport, animated: true)
        }
    }

    private func copyImage() {
        let pboard = NSPasteboard.general
        pboard.clearContents()
        let pbItem = NSPasteboardItem()
        if let svg = activeSVGData {
            pbItem.setData(svg, forType: Self.svgPasteboardType)
        }
        if let tiff = activeImage.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:])
        {
            pbItem.setData(png, forType: .png)
        }
        if let tiff = activeImage.tiffRepresentation {
            pbItem.setData(tiff, forType: .tiff)
        }
        pboard.writeObjects([pbItem])
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }

    private func installEventMonitor() {
        removeEventMonitor()
        eventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .magnify, .smartMagnify, .scrollWheel]
        ) { event in
            switch event.type {
            case .keyDown:
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                guard flags.isEmpty || flags == [.shift] || flags == [.command] else { return event }
                if event.keyCode == 53 { // Escape
                    onDismiss()
                    return nil
                }
                switch event.charactersIgnoringModifiers {
                case "+", "=":
                    stepZoomAtCursorOrCenter(direction: 1)
                    return nil
                case "-", "_":
                    stepZoomAtCursorOrCenter(direction: -1)
                    return nil
                case "0":
                    withAnimation(.easeOut(duration: 0.14)) {
                        zoom = 1
                        pan = .zero
                    }
                    return nil
                default:
                    return event
                }

            case .magnify:
                guard let location = metrics.cursorLocation(for: event) else { return event }
                let delta = event.magnification
                if delta != 0 {
                    applyZoom(
                        to: zoom * exp(delta),
                        anchor: location,
                        viewport: metrics.viewport,
                        animated: false
                    )
                }
                return nil

            case .smartMagnify:
                guard let location = metrics.cursorLocation(for: event) else { return event }
                toggleDoubleClickZoom(at: location, viewport: metrics.viewport)
                return nil

            case .scrollWheel:
                guard let location = metrics.cursorLocation(for: event) else { return event }
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if flags.contains(.command) || flags.contains(.control) {
                    let delta = event.scrollingDeltaY
                    if delta != 0 {
                        let sensitivity: CGFloat = event.hasPreciseScrollingDeltas ? 0.01 : 0.12
                        applyZoom(
                            to: zoom * exp(delta * sensitivity),
                            anchor: location,
                            viewport: metrics.viewport,
                            animated: false
                        )
                    }
                    return nil
                }
                if LightboxZoom.canPan(zoom: zoom, pan: pan) {
                    let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 16
                    pan = LightboxZoom.clampDragPan(
                        CGSize(
                            width: pan.width + event.scrollingDeltaX * scale,
                            height: pan.height + event.scrollingDeltaY * scale
                        ),
                        zoom: zoom,
                        fitSize: metrics.fit,
                        viewportSize: metrics.viewport
                    )
                }
                return nil

            default:
                return event
            }
        }
    }

    private func removeEventMonitor() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }
}

/// Holds the current viewport geometry and its backing `NSView` so AppKit gesture and keyboard events
/// convert the live mouse position into exact top-left-origin viewport coordinates.
@MainActor
private final class ViewportMetrics {
    weak var view: NSView?
    var viewport: CGSize = .zero
    var fit: CGSize = .zero

    func cursorLocation(for event: NSEvent) -> CGPoint? {
        guard let view, let window = view.window else { return nil }
        if let eventWindow = event.window, eventWindow !== window { return nil }
        let windowPoint = window.mouseLocationOutsideOfEventStream
        return view.convert(windowPoint, from: nil)
    }

    /// Returns the live cursor position if it lies within the lightbox stage (excluding the top-right controls bar).
    func cursorInStage() -> CGPoint? {
        guard let view, let window = view.window else { return nil }
        let pt = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard view.bounds.contains(pt) else { return nil }
        let inControlsArea = pt.x >= view.bounds.maxX - 280 && pt.y <= 64
        return inControlsArea ? nil : pt
    }
}

private struct LightboxViewportBridge: NSViewRepresentable {
    let metrics: ViewportMetrics
    let viewport: CGSize
    let fit: CGSize

    func makeNSView(context: Context) -> FlippedPassthroughView {
        let view = FlippedPassthroughView()
        metrics.view = view
        metrics.viewport = viewport
        metrics.fit = fit
        return view
    }

    func updateNSView(_ nsView: FlippedPassthroughView, context: Context) {
        metrics.view = nsView
        metrics.viewport = viewport
        metrics.fit = fit
    }
}

private final class FlippedPassthroughView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
