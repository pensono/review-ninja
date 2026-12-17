import ReviewCore
import SwiftUI

struct Avatar: View {
    let actor: Actor?
    var size: CGFloat = 20
    /// For a dark mark on a clear ground, which would vanish against dark mode's backgrounds.
    var invertsInDark = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        AsyncImage(url: actor?.avatarURL) { image in
            if invertsInDark && colorScheme == .dark {
                image.resizable().interpolation(.high).colorInvert()
            } else {
                image.resizable().interpolation(.high)
            }
        } placeholder: {
            Circle().fill(.quaternary)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}

struct Badge: View {
    let text: String
    var color: Color = .secondary

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
    }
}

/// A box for writing a comment, with the choice of adding it to a review, posting it now, or sending it to Cursor.
struct Composer: View {
    let model: PullModel
    /// Unsent text is kept under this key, so it survives the box scrolling out of view.
    let draftKey: String
    let placeholder: String
    /// Names the action in flight, for showing progress.
    let busyID: String
    let onSubmit: (_ publish: Bool) -> Void
    let onCancel: () -> Void
    /// When set, "Send to Cursor" becomes the primary action (⌘↩).
    var onSendToCursor: (() -> Void)? = nil
    /// Whether GitHub comment actions are available alongside Cursor.
    var canPostToGitHub: Bool = true

    private var hasPendingReview: Bool { model.detail?.pendingReviewID != nil }
    private var startsReview: Bool { model.commentsStartReview }
    private var text: String { model.drafts[draftKey] ?? "" }
    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var shortcutHint: String {
        if onSendToCursor != nil { return "⌘↩ to send to Grok Build" }
        return hasPendingReview ? "⌘↩ to add" : startsReview ? "⌘↩ to start a review" : "⌘↩ to comment"
    }

    var body: some View {
        let busy = model.isBusy(busyID)
        VStack(alignment: .leading, spacing: 8) {
            MentionTextEditor(
                text: Binding(get: { text }, set: { model.drafts[draftKey] = $0 }),
                model: model,
                placeholder: placeholder,
                height: 84,
                disabled: busy,
                autoFocus: true,
                onCancel: onCancel
            )

            HStack(spacing: 8) {
                Text(shortcutHint)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Cancel", action: onCancel)
                if let onSendToCursor {
                    if canPostToGitHub {
                        let githubLabel = hasPendingReview ? "Add to Review" : startsReview ? "Start Review" : "Comment"
                        let githubPublish = !hasPendingReview && !startsReview
                        Button(githubLabel) { onSubmit(githubPublish) }
                            .keyboardShortcut(.return, modifiers: [.command, .shift])
                            .help("\(githubLabel) on GitHub (⇧⌘↩)")
                            .disabled(isEmpty || busy)
                    }
                    Button("Send to Grok Build", action: onSendToCursor)
                        .keyboardShortcut(.return, modifiers: .command)
                        .buttonStyle(.borderedProminent)
                        .disabled(isEmpty || busy)
                } else if hasPendingReview {
                    // Comments can only join a review that is under way; otherwise the setting picks what ⌘↩ does.
                    Button("Add to Review") { onSubmit(false) }
                        .keyboardShortcut(.return, modifiers: .command)
                        .buttonStyle(.borderedProminent)
                        .disabled(isEmpty || busy)
                } else {
                    Button(startsReview ? "Comment" : "Start Review") { onSubmit(startsReview) }
                        .keyboardShortcut(.return, modifiers: [.command, .shift])
                        .help(startsReview ? "Post this comment now (⇧⌘↩)" : "Start a review with this comment (⇧⌘↩)")
                        .disabled(isEmpty || busy)
                    Button(startsReview ? "Start Review" : "Comment") { onSubmit(!startsReview) }
                        .keyboardShortcut(.return, modifiers: .command)
                        .buttonStyle(.borderedProminent)
                        .disabled(isEmpty || busy)
                }
            }
            .controlSize(.small)
        }
    }
}

/// A box for commenting on the whole pull request; it stays open for the next comment.
struct PullCommentBox: View {
    let model: PullModel

    @State private var focused = false

