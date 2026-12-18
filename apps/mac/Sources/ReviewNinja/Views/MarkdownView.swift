import AppKit
import ReviewCore
import SwiftUI

private struct OpenPullKey: EnvironmentKey {
    static let defaultValue: ((PullRef) -> Void)? = nil
}

private struct OpenImageKey: EnvironmentKey {
    static let defaultValue: ((LightboxImage) -> Void)? = nil
}

private struct PullRepoKey: EnvironmentKey {
    static let defaultValue: RepoRef? = nil
}

extension EnvironmentValues {
    /// Opens another pull request within the app when clicking a PR reference or link.
    var openPull: ((PullRef) -> Void)? {
        get { self[OpenPullKey.self] }
        set { self[OpenPullKey.self] = newValue }
    }
    /// Opens an image or Mermaid diagram larger in the lightbox overlay.
    var openImage: ((LightboxImage) -> Void)? {
        get { self[OpenImageKey.self] }
        set { self[OpenImageKey.self] = newValue }
    }
    /// The repository of the pull request currently shown, used to resolve bare `#123` references.
    var pullRepo: RepoRef? {
        get { self[PullRepoKey.self] }
        set { self[PullRepoKey.self] = newValue }
    }
}

/// Markdown rendered in read-only text views (keeping continuous text selection across prose, tables,
/// and Mermaid diagrams) with native collapsible disclosures for `<details><summary>` blocks.
struct MarkdownView: View {
    let source: String
    /// The size of body text; headings and code are sized from it.
    var size: CGFloat = 13

    var body: some View {
        MarkdownBlocksView(blocks: Markdown.blocks(source), size: size)
    }
}

private enum MarkdownSection: Hashable {
    case text([MarkdownBlock])
    case details(summary: [MarkdownBlock], open: Bool, blocks: [MarkdownBlock])
}

private struct MarkdownBlocksView: View {
    let blocks: [MarkdownBlock]
    let size: CGFloat

    private var sections: [MarkdownSection] {
        var result: [MarkdownSection] = []
        var pending: [MarkdownBlock] = []
        for block in blocks {
            if case .details(let summary, let open, let nested) = block {
                if !pending.isEmpty {
                    result.append(.text(pending))
                    pending.removeAll(keepingCapacity: true)
                }
                result.append(.details(summary: summary, open: open, blocks: nested))
            } else {
                pending.append(block)
            }
        }
        if !pending.isEmpty {
            result.append(.text(pending))
        }
        return result
    }

    var body: some View {
        let items = sections
        if items.count == 1, case .text(let single) = items[0] {
            MarkdownTextSection(blocks: single, size: size)
        } else {
            VStack(alignment: .leading, spacing: size * 0.8) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, section in
                    switch section {
                    case .text(let textBlocks):
                        MarkdownTextSection(blocks: textBlocks, size: size)
                    case .details(let summary, let open, let nested):
                        MarkdownDetailsView(summary: summary, initiallyOpen: open, blocks: nested, size: size)
                    }
                }
            }
        }
    }
}

/// Native collapsible disclosure for HTML `<details><summary>...</summary>...</details>` blocks.
private struct MarkdownDetailsView: View {
    let summary: [MarkdownBlock]
    let blocks: [MarkdownBlock]
    let size: CGFloat

    @State private var isOpen: Bool

    init(summary: [MarkdownBlock], initiallyOpen: Bool, blocks: [MarkdownBlock], size: CGFloat) {
        self.summary = summary
        self.blocks = blocks
        self.size = size
        self._isOpen = State(initialValue: initiallyOpen)
    }

    private var summaryHeadingLevel: Int? {
        if case .heading(let level, _) = summary.first { return level }
        return nil
    }

    private var summaryFontSize: CGFloat {
        switch summaryHeadingLevel {
        case 1: (size * 1.5).rounded()
        case 2: (size * 1.28).rounded()
        case 3: (size * 1.12).rounded()
        default: size
        }
    }

    private var summaryAttributed: AttributedString {
        let headingLevel = summaryHeadingLevel
        let fontSize = summaryFontSize
        let baseWeight: Font.Weight = headingLevel != nil ? .semibold : .medium
        let raw: AttributedString = {
            switch summary.first {
            case .heading(_, let text), .paragraph(let text):
                return text
            default:
                return AttributedString("Details")
            }
        }()

        var out = AttributedString()
        for run in raw.runs {
            let slice = raw[run.range]
            var piece = AttributedString(String(slice.characters))
            let intent = run.inlinePresentationIntent ?? []
            let weight: Font.Weight = intent.contains(.stronglyEmphasized) ? .bold : baseWeight
            if intent.contains(.code) {
                piece.font = .system(size: (fontSize * 0.88).rounded(), weight: weight, design: .monospaced)
                piece.backgroundColor = Color.primary.opacity(0.07)
            } else {
                var font = Font.system(size: fontSize, weight: weight)
                if intent.contains(.emphasized) { font = font.italic() }
                piece.font = font
            }
            if intent.contains(.strikethrough) {
                piece.strikethroughStyle = .single
            }
            out.append(piece)
        }
        return out.characters.isEmpty ? AttributedString("Details") : out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isOpen.toggle()
                }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: max(size * 0.72, 9), weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .frame(width: 10, alignment: .center)
                    Text(summaryAttributed)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isOpen, !blocks.isEmpty {
                MarkdownBlocksView(blocks: blocks, size: size)
                    .padding(.leading, 14)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(Color(nsColor: .separatorColor).opacity(0.65))
                            .frame(width: 2)
                            .padding(.leading, 3)
                    }
            }
        }
    }
}

