import AppKit
import ReviewCore
import SwiftUI

/// Multi-line comment editor with caret-anchored `@mention` typeahead and drag-and-drop / paste image upload.
struct MentionTextEditor: View {
    @Binding var text: String
    let model: PullModel
    let placeholder: String
    var height: CGFloat = 84
    var disabled: Bool = false
    var autoFocus: Bool = false
    var showFocusRing: Bool = true
    var onSubmit: (() -> Void)? = nil
    var onCancel: (() -> Void)? = nil
    var onFocusChange: ((Bool) -> Void)? = nil

    @State private var focused = false
    @State private var isDropTargeted = false
    @State private var uploadError: String?

    private var canUploadImages: Bool { !disabled && !model.isSession }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            MentionTextViewRepresentable(
                text: $text,
                candidates: model.mentionCandidates,
                isLoading: model.isLoadingMentionCandidates,
                owner: model.ref.owner,
                height: height,
                disabled: disabled,
                autoFocus: autoFocus,
                canUploadImages: canUploadImages,
                onRequestCandidates: { model.ensureMentionCandidatesLoaded() },
                onUploadImage: { filename, contentType, data in
                    try await model.uploadCommentImage(
                        filename: filename,
                        contentType: contentType,
                        data: data
                    )
                },
                onDropTargetChange: { targeted in
                    isDropTargeted = targeted
                },
                onUploadError: { message in
                    uploadError = message
                },
                onSubmit: onSubmit,
                onCancel: onCancel,
                onFocusChange: { isFocused in
                    focused = isFocused
                    onFocusChange?(isFocused)
                }
            )
            .frame(height: height)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: .topLeading) {
                if text.isEmpty && !isDropTargeted {
                    Text(placeholder)
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.accentColor.opacity(0.08))
                        .overlay {
                            Label("Drop image to upload", systemImage: "photo.badge.plus")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(.regularMaterial, in: Capsule())
                        }
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(
                        isDropTargeted
                            ? Color.accentColor
                            : (showFocusRing && focused ? Color.accentColor : Color(nsColor: .separatorColor)),
                        lineWidth: isDropTargeted ? 1.5 : 1
                    )
            }
            .opacity(disabled ? 0.6 : 1)

            if let uploadError {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5))
                    Text(uploadError)
                        .font(.system(size: 11))
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    Button {
                        self.uploadError = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .help("Dismiss")
                }
                .foregroundStyle(.red)
                .padding(.horizontal, 2)
            }
        }
    }
}

/// Prepared binary image ready for upload to GitHub.
private struct PreparedImage: Sendable {
    let filename: String
    let contentType: String
    let data: Data
}

/// Inline text attachment representing an uploading or uploaded screenshot pill inside `MentionNSTextView`.
/// Serializes back to standard GitHub Markdown (`![alt](https://github.com/user-attachments/assets/...)`).
private final class CommentImageAttachment: NSTextAttachment {
    let label: String
    let rawMarkdown: String
    let isUploading: Bool
    let thumbnail: NSImage?

