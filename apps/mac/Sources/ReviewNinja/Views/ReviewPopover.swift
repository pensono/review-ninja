import ReviewCore
import SwiftUI

/// Finishing a review: the comments it will publish, a summary, and the verdict.
struct ReviewPopover: View {
    let model: PullModel
    let detail: PullDetail
    let onClose: () -> Void
    @State private var confirmDiscard = false
    @FocusState private var focused: Bool

    private var draftKey: String { "review" }
    private var summary: String { model.drafts[draftKey] ?? "" }

    var body: some View {
        let items = pendingComments(detail.threads, order: model.orderedFiles.map(\.path))
        let changed = Set(model.orderedFiles.map(\.path))
        VStack(alignment: .leading, spacing: 0) {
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

            if !items.isEmpty {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(items) { item in
                            PendingRow(model: model, item: item, inDiff: changed.contains(item.thread.path)) {
                                onClose()
                                model.select(.file(item.thread.path), position: .thread(item.thread.id))
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 6)
                }
                .frame(height: min(CGFloat(items.count) * 28 + 6, 222))
            }
            Divider()
            footer(pending: items.count).padding(14)
        }
        .font(.system(size: 13))
        .frame(width: 480)
        .onAppear { focused = true }
    }

    private func footer(pending: Int) -> some View {
        let busy = model.isBusy("review")
        // GitHub rejects a "comment" review that says nothing at all.
        let canComment = pending > 0 || !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(spacing: 10) {
            TextEditor(text: Binding(get: { summary }, set: { model.drafts[draftKey] = $0 }))
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .focused($focused)
                .frame(height: 60)
                .padding(.horizontal, 3)
                .padding(.vertical, 6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .topLeading) {
                    if summary.isEmpty {
                        Text("Leave a summary (optional)")
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .allowsHitTesting(false)
                    }
                }
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)) }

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
                    Button {
                        submit(.comment)
                    } label: {
                        Label("Comment", systemImage: "bubble.left")
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canComment)
                    .help(canComment ? "Submit without a verdict (⌘↩)" : "Write a summary or add a comment first")
                    .modifier(Prominent(isOn: detail.viewerDidAuthor))
                    if !detail.viewerDidAuthor {
                        Button {
                            submit(.approve)
                        } label: {
                            Label("Approve", systemImage: "checkmark")
                        }
                        .buttonStyle(.borderedProminent)
                        .help("Submit, approving these changes")
                    }
                }
            }
            .labelStyle(.titleAndIcon)
            .disabled(busy)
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
                if item.comment.viewerCanDelete && hovering {
                    Button {
                        Task { await model.delete(item.comment) }
                    } label: {
                        Image(systemName: "trash").font(.system(size: 11))
                    }
                    .buttonStyle(.borderless)
                    .help("Delete comment")
                    .disabled(model.isBusy("delete:\(item.comment.id)"))
                }
            }
            .frame(width: 16)
        }
        .padding(.horizontal, 6)
        .frame(height: 28)
        .background(
            hovering && inDiff ? Color.primary.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 6)
        )
        .contentShape(Rectangle())
        .onTapGesture { if inDiff { open() } }
        .onHover { hovering = $0 }
        .help(help)
    }
}