    private var text: String { model.drafts["comment"] ?? "" }
    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        let busy = model.isBusy("comment")
        VStack(alignment: .leading, spacing: 8) {
            MentionTextEditor(
                text: Binding(get: { text }, set: { model.drafts["comment"] = $0 }),
                model: model,
                placeholder: "Leave a comment",
                height: 84,
                disabled: busy,
                onFocusChange: { focused = $0 }
            )

            HStack(spacing: 8) {
                Text("⌘↩ to comment").font(.caption).foregroundStyle(.tertiary)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Comment") { Task { await model.comment() } }
                    .keyboardShortcut(focused ? KeyboardShortcut(.return, modifiers: .command) : nil)
                    .buttonStyle(.borderedProminent)
                    .disabled(isEmpty || busy)
            }
            .controlSize(.small)
        }
    }
}

/// Inline editor for modifying an existing comment authored by the viewer.
struct CommentEditBox: View {
    let model: PullModel
    let initialBody: String
    let onSave: (String) async -> Bool
    let onCancel: () -> Void

    @State private var text: String
    @State private var saving = false
    @State private var focused = false

    init(
        model: PullModel,
        initialBody: String,
        onSave: @escaping (String) async -> Bool,
        onCancel: @escaping () -> Void
    ) {
        self.model = model
        self.initialBody = initialBody
        self.onSave = onSave
        self.onCancel = onCancel
        _text = State(initialValue: initialBody)
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { !trimmed.isEmpty && text != initialBody && !saving }

    private func submit() {
        guard canSave else { return }
        saving = true
        let next = text
        Task {
            let ok = await onSave(next)
            saving = false
            if ok { onCancel() }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MentionTextEditor(
                text: $text,
                model: model,
                placeholder: "Edit comment",
                height: 84,
                disabled: saving,
                autoFocus: true,
                onCancel: { if !saving { onCancel() } },
                onFocusChange: { focused = $0 }
            )
            HStack(spacing: 8) {
                Text("⌘↩ to save").font(.caption).foregroundStyle(.tertiary)
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(saving)
                Button("Save", action: submit)
                    .keyboardShortcut(focused ? KeyboardShortcut(.return, modifiers: .command) : nil)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSave)
            }
            .controlSize(.small)
        }
        .padding(.top, 4)
    }
}

/// Builds a concise, editable Markdown blockquote prefix for replying to a timeline comment.
func quoteReplyPrefix(for body: String) -> String {
    let nonEmpty = body
        .replacingOccurrences(of: "\r\n", with: "\n")
        .components(separatedBy: "\n")
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
    let unquoted = nonEmpty.filter { !$0.hasPrefix(">") }
    let lines = unquoted.isEmpty ? nonEmpty : unquoted
    guard !lines.isEmpty else { return "" }
    var quoted: [String] = []
    var chars = 0
    for line in lines.prefix(3) {
        let remaining = 220 - chars
        guard remaining > 0 else { break }
        if line.count > remaining {
            quoted.append("> \(line.prefix(remaining))…")
            chars = 220
            break
        }
        quoted.append("> \(line)")
        chars += line.count
    }
    if lines.count > 3 && chars < 220, let last = quoted.last, !last.hasSuffix("…") {
        quoted[quoted.count - 1] = last + "…"
    }
    return quoted.joined(separator: "\n") + "\n\n"
}

/// Inline composer for quote-replying to a top-level timeline comment or review body.
struct CommentReplyBox: View {
    let model: PullModel
    let draftKey: String
    let placeholder: String
    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    @State private var focused = false

    private var text: String { model.drafts[draftKey] ?? "" }
    private var canSend: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func submit() {
        guard canSend else { return }
        let body = text
        model.drafts[draftKey] = nil
        onSubmit(body)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MentionTextEditor(
                text: Binding(get: { text }, set: { model.drafts[draftKey] = $0 }),
                model: model,
                placeholder: placeholder,
                height: 84,
                autoFocus: true,
                onCancel: onCancel,
                onFocusChange: { focused = $0 }
            )
            HStack(spacing: 8) {
                Text("⌘↩ to reply").font(.caption).foregroundStyle(.tertiary)
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Reply", action: submit)
                    .keyboardShortcut(focused ? KeyboardShortcut(.return, modifiers: .command) : nil)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSend)
            }
            .controlSize(.small)
        }
    }
}

/// Shared by thread cards and the timeline.
struct CommentActions: View {
    let model: PullModel
    let id: String
    let visible: Bool
    var onReply: (() -> Void)? = nil
    let onEdit: (() -> Void)?
    let deleteKind: CommentKind?
    /// Nil when reactions are unavailable or the expanded reaction bar already has a picker.
    let pickerReactions: [ReactionGroup]?