    init(label: String, rawMarkdown: String, isUploading: Bool, thumbnail: NSImage?) {
        self.label = label
        self.rawMarkdown = rawMarkdown
        self.isUploading = isUploading
        self.thumbnail = thumbnail
        super.init(data: nil, ofType: nil)
        self.attachmentCell = CommentImageAttachmentCell(
            label: label,
            isUploading: isUploading,
            thumbnail: thumbnail
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// Draws a compact rounded pill for an inline image attachment that adapts to Light and Dark Mode.
private final class CommentImageAttachmentCell: NSTextAttachmentCell {
    private let displayLabel: String
    private let isUploading: Bool
    private let thumbnail: NSImage?

    private static let pillFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)
    private static let pillHeight: CGFloat = 18
    private static let iconSize: CGFloat = 13
    private static let horizontalPadding: CGFloat = 6
    private static let iconSpacing: CGFloat = 4
    private static let maxLabelChars = 28

    init(label: String, isUploading: Bool, thumbnail: NSImage?) {
        self.displayLabel = Self.truncate(label)
        self.isUploading = isUploading
        self.thumbnail = thumbnail
        super.init(textCell: "")
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func truncate(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxLabelChars else { return trimmed.isEmpty ? "Image" : trimmed }
        let prefix = trimmed.prefix(maxLabelChars - 1)
        return "\(prefix)…"
    }

    override func cellSize() -> NSSize {
        let textWidth = ceil((displayLabel as NSString).size(withAttributes: [.font: Self.pillFont]).width)
        let width = Self.horizontalPadding * 2 + Self.iconSize + Self.iconSpacing + textWidth
        return NSSize(width: width, height: Self.pillHeight)
    }

    override func cellBaselineOffset() -> NSPoint {
        NSPoint(x: 0, y: -3.5)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        let drawPill = {
            let rect = cellFrame.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: rect, xRadius: 4.5, yRadius: 4.5)

            let accent = NSColor.controlAccentColor
            let fill = self.isUploading
                ? NSColor.labelColor.withAlphaComponent(0.08)
                : accent.withAlphaComponent(0.15)
            let stroke = self.isUploading
                ? NSColor.separatorColor
                : accent.withAlphaComponent(0.4)

            fill.setFill()
            path.fill()
            stroke.setStroke()
            path.lineWidth = 0.75
            path.stroke()

            let iconRect = NSRect(
                x: rect.minX + Self.horizontalPadding,
                y: rect.midY - Self.iconSize / 2,
                width: Self.iconSize,
                height: Self.iconSize
            )

            if let thumb = self.thumbnail, !self.isUploading {
                NSGraphicsContext.saveGraphicsState()
                let clip = NSBezierPath(roundedRect: iconRect, xRadius: 2.5, yRadius: 2.5)
                clip.addClip()
                thumb.draw(
                    in: iconRect,
                    from: .zero,
                    operation: .sourceOver,
                    fraction: 1,
                    respectFlipped: true,
                    hints: [.interpolation: NSImageInterpolation.high]
                )
                NSGraphicsContext.restoreGraphicsState()
            } else {
                let symbolName = self.isUploading ? "arrow.up.circle" : "photo"
                if let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) {
                    let config = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .medium)
                    let tinted = symbol.withSymbolConfiguration(config) ?? symbol
                    let tintColor = self.isUploading ? NSColor.secondaryLabelColor : accent
                    Self.drawTintedSymbol(tinted, color: tintColor, in: iconRect)
                }
            }

            let textColor = self.isUploading ? NSColor.secondaryLabelColor : NSColor.labelColor
            let attrs: [NSAttributedString.Key: Any] = [
                .font: Self.pillFont,
                .foregroundColor: textColor,
            ]
            let textSize = (self.displayLabel as NSString).size(withAttributes: attrs)
            let textRect = NSRect(
                x: iconRect.maxX + Self.iconSpacing,
                y: rect.midY - textSize.height / 2,
                width: textSize.width,
                height: textSize.height
            )
            (self.displayLabel as NSString).draw(in: textRect, withAttributes: attrs)
        }

        if let appearance = controlView?.effectiveAppearance {
            appearance.performAsCurrentDrawingAppearance(drawPill)
        } else {
            drawPill()
        }
    }

    private static func drawTintedSymbol(_ symbol: NSImage, color: NSColor, in rect: NSRect) {
        let rendered = NSImage(size: rect.size, flipped: false) { bounds in
            symbol.draw(in: bounds)
            color.set()
            bounds.fill(using: .sourceAtop)
            return true
        }
        rendered.draw(
            in: rect,
            from: .zero,
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: true,
            hints: nil
        )
    }
}

private struct MentionTextViewRepresentable: NSViewRepresentable {
    @Binding var text: String
    let candidates: [MentionCandidate]
    let isLoading: Bool
    let owner: String
    let height: CGFloat
    let disabled: Bool
    let autoFocus: Bool
    let canUploadImages: Bool
    let onRequestCandidates: () -> Void
    let onUploadImage: @MainActor (String, String, Data) async throws -> URL
    let onDropTargetChange: (Bool) -> Void
    let onUploadError: (String?) -> Void
    let onSubmit: (() -> Void)?
    let onCancel: (() -> Void)?
    let onFocusChange: (Bool) -> Void