/// Hosts `MarkdownTextView` with a SwiftUI `layoutRevision` state token so asynchronous height changes
/// (Mermaid diagrams finishing, remote images loading, dark/light switches, or source toggles) reliably
/// trigger SwiftUI `sizeThatFits` and parent `Layout` cache invalidation instead of clipping.
private struct MarkdownTextSection: View {
    let blocks: [MarkdownBlock]
    let size: CGFloat

    @State private var layoutRevision = 0

    var body: some View {
        MarkdownTextRepresentable(
            blocks: blocks,
            size: size,
            revision: layoutRevision,
            onLayoutChange: { layoutRevision &+= 1 }
        )
    }
}

private struct MarkdownTextRepresentable: NSViewRepresentable {
    let blocks: [MarkdownBlock]
    let size: CGFloat
    let revision: Int
    let onLayoutChange: () -> Void

    @Environment(\.openPull) private var openPull
    @Environment(\.openImage) private var openImage
    @Environment(\.pullRepo) private var pullRepo

    func makeNSView(context: Context) -> MarkdownTextView {
        // Tables need TextKit 1.
        let view = MarkdownTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.size = CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        view.linkTextAttributes = [.foregroundColor: NSColor.controlAccentColor, .cursor: NSCursor.pointingHand]
        return view
    }

    func updateNSView(_ view: MarkdownTextView, context: Context) {
        _ = revision
        view.onOpenPull = openPull
        view.onOpenImage = openImage
        view.onLayoutChange = onLayoutChange
        view.show(blocks, size: size, repo: pullRepo)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MarkdownTextView, context: Context) -> CGSize? {
        _ = revision
        return nsView.fittingSize(width: proposal.width)
    }
}

/// A read-only text view that highlights the table row under the pointer and renders
/// Mermaid diagrams inline as SVG text attachments so selection runs seamlessly through them.
final class MarkdownTextView: NSTextView {
    private static let svgPasteboardType = NSPasteboard.PasteboardType("public.svg-image")

    var onOpenPull: ((PullRef) -> Void)?
    var onOpenImage: ((LightboxImage) -> Void)?
    var onLayoutChange: (() -> Void)?

    private var shown: (blocks: [MarkdownBlock], size: CGFloat, repo: RepoRef?)?
    private var renderedWidth: CGFloat?
    private var renderedDark: Bool?
    private var fitsWidth = false
    private var needsRender = false
    private var cachedSizes: [CGFloat: CGSize] = [:]
    private var rows: [MarkdownTableRow] = []
    private var hovered: Int?
    private var hoverArea: NSTrackingArea?
    private var syntaxObserver: NSObjectProtocol?
    private var imageAuthObserver: NSObjectProtocol?
    private weak var hoveredBrokenAttachment: BrokenMarkdownImageAttachment?
    private var sourceOnlyMermaid: Set<String> = []
    /// Tracks async loads already requested for the current `shown.blocks` so concurrent layout passes
    /// or cache evictions can never trigger a `render() -> load -> render()` spin loop.
    private var requestedCodeBlocks: Set<String> = []
    private var requestedMermaidKeys: Set<String> = []
    private var requestedImageURLs: Set<String> = []