    var body: some View {
        if !model.isSession && (onReply != nil || onEdit != nil || deleteKind != nil || pickerReactions != nil) {
            let deleting = model.isDeletingComment(id)
            HStack(spacing: 2) {
                if let onReply {
                    CommentActionButton(symbol: "arrowshape.turn.up.left", label: "Reply", action: onReply)
                        .opacity(visible && !deleting ? 1 : 0)
                }
                if let onEdit {
                    CommentActionButton(symbol: "pencil", label: "Edit comment", action: onEdit)
                        .opacity(visible && !deleting ? 1 : 0)
                }
                if deleting {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 20, height: 20)
                        .accessibilityLabel("Deleting comment")
                } else if let deleteKind {
                    CommentActionButton(symbol: "trash", label: "Delete comment") {
                        Task { await model.deleteComment(id: id, kind: deleteKind) }
                    }
                    .opacity(visible ? 1 : 0)
                }
                if let pickerReactions {
                    AddReactionButton(reactions: pickerReactions, borderless: true, visible: visible && !deleting) {
                        content, reacted in
                        model.setReaction(subjectID: id, content: content, reacted)
                    }
                }
            }
            .allowsHitTesting(!deleting)
        }
    }
}

extension CommentActions {
    init(
        model: PullModel,
        comment: ReviewComment,
        visible: Bool,
        onReply: (() -> Void)? = nil,
        onEdit: @escaping () -> Void
    ) {
        self.init(
            model: model, id: comment.id, visible: visible,
            onReply: onReply,
            onEdit: comment.viewerCanUpdate && !comment.isSending ? onEdit : nil,
            deleteKind: comment.viewerCanDelete && !comment.isSending ? .reviewComment : nil,
            pickerReactions: comment.viewerCanReact && !comment.isSending && comment.reactions.isEmpty ? [] : nil)
    }
}

private struct CommentView: View {
    let comment: ReviewComment
    let model: PullModel
    @State private var hovering = false
    @State private var editing = false

    var body: some View {
        let deleting = model.isDeletingComment(comment.id)
        HStack(alignment: .top, spacing: 10) {
            Avatar(actor: comment.author, invertsInDark: comment.author?.login == codexLogin)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(comment.author?.login ?? "ghost").fontWeight(.semibold)
                    if comment.isSending {
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini)
                            Text("Posting…")
                        }
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    } else {
                        Ago(comment.createdAt)
                            .foregroundStyle(.tertiary)
                            .help(comment.createdAt.formatted(date: .abbreviated, time: .shortened))
                    }
                    if comment.isPending { Badge(text: "Pending", color: .warning) }
                    Spacer()
                    if !editing || deleting {
                        CommentActions(model: model, comment: comment, visible: hovering) {
                            editing = true
                        }
                    }
                }
                .frame(height: 20)
                if editing && !deleting {
                    CommentEditBox(
                        model: model,
                        initialBody: comment.body,
                        onSave: { body in
                            await model.updateComment(id: comment.id, kind: .reviewComment, body: body)
                        },
                        onCancel: { editing = false }
                    )
                } else if !deleting {
                    MarkdownView(source: comment.body)
                        .opacity(comment.isSending ? 0.72 : 1)
                }
                if !deleting && !comment.reactions.isEmpty {
                    ReactionsBar(
                        reactions: comment.reactions,
                        canReact: comment.viewerCanReact && !comment.isSending && !model.isSession,
                        onToggle: { content, reacted in
                            model.setReaction(subjectID: comment.id, content: content, reacted)
                        })
                        .padding(.top, 4)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .onHover { hovering = $0 }
    }
}

/// Controls and visual state for a comment card displayed in a draggable floating window over the diff.
struct FloatingChrome {
    var active: Bool
    var onDragStart: () -> Void
    var onDragDelta: (CGSize) -> Void
    var onDragEnd: () -> Void
    var onResetPosition: () -> Void
}

/// A title bar that drags its floating comment window using screen coordinates so moving the window never jitters.
private struct FloatingDragArea: ViewModifier {
    private enum CursorState { case none, open, closed }

    let floating: FloatingChrome?
    @State private var dragStartScreen: NSPoint?
    @State private var hovering = false
    @State private var cursorState: CursorState = .none