    static let editorFont = NSFont.systemFont(ofSize: 13)
    static var defaultTextAttributes: [NSAttributedString.Key: Any] {
        [
            .font: editorFont,
            .foregroundColor: NSColor.labelColor,
        ]
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let textView = MentionNSTextView()
        textView.delegate = context.coordinator
        textView.coordinator = context.coordinator
        textView.drawsBackground = false
        // Keep rich text enabled internally so inline NSTextAttachment image pills survive edits & undo;
        // paste(_:) enforces plain-text pasting and text attributes are normalized to labelColor/13pt.
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isEditable = !disabled
        textView.isSelectable = !disabled
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.minSize = NSSize(width: 0, height: height)
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.textContainer?.lineFragmentPadding = 4
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.registerForDraggedTypes([.fileURL, .png, .tiff])
        textView.applyDefaultAppearanceAttributes()

        context.coordinator.textView = textView
        context.coordinator.setSerializedText(text, in: textView)
        scroll.documentView = textView

        if autoFocus {
            DispatchQueue.main.async { [weak textView] in
                guard let textView, let window = textView.window, textView.isEditable else { return }
                window.makeFirstResponder(textView)
                let end = (textView.string as NSString).length
                textView.setSelectedRange(NSRange(location: end, length: 0))
            }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let textView = scroll.documentView as? MentionNSTextView else { return }
        if textView.minSize.height != height {
            textView.minSize = NSSize(width: 0, height: height)
        }
        textView.isEditable = !disabled
        textView.isSelectable = !disabled
        textView.applyDefaultAppearanceAttributes()
        if disabled {
            coordinator.hideSuggestions()
            coordinator.setDropTargeted(false)
        }
        if !textView.hasMarkedText(), coordinator.serializedText(from: textView) != text {
            coordinator.setSerializedText(text, in: textView)
            let end = (textView.string as NSString).length
            textView.setSelectedRange(NSRange(location: end, length: 0))
            coordinator.dismissedStart = nil
            coordinator.hideSuggestions()
        } else if coordinator.hasActiveMention {
            // Refresh open suggestions when loading state or async candidates change.
            coordinator.updateSuggestions()
        }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.hideSuggestions()
        coordinator.setDropTargeted(false)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MentionTextViewRepresentable
        weak var textView: MentionNSTextView?

        private var panel: MentionSuggestionPanel?
        private var host: MentionFirstMouseHostingView<MentionSuggestionList>?
        private var activeRange: MentionRange?
        private var matches: [MentionCandidate] = []
        private var highlight = 0
        var dismissedStart: Int?
        private var isDropTargeted = false
        private var thumbnailsByURL: [String: NSImage] = [:]

        var hasActiveMention: Bool {
            activeRange != nil
        }

        var isShowingSuggestions: Bool {
            panel?.isVisible == true && (!matches.isEmpty || parent.isLoading)
        }

        var canUploadImages: Bool {
            parent.canUploadImages
        }

        init(parent: MentionTextViewRepresentable) {
            self.parent = parent
        }

        func setDropTargeted(_ targeted: Bool) {
            guard isDropTargeted != targeted else { return }
            isDropTargeted = targeted
            parent.onDropTargetChange(targeted)
        }

        // MARK: - Serialization between Markdown and Inline Attachment Pills

        func serializedText(from textView: NSTextView, range: NSRange? = nil) -> String {
            guard let storage = textView.textStorage else { return textView.string }
            let full = range ?? NSRange(location: 0, length: storage.length)
            guard full.length > 0 else { return "" }
            let ns = storage.string as NSString
            var out = ""
            out.reserveCapacity(full.length)
            storage.enumerateAttributes(in: full, options: []) { attrs, subrange, _ in
                if let attachment = attrs[.attachment] as? CommentImageAttachment {
                    // Each attachment character occupies 1 UTF-16 code unit.
                    for _ in 0..<subrange.length {
                        out.append(attachment.rawMarkdown)
                    }
                } else {
                    out.append(ns.substring(with: subrange))
                }
            }
            return out
        }

        func setSerializedText(_ markdown: String, in textView: MentionNSTextView) {
            guard let storage = textView.textStorage else { return }
            let built = buildAttributedString(from: markdown)
            storage.beginEditing()
            storage.setAttributedString(built)
            storage.endEditing()
            textView.applyDefaultAppearanceAttributes()
        }

        private func buildAttributedString(from markdown: String) -> NSAttributedString {
            let result = NSMutableAttributedString()
            let defaultAttrs = MentionTextViewRepresentable.defaultTextAttributes
            for segment in CommentAttachment.parseInlineSegments(from: markdown) {
                switch segment {
                case .text(let chunk):
                    result.append(NSAttributedString(string: chunk, attributes: defaultAttrs))
                case .attachment(let info):
                    let attachment = CommentImageAttachment(
                        label: info.label,
                        rawMarkdown: info.rawMarkdown,
                        isUploading: info.isUploading,
                        thumbnail: thumbnailsByURL[info.urlString]
                    )
                    result.append(makeAttachmentAttributedString(attachment))
                }
            }
            return result
        }

        private func makeAttachmentAttributedString(_ attachment: CommentImageAttachment) -> NSAttributedString {
            let attr = NSMutableAttributedString(attachment: attachment)
            attr.addAttributes(
                MentionTextViewRepresentable.defaultTextAttributes,
                range: NSRange(location: 0, length: attr.length)
            )
            return attr
        }

        private func normalizeTextAttributes(in textView: MentionNSTextView) {
            guard let storage = textView.textStorage else { return }
            let length = storage.length
            if length > 0 {
                storage.beginEditing()
                storage.addAttributes(
                    MentionTextViewRepresentable.defaultTextAttributes,
                    range: NSRange(location: 0, length: length)
                )
                storage.endEditing()
            }
            textView.applyDefaultAppearanceAttributes()
        }

        // MARK: - Image Upload Pipeline

        func uploadImages(_ images: [PreparedImage]) {
            guard parent.canUploadImages, !images.isEmpty else { return }
            parent.onUploadError(nil)

            for image in images {
                if image.data.count > CommentAttachment.maxImageBytes {
                    parent.onUploadError("Image exceeds GitHub's 10 MB limit.")
                    continue
                }
                let token = UUID().uuidString.prefix(8).lowercased()
                let placeholder = CommentAttachment.placeholder(filename: image.filename, token: token)
                let thumbnail = Self.makeThumbnail(from: image.data)
                let shortName = CommentAttachment.altText(fromFilename: image.filename)
                let uploadingAttachment = CommentImageAttachment(
                    label: "Uploading \(shortName)…",
                    rawMarkdown: placeholder,
                    isUploading: true,
                    thumbnail: thumbnail
                )
                insertAttachmentPillAtSelection(uploadingAttachment)

                Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        let url = try await self.parent.onUploadImage(
                            image.filename,
                            image.contentType,
                            image.data
                        )
                        if let thumbnail {
                            self.thumbnailsByURL[url.absoluteString] = thumbnail
                        }
                        let markdown = CommentAttachment.markdown(filename: image.filename, url: url)
                        let finishedAttachment = CommentImageAttachment(
                            label: shortName,
                            rawMarkdown: markdown,
                            isUploading: false,
                            thumbnail: thumbnail
                        )
                        self.replaceAttachmentPill(matching: placeholder, with: finishedAttachment)
                    } catch {
                        self.removeAttachmentPill(matching: placeholder)
                        self.parent.onUploadError(error.localizedDescription)
                    }
                }
            }
        }