    private var isDark: Bool {
        effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    private var currentRenderWidth: CGFloat? {
        if bounds.width > 0 { return normalizeWidth(bounds.width) }
        return renderedWidth
    }

    private func normalizeWidth(_ width: CGFloat?) -> CGFloat? {
        guard let width, width.isFinite else { return nil }
        return (width * 2).rounded() / 2
    }

    func show(_ blocks: [MarkdownBlock], size: CGFloat, repo: RepoRef? = nil) {
        if let shown, shown.blocks == blocks, shown.size == size, shown.repo == repo { return }
        if shown?.blocks != blocks {
            sourceOnlyMermaid.removeAll()
            requestedCodeBlocks.removeAll()
            requestedMermaidKeys.removeAll()
            requestedImageURLs.removeAll()
        }
        shown = (blocks, size, repo)
        cachedSizes.removeAll(keepingCapacity: true)
        needsRender = true
        if bounds.width > 0 {
            render(width: normalizeWidth(bounds.width))
        }
    }

    private func notifyLayoutChanged() {
        cachedSizes.removeAll(keepingCapacity: true)
        invalidateIntrinsicContentSize()
        needsLayout = true
        onLayoutChange?()
    }

    private func render(width: CGFloat?) {
        guard let shown else { return }
        let dark = isDark
        let rendering = MarkdownRendering.render(
            shown.blocks,
            size: shown.size,
            width: width,
            syntax: SyntaxColors.current(dark: dark),
            dark: dark,
            sourceOnlyMermaid: sourceOnlyMermaid,
            repo: shown.repo
        )
        textStorage?.setAttributedString(rendering.text)
        rows = rendering.rows
        hovered = nil
        fitsWidth = rendering.fitsWidth
        renderedWidth = width
        renderedDark = dark
        needsRender = false
        let newCodeBlocks = rendering.uncolored.filter {
            requestedCodeBlocks.insert("\($0.language)\0\($0.code)").inserted
        }
        if !newCodeBlocks.isEmpty { color(newCodeBlocks, of: shown.blocks) }
        let newMermaid = rendering.unrenderedMermaid.filter {
            requestedMermaidKeys.insert("\(dark ? "d" : "l")\0\($0)").inserted
        }
        if !newMermaid.isEmpty {
            renderMermaid(newMermaid, dark: dark, of: shown.blocks)
        }
        let newImages = rendering.unloadedImages.filter {
            requestedImageURLs.insert($0.absoluteString).inserted
        }
        if !newImages.isEmpty {
            loadImages(newImages, of: shown.blocks)
        }
        if syntaxObserver == nil {
            syntaxObserver = NotificationCenter.default.addObserver(
                forName: SyntaxColors.changed, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.needsRender else { return }
                    self.cachedSizes.removeAll(keepingCapacity: true)
                    self.render(width: self.currentRenderWidth)
                }
            }
        }
        if imageAuthObserver == nil {
            imageAuthObserver = NotificationCenter.default.addObserver(
                forName: MarkdownImageLoader.authChanged, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.needsRender else { return }
                    self.requestedImageURLs.removeAll()
                    self.render(width: self.currentRenderWidth)
                    self.notifyLayoutChanged()
                }
            }
        }
    }

    deinit {
        if let syntaxObserver { NotificationCenter.default.removeObserver(syntaxObserver) }
        if let imageAuthObserver { NotificationCenter.default.removeObserver(imageAuthObserver) }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            hideBrokenImageTooltip()
        }
    }

    /// Renders again once the highlighter has looked at the code blocks, unless the text has changed meanwhile.
    private func color(_ codeBlocks: [(code: String, language: String)], of blocks: [MarkdownBlock]) {
        Task { @MainActor [weak self] in
            await SyntaxHighlighter.shared.highlight(blocks: codeBlocks)
            guard let self, self.shown?.blocks == blocks, !self.needsRender else { return }
            self.render(width: self.currentRenderWidth)
        }
    }

    /// Renders again once Mermaid diagrams finish rendering, updating SwiftUI's fitted height.
    private func renderMermaid(_ sources: [String], dark: Bool, of blocks: [MarkdownBlock]) {
        Task { @MainActor [weak self] in
            await MermaidRenderer.shared.render(sources: sources, dark: dark)
            guard let self, self.shown?.blocks == blocks, !self.needsRender else { return }
            self.render(width: self.currentRenderWidth)
            self.notifyLayoutChanged()
        }
    }

    /// Renders again once remote Markdown images finish downloading, updating SwiftUI's fitted height.
    private func loadImages(_ urls: [URL], of blocks: [MarkdownBlock]) {
        Task { @MainActor [weak self] in
            await MarkdownImageLoader.shared.load(urls: urls)
            guard let self, self.shown?.blocks == blocks, !self.needsRender else { return }
            self.render(width: self.currentRenderWidth)
            self.notifyLayoutChanged()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        guard !needsRender, renderedDark != isDark else { return }
        render(width: currentRenderWidth)
        notifyLayoutChanged()
    }

    /// Renders again for a new width when the text was fitted to the old one.
    private func fit(_ width: CGFloat?) {
        if fitsWidth, width != renderedWidth { render(width: width) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard newSize.width > 0 else { return }
        let width = normalizeWidth(newSize.width)
        if needsRender {
            render(width: width)
        } else {
            fit(width)
        }
    }

    /// The size the text takes up at `width`, or at its own width when there isn't one.
    func fittingSize(width: CGFloat?) -> CGSize {
        guard let layoutManager, let textContainer else { return .zero }
        let given = normalizeWidth(width)
        let key = given ?? -1
        if !needsRender, let cached = cachedSizes[key] { return cached }

        let previous = textContainer.size
        let previousRenderedWidth = renderedWidth
        let target = CGSize(width: given ?? 600, height: .greatestFiniteMagnitude)
        if textContainer.size != target { textContainer.size = target }
        // After sizing the container: text set while it's another size keeps that size's table layout.
        if needsRender {
            render(width: given)
        } else {
            fit(given)
        }
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer)
        // The text ends where the empty line after its closing line break starts.
        let extra = layoutManager.extraLineFragmentRect
        let result = CGSize(width: given ?? ceil(used.width), height: ceil(extra.isEmpty ? used.maxY : extra.minY))

        // Restore live container size and width-fitted layout after SwiftUI probes another width
        // (such as `.unspecified` or `0` inside an `HStack`).
        if let liveWidth = normalizeWidth(bounds.width > 0 ? bounds.width : nil) {
            let liveContainer = CGSize(width: liveWidth, height: .greatestFiniteMagnitude)
            if textContainer.size != liveContainer { textContainer.size = liveContainer }
            if fitsWidth, renderedWidth != liveWidth {
                render(width: liveWidth)
            }
        } else if given == nil, fitsWidth, let previousRenderedWidth {
            if textContainer.size != previous { textContainer.size = previous }
            render(width: previousRenderedWidth)
        } else if previous.width > 0, previous != target {
            textContainer.size = previous
        }

        if cachedSizes.count >= 16 { cachedSizes.removeAll(keepingCapacity: true) }
        cachedSizes[key] = result
        return result
    }

    // MARK: - Copy as SVG image

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let wrote = super.writeSelection(to: pboard, types: types)
        let range = selectedRange()
        guard range.length > 0,
              let selected = attributedSubstring(forProposedRange: range, actualRange: nil)
        else { return wrote }

        var mermaidAttachments: [(range: NSRange, attachment: MermaidAttachment)] = []
        var imageAttachments: [MarkdownImageAttachment] = []
        selected.enumerateAttribute(.attachment, in: NSRange(location: 0, length: selected.length)) { value, attrRange, _ in
            if let attachment = value as? MermaidAttachment {
                mermaidAttachments.append((attrRange, attachment))
            } else if let attachment = value as? MarkdownImageAttachment {
                imageAttachments.append(attachment)
            }
        }

        // Check whether the selection contains only a single image or Mermaid diagram (plus optional whitespace).
        let strippedText = selected.string
            .replacingOccurrences(of: "\u{FFFC}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if mermaidAttachments.count == 1, imageAttachments.isEmpty, strippedText.isEmpty {
            writeMermaidImage(mermaidAttachments[0].attachment.diagram, to: pboard, replace: false)
            return true
        }

        if imageAttachments.count == 1, mermaidAttachments.isEmpty, strippedText.isEmpty {
            writeMarkdownImage(imageAttachments[0], to: pboard, replace: false)
            return true
        }

        guard !mermaidAttachments.isEmpty else { return wrote }

        if let htmlData = htmlWithSvgImages(from: selected, attachments: mermaidAttachments) {
            pboard.addTypes([.html], owner: nil)
            pboard.setData(htmlData, forType: .html)
        }
        return wrote
    }

    private func writeMarkdownImage(_ attachment: MarkdownImageAttachment, to pboard: NSPasteboard, replace: Bool) {
        var types: [NSPasteboard.PasteboardType] = []
        if attachment.loaded.isSVG { types.append(Self.svgPasteboardType) }
        let pngData = pngRepresentation(of: attachment.loaded.image)
        if pngData != nil { types.append(.png) }
        let tiffData = attachment.loaded.image.tiffRepresentation
        if tiffData != nil { types.append(.tiff) }
        guard !types.isEmpty else { return }

        if replace {
            pboard.declareTypes(types, owner: nil)
        } else {
            pboard.addTypes(types, owner: nil)
        }
        if attachment.loaded.isSVG { pboard.setData(attachment.loaded.data, forType: Self.svgPasteboardType) }
        if let pngData { pboard.setData(pngData, forType: .png) }
        if let tiffData { pboard.setData(tiffData, forType: .tiff) }
    }

    private func writeMermaidImage(_ diagram: RenderedMermaid, to pboard: NSPasteboard, replace: Bool) {
        var extraTypes: [NSPasteboard.PasteboardType] = [Self.svgPasteboardType, .html]
        let pngData = pngRepresentation(of: diagram.image)
        if pngData != nil { extraTypes.append(.png) }
        let tiffData = diagram.image.tiffRepresentation
        if tiffData != nil { extraTypes.append(.tiff) }

        if replace {
            pboard.declareTypes(extraTypes, owner: nil)
        } else {
            pboard.addTypes(extraTypes, owner: nil)
        }
        pboard.setData(diagram.svg, forType: Self.svgPasteboardType)
        let imgTag = htmlImgTag(for: diagram)
        pboard.setString(imgTag, forType: .html)
        if let pngData { pboard.setData(pngData, forType: .png) }
        if let tiffData { pboard.setData(tiffData, forType: .tiff) }
    }

    private func htmlImgTag(for diagram: RenderedMermaid) -> String {
        let w = Int(ceil(diagram.image.size.width))
        let h = Int(ceil(diagram.image.size.height))
        return "<img src=\"\(diagram.dataURL)\" width=\"\(w)\" height=\"\(h)\" alt=\"Mermaid diagram\">"
    }

    private func htmlWithSvgImages(
        from attributed: NSAttributedString,
        attachments: [(range: NSRange, attachment: MermaidAttachment)]
    ) -> Data? {
        let mutable = NSMutableAttributedString(attributedString: attributed)
        var replacements: [(token: String, imgTag: String)] = []
        for (index, item) in attachments.enumerated().reversed() {
            let token = "__RN_MERMAID_SVG_\(index)__"
            mutable.replaceCharacters(in: item.range, with: token)
            replacements.append((token, htmlImgTag(for: item.attachment.diagram)))
        }
        guard let raw = try? mutable.data(
            from: NSRange(location: 0, length: mutable.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.html]
        ),
            var html = String(data: raw, encoding: .utf8)
        else { return nil }

        for (token, imgTag) in replacements {
            html = html.replacingOccurrences(of: token, with: imgTag)
        }
        return Data(html.utf8)
    }

    private func pngRepresentation(of image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff)
        else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    override func clicked(onLink link: Any, at charIndex: Int) {
        let modifiers = NSApp.currentEvent?.modifierFlags.intersection([.command, .option, .control, .shift]) ?? []
        if modifiers.isEmpty,
           let onOpenImage,
           let textStorage,
           charIndex >= 0, charIndex < textStorage.length,
           let imageAttachment = textStorage.attribute(.attachment, at: charIndex, effectiveRange: nil)
               as? MarkdownImageAttachment,
           isSelfImageLink(imageAttachment),
           let item = lightboxItem(for: imageAttachment)
        {
            onOpenImage(item)
            return
        }
        let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
        if let url, let ref = PullRef(pullURL: url), let onOpenPull {
            onOpenPull(ref)
            return
        }
        super.clicked(onLink: link, at: charIndex)
    }

    // MARK: - Single-click to enlarge images and Mermaid diagrams

    private func isSelfImageLink(_ imageAttachment: MarkdownImageAttachment) -> Bool {
        guard let link = imageAttachment.linkURL else { return false }
        let resolved = MarkdownImageMap.shared.resolvedURL(for: imageAttachment.url)
        return link.absoluteString == imageAttachment.url.absoluteString
            || link.absoluteString == resolved.absoluteString
            || LightboxImage.looksLikeImageURL(link)
    }

    private func isClickableLightboxAttachment(_ attachment: NSTextAttachment) -> Bool {
        if attachment is MermaidAttachment { return true }
        if let imageAttachment = attachment as? MarkdownImageAttachment {
            return imageAttachment.linkURL == nil || isSelfImageLink(imageAttachment)
        }
        return false
    }

    private func attachment(at windowPoint: NSPoint) -> NSTextAttachment? {
        guard let textStorage, let layoutManager, let textContainer else { return nil }
        let point = convert(windowPoint, from: nil)
        let containerPoint = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        var fraction: CGFloat = 0
        let glyphIndex = layoutManager.glyphIndex(
            for: containerPoint, in: textContainer, fractionOfDistanceThroughGlyph: &fraction)
        guard glyphIndex < layoutManager.numberOfGlyphs else { return nil }
        let glyphRect = layoutManager.boundingRect(
            forGlyphRange: NSRange(location: glyphIndex, length: 1), in: textContainer)
        guard glyphRect.contains(containerPoint) else { return nil }
        let charIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        guard charIndex < textStorage.length else { return nil }
        return textStorage.attribute(.attachment, at: charIndex, effectiveRange: nil) as? NSTextAttachment
    }

    private func lightboxItem(for attachment: NSTextAttachment) -> LightboxImage? {
        if let imageAttachment = attachment as? MarkdownImageAttachment {
            let resolvedImageURL = MarkdownImageMap.shared.resolvedURL(for: imageAttachment.url)
            let fullResURL: URL? =
                if let link = imageAttachment.linkURL,
                   LightboxImage.looksLikeImageURL(link),
                   link.absoluteString != imageAttachment.url.absoluteString,
                   link.absoluteString != resolvedImageURL.absoluteString
                {
                    link
                } else {
                    nil
                }
            return LightboxImage(
                image: imageAttachment.loaded.image,
                data: imageAttachment.loaded.data,
                alt: imageAttachment.alt,
                url: fullResURL ?? resolvedImageURL,
                fullResURL: fullResURL,
                svgData: imageAttachment.loaded.isSVG ? imageAttachment.loaded.data : nil
            )
        }
        if let mermaidAttachment = attachment as? MermaidAttachment {
            return LightboxImage(
                image: mermaidAttachment.diagram.image,
                data: nil,
                alt: "Mermaid diagram",
                url: nil,
                fullResURL: nil,
                svgData: mermaidAttachment.diagram.svg
            )
        }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let downPoint = event.locationInWindow
        let unlinkedHit: (attachment: NSTextAttachment, item: LightboxImage)? = {
            guard event.clickCount == 1,
                  modifiers.isEmpty,
                  onOpenImage != nil,
                  let hit = attachment(at: downPoint),
                  (hit as? MarkdownImageAttachment)?.linkURL == nil,
                  let item = lightboxItem(for: hit)
            else { return nil }
            return (hit, item)
        }()

        super.mouseDown(with: event)

        if let unlinkedHit,
           let onOpenImage,
           selectedRange().length == 0,
           let endEvent = NSApp.currentEvent,
           endEvent.type == .leftMouseUp
        {
            let upPoint = endEvent.locationInWindow
            if hypot(upPoint.x - downPoint.x, upPoint.y - downPoint.y) <= 4,
               attachment(at: upPoint) === unlinkedHit.attachment
            {
                onOpenImage(unlinkedHit.item)
            }
        }
    }

    // MARK: - Context menu on Mermaid diagrams and images

    override func menu(for event: NSEvent) -> NSMenu? {
        let baseMenu = super.menu(for: event) ?? NSMenu()
        guard let textStorage, let layoutManager, let textContainer else { return baseMenu }

        let point = convert(event.locationInWindow, from: nil)
        let containerPoint = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        var fraction: CGFloat = 0
        let index = layoutManager.characterIndex(
            for: containerPoint, in: textContainer, fractionOfDistanceBetweenInsertionPoints: &fraction)
        guard index < textStorage.length else { return baseMenu }

        if let attachment = textStorage.attribute(.attachment, at: index, effectiveRange: nil) as? MermaidAttachment {
            var items: [NSMenuItem] = []

            if onOpenImage != nil {
                let viewLargerItem = NSMenuItem(
                    title: "View Larger", action: #selector(viewLargerAttachment(_:)), keyEquivalent: "")
                viewLargerItem.target = self
                viewLargerItem.representedObject = attachment
                items.append(viewLargerItem)
            }

            let copyImageItem = NSMenuItem(
                title: "Copy SVG Image", action: #selector(copyMermaidImage(_:)), keyEquivalent: "")
            copyImageItem.target = self
            copyImageItem.representedObject = attachment
            items.append(copyImageItem)

            let copySourceItem = NSMenuItem(
                title: "Copy Mermaid Source", action: #selector(copyMermaidSource(_:)), keyEquivalent: "")
            copySourceItem.target = self
            copySourceItem.representedObject = attachment.source
            items.append(copySourceItem)

            let showSourceItem = NSMenuItem(
                title: "Show Mermaid Source", action: #selector(toggleMermaidSource(_:)), keyEquivalent: "")
            showSourceItem.target = self
            showSourceItem.representedObject = attachment.source
            items.append(showSourceItem)

            if !baseMenu.items.isEmpty { items.append(.separator()) }
            for (offset, item) in items.enumerated() {
                baseMenu.insertItem(item, at: offset)
            }
            return baseMenu
        }

        if let attachment = textStorage.attribute(.attachment, at: index, effectiveRange: nil) as? MarkdownImageAttachment {
            var items: [NSMenuItem] = []

            if onOpenImage != nil {
                let viewLargerItem = NSMenuItem(
                    title: "View Larger", action: #selector(viewLargerAttachment(_:)), keyEquivalent: "")
                viewLargerItem.target = self
                viewLargerItem.representedObject = attachment
                items.append(viewLargerItem)
            }

            let copyImageItem = NSMenuItem(
                title: "Copy Image", action: #selector(copyMarkdownImage(_:)), keyEquivalent: "")
            copyImageItem.target = self
            copyImageItem.representedObject = attachment
            items.append(copyImageItem)

            let openItem = NSMenuItem(
                title: "Open Image in Browser", action: #selector(openMarkdownImage(_:)), keyEquivalent: "")
            openItem.target = self
            openItem.representedObject = attachment.url
            items.append(openItem)

            let copyURLItem = NSMenuItem(
                title: "Copy Image URL", action: #selector(copyMarkdownImageURL(_:)), keyEquivalent: "")
            copyURLItem.target = self
            copyURLItem.representedObject = attachment.url
            items.append(copyURLItem)

            if !baseMenu.items.isEmpty { items.append(.separator()) }
            for (offset, item) in items.enumerated() {
                baseMenu.insertItem(item, at: offset)
            }
            return baseMenu
        }

        if let attachment = textStorage.attribute(.attachment, at: index, effectiveRange: nil) as? BrokenMarkdownImageAttachment {
            var items: [NSMenuItem] = []

            let openItem = NSMenuItem(
                title: "Open Image in Browser", action: #selector(openMarkdownImage(_:)), keyEquivalent: "")
            openItem.target = self
            openItem.representedObject = attachment.url
            items.append(openItem)

            let copyURLItem = NSMenuItem(
                title: "Copy Image URL", action: #selector(copyMarkdownImageURL(_:)), keyEquivalent: "")
            copyURLItem.target = self
            copyURLItem.representedObject = attachment.url
            items.append(copyURLItem)

            let copyErrorItem = NSMenuItem(
                title: "Copy Error Details", action: #selector(copyBrokenImageError(_:)), keyEquivalent: "")
            copyErrorItem.target = self
            copyErrorItem.representedObject = attachment.tooltipText
            items.append(copyErrorItem)

            if !baseMenu.items.isEmpty { items.append(.separator()) }
            for (offset, item) in items.enumerated() {
                baseMenu.insertItem(item, at: offset)
            }
            return baseMenu
        }

        if let source = textStorage.attribute(.mermaidSource, at: index, effectiveRange: nil) as? String {
            let showDiagramItem = NSMenuItem(
                title: "Show Mermaid Diagram", action: #selector(toggleMermaidSource(_:)), keyEquivalent: "")
            showDiagramItem.target = self
            showDiagramItem.representedObject = source
            baseMenu.insertItem(showDiagramItem, at: 0)
            if baseMenu.items.count > 1 { baseMenu.insertItem(.separator(), at: 1) }
            return baseMenu
        }

        if let rawLink = textStorage.attribute(.link, at: index, effectiveRange: nil),
           let url = (rawLink as? URL) ?? (rawLink as? String).flatMap(URL.init(string:)),
           let ref = PullRef(pullURL: url),
           onOpenPull != nil
        {
            var items: [NSMenuItem] = []

            let openInAppItem = NSMenuItem(
                title: "Open Pull Request #\(ref.number)", action: #selector(openPullFromMenu(_:)), keyEquivalent: "")
            openInAppItem.target = self
            openInAppItem.representedObject = ref
            items.append(openInAppItem)

            let openOnGitHubItem = NSMenuItem(
                title: "Open on GitHub", action: #selector(openMarkdownImage(_:)), keyEquivalent: "")
            openOnGitHubItem.target = self
            openOnGitHubItem.representedObject = url
            items.append(openOnGitHubItem)

            if !baseMenu.items.isEmpty { items.append(.separator()) }
            for (offset, item) in items.enumerated() {
                baseMenu.insertItem(item, at: offset)
            }
            return baseMenu
        }

        return baseMenu
    }

    @objc private func openPullFromMenu(_ sender: NSMenuItem) {
        guard let ref = sender.representedObject as? PullRef else { return }
        onOpenPull?(ref)
    }

    @objc private func viewLargerAttachment(_ sender: NSMenuItem) {
        guard let attachment = sender.representedObject as? NSTextAttachment,
              let item = lightboxItem(for: attachment)
        else { return }
        onOpenImage?(item)
    }

    @objc private func copyMermaidImage(_ sender: NSMenuItem) {
        guard let attachment = sender.representedObject as? MermaidAttachment else { return }
        writeMermaidImage(attachment.diagram, to: .general, replace: true)
    }

    @objc private func copyMermaidSource(_ sender: NSMenuItem) {
        guard let source = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(source, forType: .string)
    }

    @objc private func copyMarkdownImage(_ sender: NSMenuItem) {
        guard let attachment = sender.representedObject as? MarkdownImageAttachment else { return }
        writeMarkdownImage(attachment, to: .general, replace: true)
    }

    @objc private func openMarkdownImage(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func copyMarkdownImageURL(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    @objc private func copyBrokenImageError(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc private func toggleMermaidSource(_ sender: NSMenuItem) {
        guard let source = sender.representedObject as? String else { return }
        if sourceOnlyMermaid.contains(source) {
            sourceOnlyMermaid.remove(source)
        } else {
            sourceOnlyMermaid.insert(source)
        }
        render(width: currentRenderWidth)
        notifyLayoutChanged()
    }

    // MARK: - Table row hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        if onOpenImage != nil,
           let hit = attachment(at: event.locationInWindow),
           isClickableLightboxAttachment(hit)
        {
            NSCursor.pointingHand.set()
        }
        updateBrokenImageTooltip(at: event.locationInWindow)
        let point = convert(event.locationInWindow, from: nil)
        hover(rows.indices.first { rect(of: rows[$0]).contains(point) })
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hideBrokenImageTooltip()
        hover(nil)
    }

    override func scrollWheel(with event: NSEvent) {
        hideBrokenImageTooltip()
        super.scrollWheel(with: event)
    }

    private func updateBrokenImageTooltip(at windowPoint: NSPoint) {
        guard let window, let textStorage, let layoutManager, let textContainer else {
            hideBrokenImageTooltip()
            return
        }
        let point = convert(windowPoint, from: nil)
        let containerPoint = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        var fraction: CGFloat = 0
        let glyphIndex = layoutManager.glyphIndex(
            for: containerPoint, in: textContainer, fractionOfDistanceThroughGlyph: &fraction)
        guard glyphIndex < layoutManager.numberOfGlyphs else {
            hideBrokenImageTooltip()
            return
        }
        let glyphRect = layoutManager.boundingRect(
            forGlyphRange: NSRange(location: glyphIndex, length: 1), in: textContainer)
        guard glyphRect.contains(containerPoint) else {
            hideBrokenImageTooltip()
            return
        }
        let charIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        guard charIndex < textStorage.length,
              let broken = textStorage.attribute(.attachment, at: charIndex, effectiveRange: nil)
                  as? BrokenMarkdownImageAttachment
        else {
            hideBrokenImageTooltip()
            return
        }

        let iconRect = broken.cell.warningIconRect(in: glyphRect).insetBy(dx: -5, dy: -5)
        guard iconRect.contains(containerPoint) else {
            hideBrokenImageTooltip()
            return
        }

        if hoveredBrokenAttachment === broken { return }
        hoveredBrokenAttachment = broken
        let viewRect = iconRect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        let screenRect = window.convertToScreen(convert(viewRect, to: nil))
        BrokenImageTooltipPanel.shared.show(for: broken, anchorScreenRect: screenRect, in: window)
    }

    private func hideBrokenImageTooltip() {
        guard hoveredBrokenAttachment != nil else { return }
        hoveredBrokenAttachment = nil
        BrokenImageTooltipPanel.shared.hide()
    }

    private func rect(of row: MarkdownTableRow) -> NSRect {
        guard let layoutManager, !rows.isEmpty else { return .zero }
        let origin = textContainerOrigin
        return row.cells.reduce(NSRect.null) { rect, cell in
            let glyphs = layoutManager.glyphRange(forCharacterRange: cell.range, actualCharacterRange: nil)
            return rect.union(layoutManager.boundsRect(for: cell.block, glyphRange: glyphs))
        }
        .offsetBy(dx: origin.x, dy: origin.y)
    }

    private func hover(_ index: Int?) {
        guard index != hovered else { return }
        for changed in [hovered, index].compactMap({ $0 }) {
            for cell in rows[changed].cells {
                cell.block.backgroundColor = changed == index ? NSColor.labelColor.withAlphaComponent(0.04) : nil
            }
            setNeedsDisplay(rect(of: rows[changed]))
        }
        hovered = index
    }
}

/// Non-activating floating tooltip shown when hovering a broken Markdown image's warning icon.
@MainActor
private final class BrokenImageTooltipPanel {
    static let shared = BrokenImageTooltipPanel()

    private var panel: NSPanel?
    private weak var parentWindow: NSWindow?

    private init() {}

    func show(for attachment: BrokenMarkdownImageAttachment, anchorScreenRect: NSRect, in parent: NSWindow) {
        hide()

        let content = NSHostingView(
            rootView: VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(nsColor: .systemOrange))
                    Text("Image failed to load")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                Text(attachment.error)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(attachment.url.absoluteString)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(3)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: 340, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
            )
            .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
            .padding(8)
        )

        let fitting = content.fittingSize
        let size = NSSize(width: ceil(fitting.width), height: ceil(fitting.height))
        let screenFrame = parent.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero

        // Position slightly above the warning icon, flipping below if near the top of the screen.
        var originX = anchorScreenRect.minX - 8
        if screenFrame != .zero {
            originX = min(max(originX, screenFrame.minX + 4), screenFrame.maxX - size.width - 4)
        }
        var originY = anchorScreenRect.maxY - 2
        if screenFrame != .zero, originY + size.height > screenFrame.maxY {
            originY = max(screenFrame.minY + 4, anchorScreenRect.minY - size.height + 2)
        }

        let panel = NSPanel(
            contentRect: NSRect(origin: NSPoint(x: originX, y: originY), size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.collectionBehavior = [.transient, .ignoresCycle]
        panel.contentView = content
        parent.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)

        self.panel = panel
        self.parentWindow = parent
    }

    func hide() {
        if let panel {
            parentWindow?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        panel = nil
        parentWindow = nil
    }
}