    private func syncCursor(hovering: Bool, dragging: Bool) {
        let desired: CursorState = dragging ? .closed : (hovering ? .open : .none)
        if desired == cursorState {
            if desired == .closed { NSCursor.closedHand.set() }
            return
        }
        if cursorState != .none { NSCursor.pop() }
        switch desired {
        case .none: break
        case .open: NSCursor.openHand.push()
        case .closed: NSCursor.closedHand.push()
        }
        cursorState = desired
    }

    func body(content: Content) -> some View {
        if let floating {
            content
                .contentShape(Rectangle())
                .onHover { inside in
                    hovering = inside
                    syncCursor(hovering: inside, dragging: dragStartScreen != nil)
                }
                .onDisappear {
                    hovering = false
                    dragStartScreen = nil
                    syncCursor(hovering: false, dragging: false)
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            let current = NSEvent.mouseLocation
                            if let start = dragStartScreen {
                                syncCursor(hovering: hovering, dragging: true)
                                let dx = current.x - start.x
                                let dy = -(current.y - start.y)
                                if abs(dx) > 0.5 || abs(dy) > 0.5 {
                                    floating.onDragDelta(CGSize(width: dx, height: dy))
                                }
                            } else if NSApp.currentEvent?.clickCount == 2 {
                                floating.onResetPosition()
                            } else {
                                dragStartScreen = current
                                syncCursor(hovering: hovering, dragging: true)
                                floating.onDragStart()
                            }
                        }
                        .onEnded { _ in
                            let wasDragging = dragStartScreen != nil
                            dragStartScreen = nil
                            syncCursor(hovering: hovering, dragging: false)
                            if wasDragging { floating.onDragEnd() }
                        }
                )
        } else {
            content
        }
    }
}

/// A conversation on a line or file: its comments, a reply box, and resolving.
struct ThreadCard: View {
    let thread: ReviewThread
    let model: PullModel
    /// Shows where the thread belongs, for threads listed away from their code.
    var location: String?
    /// Always shows its comments, with no header: whoever shows it says where and what it is.
    var alwaysExpanded = false
    /// Non-nil when displayed as a draggable floating window over the diff.
    var floating: FloatingChrome? = nil

    @State private var commentsHeight: CGFloat = 0

    private var expanded: Bool { alwaysExpanded || floating != nil || model.isExpanded(thread) }
    private var draftKey: String { "reply:\(thread.id)" }