        private static func makeThumbnail(from data: Data) -> NSImage? {
            guard let source = NSImage(data: data) else { return nil }
            let side: CGFloat = 26
            let thumb = NSImage(size: NSSize(width: side, height: side))
            thumb.lockFocus()
            let srcSize = source.size
            if srcSize.width > 0 && srcSize.height > 0 {
                let scale = max(side / srcSize.width, side / srcSize.height)
                let drawSize = NSSize(width: srcSize.width * scale, height: srcSize.height * scale)
                let drawRect = NSRect(
                    x: (side - drawSize.width) / 2,
                    y: (side - drawSize.height) / 2,
                    width: drawSize.width,
                    height: drawSize.height
                )
                source.draw(
                    in: drawRect,
                    from: .zero,
                    operation: .copy,
                    fraction: 1
                )
            }
            thumb.unlockFocus()
            return thumb
        }

        private func insertAttachmentPillAtSelection(_ attachment: CommentImageAttachment) {
            guard let textView, let storage = textView.textStorage else {
                let result = CommentAttachment.insert(
                    attachment.rawMarkdown,
                    into: parent.text,
                    at: NSRange(location: (parent.text as NSString).length, length: 0)
                )
                parent.text = result.text
                return
            }

            let selection = textView.selectedRange()
            let ns = storage.string as NSString
            let loc = min(max(selection.location, 0), ns.length)
            let end = min(max(loc + max(selection.length, 0), loc), ns.length)
            let replaceRange = NSRange(location: loc, length: end - loc)

            // Add a leading/trailing space if directly adjacent to non-whitespace so pills breathe naturally inline.
            let needsLeadingSpace: Bool = {
                guard loc > 0 else { return false }
                let ch = ns.character(at: loc - 1)
                return ch != 0x20 && ch != 0x0A && ch != 0x0D && ch != 0x09
            }()
            let needsTrailingSpace: Bool = {
                guard end < ns.length else { return false }
                let ch = ns.character(at: end)
                return ch != 0x20 && ch != 0x0A && ch != 0x0D && ch != 0x09
            }()

            let defaultAttrs = MentionTextViewRepresentable.defaultTextAttributes
            let insertion = NSMutableAttributedString()
            if needsLeadingSpace {
                insertion.append(NSAttributedString(string: " ", attributes: defaultAttrs))
            }
            insertion.append(makeAttachmentAttributedString(attachment))
            insertion.append(NSAttributedString(string: needsTrailingSpace ? " " : " ", attributes: defaultAttrs))

            if textView.shouldChangeText(in: replaceRange, replacementString: insertion.string) {
                storage.beginEditing()
                storage.replaceCharacters(in: replaceRange, with: insertion)
                storage.endEditing()
                textView.didChangeText()
            } else {
                storage.beginEditing()
                storage.replaceCharacters(in: replaceRange, with: insertion)
                storage.endEditing()
                parent.text = serializedText(from: textView)
            }
            textView.applyDefaultAppearanceAttributes()
            let cursor = min(loc + insertion.length, storage.length)
            textView.setSelectedRange(NSRange(location: cursor, length: 0))
            hideSuggestions()
        }

