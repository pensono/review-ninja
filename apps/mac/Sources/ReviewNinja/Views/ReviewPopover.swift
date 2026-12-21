import ReviewCore
import SwiftUI

/// Finishing a review: the comments it will publish, a summary, and the verdict.
struct ReviewPopover: View {
    let model: PullModel
    let detail: PullDetail
    var embedded = false
    let onClose: () -> Void
    @State private var confirmDiscard = false

    private var draftKey: String { "review" }
    private var summary: String { model.drafts[draftKey] ?? "" }

    var body: some View {
        let items = pendingComments(detail.threads, order: model.orderedFiles.map(\.path))
        let changed = Set(model.orderedFiles.map(\.path))
        VStack(alignment: .leading, spacing: 0) {
            if embedded {
                Text(detail.viewerHasReviewed ? "Change your review" : "Leave a review")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                    .padding(.bottom, items.isEmpty ? 0 : 4)
            } else {
                Text(
                    items.isEmpty
                        ? "No pending comments. Select lines and press C to add one."
                        : "\(items.count) pending \(items.count == 1 ? "comment" : "comments") will be posted"
                )
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, items.isEmpty ? 12 : 4)
            }

            if !items.isEmpty {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(items) { item in
                            PendingRow(model: model, item: item, inDiff: changed.contains(item.thread.path)) {
                                onClose()
                                model.openThread(path: item.thread.path, id: item.thread.id)
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 6)
                }
                .frame(height: min(CGFloat(items.count) * 28 + 6, 222))
            }
            if !embedded { Divider() }
            footer(pending: items.count)
                .padding(.horizontal, 14)
                .padding(.top, embedded ? 8 : 14)
                .padding(.bottom, 14)
        }
        .font(.system(size: 13))
        .frame(width: embedded ? nil : 480)
        .frame(maxWidth: embedded ? .infinity : nil, alignment: .leading)
    }

    private func footer(pending: Int) -> some View {
        let busy = model.isBusy("review")
        // GitHub rejects a "comment" review that says nothing at all.
        let canComment = pending > 0 || !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(spacing: 10) {
            MentionTextEditor(
                text: Binding(get: { summary }, set: { model.drafts[draftKey] = $0 }),
                model: model,
                placeholder: "Leave a summary (optional)",
                height: embedded ? 48 : 60,
                disabled: busy,
                autoFocus: !embedded,
                showFocusRing: false,
                onSubmit: { primarySubmit(canComment: canComment) }
            )

            HStack {
                if confirmDiscard {
                    Text("Delete all pending comments?").foregroundStyle(.secondary)
                    Spacer()
                    Button("Keep") { confirmDiscard = false }
                    Button("Discard \(pending) \(pending == 1 ? "Comment" : "Comments")", role: .destructive) {
                        Task {
                            if await model.discardReview() { onClose() }
                        }
                    }
                    .disabled(busy)
                } else {
                    if detail.pendingReviewID != nil {
                        Button("Discard…") { confirmDiscard = true }
                            .buttonStyle(.borderless)
                            .disabled(busy)
                    }
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    // GitHub does not let authors approve or block their own pull request.
                    if !detail.viewerDidAuthor {
                        Button {
                            submit(.requestChanges)
                        } label: {
                            Label("Request Changes", systemImage: "xmark").foregroundStyle(Color.diffDel)
                        }
                        .help("Submit, asking for changes before this can merge")
                    }
                    commentButton(canComment: canComment)
                    if !detail.viewerDidAuthor {
                        approveButton
                    }
                }
            }
            .labelStyle(.titleAndIcon)
            .disabled(busy)
        }
    }

    @ViewBuilder
    private func commentButton(canComment: Bool) -> some View {
        let button = Button {
            submit(.comment)
        } label: {
            Label("Comment", systemImage: "bubble.left")
        }
        .disabled(!canComment)
        .help(
            canComment
                ? (detail.viewerDidAuthor && !embedded
                    ? "Submit without a verdict (⌃↩ / ⌘↩)"
                    : "Submit without a verdict")
                : "Write a summary or add a comment first"
        )
        .modifier(Prominent(isOn: detail.viewerDidAuthor))

        if detail.viewerDidAuthor && !embedded {
            button.keyboardShortcut(.return, modifiers: .command)
        } else {
            button
        }
    }

    @ViewBuilder
    private var approveButton: some View {
        let button = Button {
            submit(.approve)
        } label: {
            Label("Approve", systemImage: "checkmark")
        }
        .modifier(Prominent(isOn: !embedded))
        .help("Submit, approving these changes (⌃↩ / ⌘↩)")

        if embedded {
            button
        } else {
            button.keyboardShortcut(.return, modifiers: .command)
        }
    }

    private func primarySubmit(canComment: Bool) {
        guard !model.isBusy("review") else { return }
        if detail.viewerDidAuthor {
            if canComment { submit(.comment) }
        } else {
            submit(.approve)
        }
    }

    private func submit(_ event: ReviewEvent) {
        Task {
            if await model.submitReview(event, body: summary.trimmingCharacters(in: .whitespacesAndNewlines)) {
                model.drafts[draftKey] = nil
                onClose()
            }
        }
    }
}

private struct Prominent: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        if isOn { content.buttonStyle(.borderedProminent) } else { content }
    }
}
/// One pending comment on a line: what it says, and where.
private struct PendingRow: View {
    let model: PullModel
    let item: PendingComment
    /// False when the file is no longer part of the pull request.
    let inDiff: Bool
    let open: () -> Void
    @State private var hovering = false

    private static let placeFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    private static let placeCharWidth = ("0" as NSString).size(withAttributes: [.font: placeFont]).width

    private var suffix: String {
        let thread = item.thread
        if !inDiff { return " · not in diff" }
        if thread.isFileLevel { return "" }
        guard let line = thread.line else { return " · outdated" }
        if let start = thread.startLine, start != line { return ":\(start)–\(line)" }
        return ":\(line)"
    }

    private var help: String {
        let place = "\(item.thread.path) · \(inDiff ? threadPlace(item.thread) : "no longer changed")"
        return item.replyTo.map { "\(place)\nReply to \($0)" } ?? place
    }

    var body: some View {
        let canOpen = inDiff && !model.isDeletingComment(item.comment.id)
        HStack(spacing: 8) {
            Image(systemName: item.replyTo == nil ? "bubble.left" : "arrow.turn.down.right")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .frame(width: 14)
            Text(Markdown.excerpt(item.comment.body))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            let name = (item.thread.path as NSString).lastPathComponent
            HStack(spacing: 0) {
                Text(name).lineLimit(1)
                Text(suffix).fixedSize()
            }
            .font(Font(Self.placeFont))
            .foregroundStyle(.tertiary)
            .frame(width: min(200, ceil(CGFloat(name.count + suffix.count) * Self.placeCharWidth) + 2), alignment: .trailing)
            ZStack {
                if item.comment.viewerCanDelete && !item.comment.isSending {
                    CommentActions(
                        model: model, id: item.comment.id, visible: hovering,
                        onEdit: nil, deleteKind: .reviewComment, pickerReactions: nil)
                }
            }
            .frame(width: 20)
        }
        .padding(.horizontal, 6)
        .frame(height: 28)
        .background(
            hovering && canOpen ? Color.primary.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 6)
        )
        .contentShape(Rectangle())
        .onTapGesture { if canOpen { open() } }
        .onHover { hovering = $0 }
        .help(help)
    }
}