    var body: some View {
        Group {
            if expanded { full } else { collapsed }
        }
        .font(.system(size: 13))
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(
                    floating?.active == true ? Color.accentColor.opacity(0.65) : Color(nsColor: .separatorColor),
                    lineWidth: 1)
        }
        .environment(\.openPull, { model.openPull($0) })
        .environment(\.pullRepo, model.isSession ? nil : model.ref.repoRef)
    }

    private var collapsed: some View {
        Button {
            model.threadExpanded[thread.id] = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                if thread.isResolved {
                    SlowSwap(slow: model.isSlow(.resolved(threadID: thread.id, true))) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color.diffAdd)
                    }
                    Text("Resolved").fontWeight(.medium)
                } else {
                    Image(systemName: "text.bubble").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tint)
                }
                if let first = thread.comments.first {
                    Text("\(first.author?.login ?? "ghost"): \(Markdown.excerpt(first.body))")
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if thread.comments.count > 1 {
                    Text("\(thread.comments.count) comments").foregroundStyle(.tertiary)
                }
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var showsFooter: Bool {
        model.replyingTo.contains(thread.id) || thread.viewerCanReply
            || (thread.isResolved ? thread.viewerCanUnresolve : thread.viewerCanResolve)
    }

    private var commentsList: some View {
        VStack(spacing: 0) {
            ForEach(Array(thread.comments.enumerated()), id: \.element.id) { index, comment in
                if index > 0 { Divider() }
                CommentView(comment: comment, model: model)
            }
        }
    }

    private var full: some View {
        VStack(spacing: 0) {
            if !alwaysExpanded {
                header
                Divider()
            }

            let measuredComments = commentsList
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                    if height > 0, abs(commentsHeight - height) > 1 {
                        commentsHeight = height
                    }
                }
            if floating != nil, commentsHeight > 360 {
                ScrollView {
                    measuredComments
                }
                .frame(height: 360)
            } else {
                measuredComments
            }

            if showsFooter {
                Divider()
                footer
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
        }
    }

    private var header: some View {
        Group {
            if let floating {
                ZStack {
                    Capsule()
                        .fill(Color.secondary.opacity(floating.active ? 0.45 : 0.28))
                        .frame(width: 28, height: 3)
                        .allowsHitTesting(false)

                    HStack(spacing: 6) {
                        if thread.isFileLevel {
                            Text("Whole file").fontWeight(.medium)
                        }
                        if thread.isOutdated { Badge(text: "Outdated") }
                        if thread.isResolved {
                            Label("Resolved", systemImage: "checkmark")
                                .foregroundStyle(Color.diffAdd)
                        }
                        Spacer()
                        Button("Hide") {
                            model.threadExpanded[thread.id] = false
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 10)
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(height: 26)
                .background(Color.panel)
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8))
                .modifier(FloatingDragArea(floating: floating))
            } else {
                HStack(spacing: 6) {
                    if let location { Text(location).font(.system(size: 11, design: .monospaced)).lineLimit(1) }
                    if thread.isOutdated { Badge(text: "Outdated") }
                    Spacer()
                    Button {
                        model.threadExpanded[thread.id] = false
                    } label: {
                        if thread.isResolved {
                            Label("Resolved · Hide", systemImage: "checkmark")
                        } else {
                            Text("Hide")
                        }
                    }
                    .buttonStyle(.plain)
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .frame(height: 28)
            }
        }
    }

    @ViewBuilder private var footer: some View {
        if model.replyingTo.contains(thread.id) {
            Composer(
                model: model, draftKey: draftKey, placeholder: "Reply…", busyID: draftKey,
                onSubmit: { publish in Task { await model.reply(to: thread, publish: publish) } },
                onCancel: { model.replyingTo.remove(thread.id) })
        } else {
            HStack(spacing: 8) {
                if thread.viewerCanReply {
                    Button {
                        model.replyingTo.insert(thread.id)
                    } label: {
                        Text("Reply…")
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)) }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Spacer()
                }
                if thread.isResolved ? thread.viewerCanUnresolve : thread.viewerCanResolve {
                    if model.isSlow(.resolved(threadID: thread.id, true)) { ProgressView().controlSize(.small) }
                    Button(thread.isResolved ? "Unresolve" : "Resolve") {
                        model.setResolved(thread, !thread.isResolved)
                    }
                }
            }
        }
    }
}

/// The box for a new comment on a line, a range of lines, or the whole file.
struct NewCommentCard: View {
    let model: PullModel
    let placement: ComposerPlacement
    let diff: FileDiff
    var floating: FloatingChrome? = nil

    private var cursorSession: CursorSession? { model.cursorSession }
    private var canPostToGitHub: Bool { model.canPostToGitHub(placement, in: diff) }

    private var target: String {
        let prefix = cursorSession != nil ? "Reply on" : "Commenting on"
        guard case .line(let anchor) = placement else { return "\(prefix) this file" }
        let line = { (index: Int) -> Int? in
            guard diff.rows.indices.contains(index) else { return nil }
            return anchor.side == .left ? diff.rows[index].oldLine : diff.rows[index].newLine
        }
        guard let end = line(anchor.rowIndex) else { return prefix }
        if let start = line(anchor.startRowIndex), start != end { return "\(prefix) lines \(start)–\(end)" }
        return "\(prefix) line \(end)"
    }

    private var floatingTitle: String {
        if cursorSession != nil {
            return placement == .file ? "Reply on file" : "Reply"
        }
        return placement == .file ? "Comment on file" : "New comment"
    }