        private func findAttachmentRange(matching rawMarkdown: String, in storage: NSTextStorage) -> NSRange? {
            var found: NSRange?
            storage.enumerateAttribute(
                .attachment,
                in: NSRange(location: 0, length: storage.length),
                options: []
            ) { value, range, stop in
                if let existing = value as? CommentImageAttachment, existing.rawMarkdown == rawMarkdown {
                    found = range
                    stop.pointee = true
                }
            }
            return found
        }

        private func replaceAttachmentPill(matching placeholder: String, with replacement: CommentImageAttachment) {
            guard let textView, let storage = textView.textStorage else {
                parent.text = CommentAttachment.replace(
                    placeholder: placeholder,
                    with: replacement.rawMarkdown,
                    in: parent.text
                )
                return
            }
            guard let range = findAttachmentRange(matching: placeholder, in: storage) else { return }
            let oldSelection = textView.selectedRange()
            let attr = makeAttachmentAttributedString(replacement)

            storage.beginEditing()
            storage.replaceCharacters(in: range, with: attr)
            storage.endEditing()
            textView.applyDefaultAppearanceAttributes()

            let serialized = serializedText(from: textView)
            if parent.text != serialized {
                parent.text = serialized
            }
            let clampedLoc = min(oldSelection.location, storage.length)
            let clampedLen = min(oldSelection.length, max(0, storage.length - clampedLoc))
            textView.setSelectedRange(NSRange(location: clampedLoc, length: clampedLen))
        }

        private func removeAttachmentPill(matching placeholder: String) {
            guard let textView, let storage = textView.textStorage else {
                parent.text = CommentAttachment.remove(placeholder: placeholder, from: parent.text)
                return
            }
            guard let range = findAttachmentRange(matching: placeholder, in: storage) else { return }
            let oldSelection = textView.selectedRange()
            var deleteRange = range
            let ns = storage.string as NSString
            // Also clean up the single trailing space we added after the pill if present.
            if deleteRange.location + deleteRange.length < ns.length,
               ns.character(at: deleteRange.location + deleteRange.length) == 0x20
            {
                deleteRange.length += 1
            }

            storage.beginEditing()
            storage.deleteCharacters(in: deleteRange)
            storage.endEditing()
            textView.applyDefaultAppearanceAttributes()

            let serialized = serializedText(from: textView)
            if parent.text != serialized {
                parent.text = serialized
            }
            let clampedLoc = min(oldSelection.location, storage.length)
            textView.setSelectedRange(NSRange(location: clampedLoc, length: 0))
        }

        // MARK: - NSTextViewDelegate

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            if !textView.hasMarkedText() {
                normalizeTextAttributes(in: textView)
            }
            let value = serializedText(from: textView)
            if parent.text != value {
                parent.text = value
            }
            updateSuggestions()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            textView?.applyDefaultAppearanceAttributes()
            updateSuggestions()
        }

        func textDidBeginEditing(_ notification: Notification) {
            textView?.applyDefaultAppearanceAttributes()
            parent.onFocusChange(true)
        }

        func textDidEndEditing(_ notification: Notification) {
            parent.onFocusChange(false)
            hideSuggestions()
        }

        func handleFocusChanged(_ focused: Bool) {
            parent.onFocusChange(focused)
            if !focused {
                hideSuggestions()
            }
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if isShowingSuggestions {
                switch commandSelector {
                case #selector(NSResponder.moveUp(_:)) where !matches.isEmpty:
                    moveHighlight(by: -1)
                    return true
                case #selector(NSResponder.moveDown(_:)) where !matches.isEmpty:
                    moveHighlight(by: 1)
                    return true
                case #selector(NSResponder.insertTab(_:)) where !matches.isEmpty,
                     #selector(NSResponder.insertNewline(_:)) where !matches.isEmpty:
                    if matches.indices.contains(highlight) {
                        accept(matches[highlight])
                        return true
                    }
                case #selector(NSResponder.cancelOperation(_:)):
                    dismissedStart = activeRange?.start
                    hideSuggestions()
                    return true
                default:
                    break
                }
            } else if commandSelector == #selector(NSResponder.cancelOperation(_:)),
                      let onCancel = parent.onCancel
            {
                onCancel()
                return true
            }
            return false
        }

        func updateSuggestions() {
            guard let textView, !parent.disabled, !textView.hasMarkedText() else {
                hideSuggestions()
                return
            }
            // Only show while this text view is the active first responder.
            guard textView.window?.firstResponder === textView else {
                hideSuggestions()
                return
            }
            let selection = textView.selectedRange()
            guard selection.length == 0 else {
                dismissedStart = nil
                hideSuggestions()
                return
            }
            guard let range = activeMention(in: textView.string, cursor: selection.location) else {
                dismissedStart = nil
                hideSuggestions()
                return
            }
            if dismissedStart == range.start {
                hideSuggestions()
                return
            }
            dismissedStart = nil
            parent.onRequestCandidates()

            let previousQuery = activeRange?.query
            activeRange = range
            let ranked = rankMentionCandidates(
                parent.candidates, query: range.query, owner: parent.owner, limit: 8)
            matches = ranked
            if ranked.isEmpty && !parent.isLoading {
                hidePanelOnly()
                return
            }
            if previousQuery != range.query {
                highlight = 0
            } else if highlight >= ranked.count {
                highlight = 0
            }
            showPanel(at: range.start)
        }

        private func moveHighlight(by delta: Int) {
            guard !matches.isEmpty else { return }
            highlight = (highlight + delta + matches.count) % matches.count
            if let start = activeRange?.start {
                showPanel(at: start)
            }
        }

        private func accept(_ candidate: MentionCandidate) {
            guard let textView, let range = activeRange else { return }
            let handle = candidate.handle(owner: parent.owner)
            let original = textView.string
            let result = applyingMention(range, handle: handle, in: original)
            let replaceRange = NSRange(location: range.start, length: range.end - range.start)
            let ns = original as NSString
            let hasTrailingSpace: Bool = {
                guard range.end < ns.length else { return false }
                let next = ns.character(at: range.end)
                return next == 0x20 || next == 0x09 || next == 0x0A || next == 0x0D
            }()
            let replacement = hasTrailingSpace ? "@\(handle)" : "@\(handle) "
            let attrReplacement = NSAttributedString(
                string: replacement,
                attributes: MentionTextViewRepresentable.defaultTextAttributes
            )
            // Use shouldChangeText + attributed replaceCharacters so native Cmd+Z undo and dark-mode color work.
            if textView.shouldChangeText(in: replaceRange, replacementString: replacement) {
                textView.textStorage?.replaceCharacters(in: replaceRange, with: attrReplacement)
                textView.didChangeText()
            } else {
                textView.textStorage?.replaceCharacters(in: replaceRange, with: attrReplacement)
                parent.text = serializedText(from: textView)
            }
            let clamped = min(result.cursor, (textView.string as NSString).length)
            textView.setSelectedRange(NSRange(location: clamped, length: 0))
            hideSuggestions()
        }

        private func showPanel(at mentionStart: Int) {
            guard let textView, let window = textView.window else { return }
            let panelWidth: CGFloat = 264
            let list = MentionSuggestionList(
                candidates: matches,
                isLoading: parent.isLoading,
                owner: parent.owner,
                highlight: highlight,
                width: panelWidth,
                onHover: { [weak self] index in
                    guard let self, self.highlight != index else { return }
                    self.highlight = index
                    if let start = self.activeRange?.start {
                        self.showPanel(at: start)
                    }
                },
                onPick: { [weak self] candidate in
                    self?.accept(candidate)
                }
            )
            let host = self.host ?? MentionFirstMouseHostingView(rootView: list)
            host.rootView = list
            let panel = self.panel ?? MentionSuggestionPanel(content: host)
            self.host = host
            self.panel = panel

            let height = host.fittingSize.height
            let textLen = (textView.string as NSString).length
            let anchorLoc = min(max(mentionStart, 0), textLen)
            let anchorLen = anchorLoc < textLen ? 1 : 0
            var caretScreen = textView.firstRect(
                forCharacterRange: NSRange(location: anchorLoc, length: anchorLen),
                actualRange: nil
            )
            if caretScreen == .zero {
                let fallback = window.convertToScreen(textView.convert(textView.bounds, to: nil))
                caretScreen = NSRect(x: fallback.minX + 6, y: fallback.maxY - 22, width: 1, height: 18)
            }

            let visible = (window.screen ?? NSScreen.main)?.visibleFrame
            var x = caretScreen.minX
            var y = caretScreen.minY - 4 - height
            if let visible {
                if y < visible.minY + 8 {
                    let aboveY = caretScreen.maxY + 4
                    if aboveY + height <= visible.maxY - 8 {
                        y = aboveY
                    } else {
                        y = max(visible.minY + 8, visible.maxY - height - 8)
                    }
                }
                x = min(max(x, visible.minX + 8), visible.maxX - panelWidth - 8)
            }

            panel.setFrame(NSRect(x: x, y: y, width: panelWidth, height: height), display: true)
            if panel.parent !== window {
                panel.parent?.removeChildWindow(panel)
                window.addChildWindow(panel, ordered: .above)
            }
            panel.orderFront(nil)
        }

        private func hidePanelOnly() {
            guard let panel, panel.isVisible else { return }
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }

        func hideSuggestions() {
            activeRange = nil
            matches = []
            highlight = 0
            hidePanelOnly()
        }
    }
}