    var body: some View {
        Group {
            if let floating {
                VStack(spacing: 0) {
                    ZStack {
                        Capsule()
                            .fill(Color.secondary.opacity(floating.active ? 0.45 : 0.28))
                            .frame(width: 28, height: 3)
                            .allowsHitTesting(false)

                        HStack(spacing: 6) {
                            Text(floatingTitle)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if let cursorSession {
                                Text("·").font(.system(size: 11)).foregroundStyle(.quaternary)
                                Text(cursorSession.name)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button {
                                model.closeComposer()
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .medium))
                            }
                            .buttonStyle(.plain)
                            .help("Cancel (Esc)")
                            .accessibilityLabel("Close comment composer")
                        }
                        .padding(.horizontal, 10)
                    }
                    .foregroundStyle(.secondary)
                    .frame(height: 26)
                    .background(Color.panel)
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8))
                    .modifier(FloatingDragArea(floating: floating))
                    Divider()
                    Composer(
                        model: model,
                        draftKey: model.newCommentDraftKey,
                        placeholder: cursorSession != nil ? "Send a reply to Grok Build" : "Leave a comment",
                        busyID: "composer",
                        onSubmit: { publish in Task { await model.submitNewComment(publish: publish) } },
                        onCancel: { model.closeComposer() },
                        onSendToCursor: cursorSession != nil ? { Task { await model.submitToCursor() } } : nil,
                        canPostToGitHub: canPostToGitHub)
                    .padding(12)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text(target).font(.system(size: 11)).foregroundStyle(.secondary)
                        if let cursorSession {
                            Text("·").font(.system(size: 11)).foregroundStyle(.quaternary)
                            Text(cursorSession.name)
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    Composer(
                        model: model,
                        draftKey: model.newCommentDraftKey,
                        placeholder: cursorSession != nil ? "Send a reply to Grok Build" : "Leave a comment",
                        busyID: "composer",
                        onSubmit: { publish in Task { await model.submitNewComment(publish: publish) } },
                        onCancel: { model.closeComposer() },
                        onSendToCursor: cursorSession != nil ? { Task { await model.submitToCursor() } } : nil,
                        canPostToGitHub: canPostToGitHub)
                }
                .padding(12)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(
                    floating?.active == true ? Color.accentColor.opacity(0.65) : Color(nsColor: .separatorColor),
                    lineWidth: 1)
        }
    }
}

/// What a non-code row of the diff shows.
/// Two columns side by side, the first taking `ratio` of the width, as tall as the taller one.
struct SplitColumns: Layout {
    var ratio: CGFloat

    private func widths(_ total: CGFloat) -> [CGFloat] {
        let left = (total * ratio).rounded(.down)
        return [left, total - left]
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let total = proposal.width ?? 0
        let height = zip(subviews, widths(total))
            .map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }
            .max() ?? 0
        return CGSize(width: total, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths(bounds.width)) {
            subview.place(
                at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width
        }
    }
}

struct HostedRowContent: View {
    let item: DisplayItem
    let model: PullModel
    let mode: ViewMode
    /// The share of the width the left half of split view takes.
    let split: CGFloat
    let diff: FileDiff

    var body: some View {
        switch item {
        case .fold(let id, let count):
            band {
                Button {
                    model.expandFold(id)
                } label: {
                    Label("Show \(count) unchanged lines", systemImage: "arrow.up.and.down")
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        case .gap(_, let count):
            band {
                Text(count.map { "\($0) lines not shown" } ?? "More of the file is not shown")
                    .foregroundStyle(.tertiary)
            }
        case .thread(let thread, let detached):
            aside(side: thread.side, detached: detached) {
                ThreadCard(thread: thread, model: model, location: detached && thread.isFileLevel ? "Whole file" : nil)
            }
        case .composer(let placement):
            let side: DiffSide = if case .line(let anchor) = placement { anchor.side } else { .right }
            aside(side: side, detached: placement == .file) {
                NewCommentCard(model: model, placement: placement, diff: diff)
            }
        case .line, .pair:
            EmptyView()
        }
    }

    private var edges: some View {
        VStack(spacing: 0) {
            Divider()
            Spacer(minLength: 0)
            Divider()
        }
    }

    private func band(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .font(.system(size: 12))
            .padding(.leading, Theme.gutterWidth(.unified))
            .frame(maxWidth: .infinity, minHeight: Theme.bandHeight, maxHeight: Theme.bandHeight, alignment: .leading)
            .background(Color.panel)
            .overlay { edges }
    }

    /// Places a card beside the code column, on the correct half in split view.
    @ViewBuilder
    private func aside(side: DiffSide, detached: Bool, @ViewBuilder _ content: () -> some View) -> some View {
        let card = content().frame(maxWidth: 760, alignment: .leading)
        Group {
            if mode == .split && !detached {
                SplitColumns(ratio: split) {
                    Group {
                        if side == .left { card } else { Color.clear.frame(height: 1) }
                    }
                    .padding(.leading, Theme.gutterWidth(.split))
                    .padding(.trailing, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Group {
                        if side == .right { card } else { Color.clear.frame(height: 1) }
                    }
                    .padding(.leading, Theme.gutterWidth(.split))
                    .padding(.trailing, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                card
                    .padding(.leading, Theme.gutterWidth(.unified))
                    .padding(.trailing, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 8)
        .background(Color.panel)
        .overlay { edges }
    }
}