private final class MentionNSTextView: NSTextView {
    weak var coordinator: MentionTextViewRepresentable.Coordinator?

    func applyDefaultAppearanceAttributes() {
        font = MentionTextViewRepresentable.editorFont
        textColor = .labelColor
        insertionPointColor = .labelColor
        typingAttributes = MentionTextViewRepresentable.defaultTextAttributes
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshAppearanceColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearanceColors()
    }

    private func refreshAppearanceColors() {
        applyDefaultAppearanceAttributes()
        if let storage = textStorage, storage.length > 0 {
            storage.beginEditing()
            storage.addAttributes(
                MentionTextViewRepresentable.defaultTextAttributes,
                range: NSRange(location: 0, length: storage.length)
            )
            storage.endEditing()
        }
        needsDisplay = true
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            applyDefaultAppearanceAttributes()
            coordinator?.handleFocusChanged(true)
            coordinator?.updateSuggestions()
        }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            coordinator?.handleFocusChanged(false)
        }
        return resigned
    }

    private func handleSubmitKeyEvent(_ event: NSEvent) -> Bool {
        guard !hasMarkedText(), event.keyCode == 36 || event.keyCode == 76 else { return false }
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard mods == .command || mods == .control else { return false }
        coordinator?.hideSuggestions()
        if let coordinator, !coordinator.parent.disabled, let onSubmit = coordinator.parent.onSubmit {
            onSubmit()
            return true
        }
        return false
    }

    override func keyDown(with event: NSEvent) {
        if handleSubmitKeyEvent(event) { return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if handleSubmitKeyEvent(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            coordinator?.hideSuggestions()
            coordinator?.setDropTargeted(false)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func copy(_ sender: Any?) {
        let range = selectedRange()
        guard range.length > 0, let serialized = coordinator?.serializedText(from: self, range: range) else {
            super.copy(sender)
            return
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(serialized, forType: .string)
    }

    override func cut(_ sender: Any?) {
        let range = selectedRange()
        guard range.length > 0 else {
            super.cut(sender)
            return
        }
        copy(sender)
        if shouldChangeText(in: range, replacementString: "") {
            textStorage?.deleteCharacters(in: range)
            didChangeText()
        }
    }

    // MARK: - Image Drag & Drop and Paste

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if coordinator?.canUploadImages == true, pasteboardHasImage(sender.draggingPasteboard) {
            coordinator?.setDropTargeted(true)
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if coordinator?.canUploadImages == true, pasteboardHasImage(sender.draggingPasteboard) {
            coordinator?.setDropTargeted(true)
            return .copy
        }
        return super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        coordinator?.setDropTargeted(false)
        super.draggingExited(sender)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        coordinator?.setDropTargeted(false)
        super.draggingEnded(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        coordinator?.setDropTargeted(false)
        if coordinator?.canUploadImages == true, pasteboardHasImage(sender.draggingPasteboard) {
            let images = extractImages(from: sender.draggingPasteboard)
            if !images.isEmpty {
                window?.makeFirstResponder(self)
                coordinator?.uploadImages(images)
                return true
            }
        }
        return super.performDragOperation(sender)
    }

    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        // Prefer pasting plain text if the clipboard has text (e.g. copied text from Finder/browsers),
        // unless the clipboard contains image files or raw screenshot image data without plain text.
        if coordinator?.canUploadImages == true,
           pb.string(forType: .string) == nil || hasImageFileURLs(pb),
           pasteboardHasImage(pb)
        {
            let images = extractImages(from: pb)
            if !images.isEmpty {
                coordinator?.uploadImages(images)
                return
            }
        }
        // Always paste plain text so rich-text fonts/colors from external apps never leak into the comment editor.
        pasteAsPlainText(sender)
        applyDefaultAppearanceAttributes()
    }

    private func hasImageFileURLs(_ pasteboard: NSPasteboard) -> Bool {
        guard let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] else {
            return false
        }
        return urls.contains { url in
            CommentAttachment.imageExtensions.contains(url.pathExtension.lowercased())
        }
    }

    private func pasteboardHasImage(_ pasteboard: NSPasteboard) -> Bool {
        if hasImageFileURLs(pasteboard) { return true }
        let types = pasteboard.types ?? []
        return types.contains(.png) || types.contains(.tiff)
    }

    private func extractImages(from pasteboard: NSPasteboard) -> [PreparedImage] {
        // 1. Dragged or copied image files (Finder, Desktop, macOS Screenshot thumbnail preview, etc.)
        if let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] {
            var prepared: [PreparedImage] = []
            for url in urls {
                let ext = url.pathExtension.lowercased()
                guard CommentAttachment.imageExtensions.contains(ext) else { continue }
                guard let raw = try? Data(contentsOf: url), !raw.isEmpty else { continue }
                let filename = url.lastPathComponent
                if let mime = CommentAttachment.detectImageMIME(data: raw, filename: filename) {
                    prepared.append(PreparedImage(filename: filename, contentType: mime, data: raw))
                } else if let png = Self.convertToPNG(raw) {
                    let stem = (filename as NSString).deletingPathExtension
                    let pngName = (stem.isEmpty ? "screenshot" : stem) + ".png"
                    prepared.append(PreparedImage(filename: pngName, contentType: "image/png", data: png))
                }
            }
            if !prepared.isEmpty { return prepared }
        }

        // 2. Direct PNG image data (e.g. macOS clipboard screenshot via Cmd+Ctrl+Shift+4)
        if let png = pasteboard.data(forType: .png), !png.isEmpty {
            return [PreparedImage(filename: "screenshot.png", contentType: "image/png", data: png)]
        }

        // 3. Direct TIFF image data (converted to PNG)
        if let tiff = pasteboard.data(forType: .tiff), let png = Self.convertToPNG(tiff) {
            return [PreparedImage(filename: "screenshot.png", contentType: "image/png", data: png)]
        }

        return []
    }

    private static func convertToPNG(_ data: Data) -> Data? {
        if let rep = NSBitmapImageRep(data: data),
           let png = rep.representation(using: .png, properties: [:])
        {
            return png
        }
        guard let image = NSImage(data: data),
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff)
        else {
            return nil
        }
        return rep.representation(using: .png, properties: [:])
    }
}

/// Never key, so typing stays in the comment editor while mention suggestions show.
private final class MentionSuggestionPanel: NSPanel {
    init(content: NSView) {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        contentView = content
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Accepts the first click to pick a suggestion even though its panel is never key.
private final class MentionFirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct MentionSuggestionList: View {
    let candidates: [MentionCandidate]
    let isLoading: Bool
    let owner: String
    let highlight: Int
    let width: CGFloat
    let onHover: (Int) -> Void
    let onPick: (MentionCandidate) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(candidates.enumerated()), id: \.element.id) { index, candidate in
                let active = index == highlight
                let handle = candidate.handle(owner: owner)
                Button {
                    onPick(candidate)
                } label: {
                    HStack(spacing: 8) {
                        if candidate.isTeam && candidate.avatarURL == nil {
                            Circle()
                                .fill(Color.primary.opacity(0.08))
                                .frame(width: 18, height: 18)
                                .overlay {
                                    Image(systemName: "person.2.fill")
                                        .font(.system(size: 9))
                                        .foregroundStyle(.secondary)
                                }
                        } else {
                            Avatar(
                                actor: Actor(login: candidate.login, avatarURL: candidate.avatarURL),
                                size: 18
                            )
                        }
                        HStack(spacing: 5) {
                            Text(handle)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(active ? .white : .primary)
                                .lineLimit(1)
                            if let name = candidate.name, !name.isEmpty, name != candidate.login {
                                Text(name)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(active ? Color.white.opacity(0.8) : .secondary)
                                    .lineLimit(1)
                            }
                        }
                        .truncationMode(.tail)
                        Spacer(minLength: 0)
                        if candidate.isTeam {
                            Text("Team")
                                .font(.system(size: 10.5))
                                .foregroundStyle(active ? Color.white.opacity(0.75) : .secondary)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        active ? Color.accentColor : Color.clear,
                        in: RoundedRectangle(cornerRadius: 5)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    if hovering { onHover(index) }
                }
            }
            if isLoading {
                if !candidates.isEmpty {
                    Divider()
                        .padding(.vertical, 2)
                }
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text(candidates.isEmpty ? "Loading people…" : "Loading more…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
            }
        }
        .padding(4)
        .frame(width: width)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color(nsColor: .separatorColor))
        }
    }
}
