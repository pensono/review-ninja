import ReviewCore
import SwiftUI

/// Finishing a review: an optional summary and the verdict.
struct ReviewSheet: View {
    let model: PullModel
    let detail: PullDetail
    @Environment(\.dismiss) private var dismiss
    @State private var event: ReviewEvent = .comment
    @State private var confirmDiscard = false
    @FocusState private var focused: Bool

    private var draftKey: String { "review" }
    private var summary: String { model.drafts[draftKey] ?? "" }
    private var pending: Int { detail.pendingCommentCount }

    /// GitHub rejects a "comment" review that says nothing at all.
    private var canSubmit: Bool {
        event != .comment || pending > 0 || !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let busy = model.isBusy("review")
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Finish Your Review").font(.headline)
                Text(pending == 0 ? "No pending comments." : "\(pending) pending \(pending == 1 ? "comment" : "comments") will be posted.")
                    .foregroundStyle(.secondary)
            }

            TextEditor(text: Binding(get: { summary }, set: { model.drafts[draftKey] = $0 }))
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .focused($focused)
                .frame(height: 110)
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

            VStack(spacing: 6) {
                option(.comment, "Comment", "Submit feedback without approving.", "bubble.left", .secondary)
                option(
                    .approve, "Approve",
                    detail.viewerDidAuthor ? "Not available on your own pull request." : "Approve merging these changes.",
                    "checkmark", .diffAdd)
                option(
                    .requestChanges, "Request Changes",
                    detail.viewerDidAuthor
                        ? "Not available on your own pull request." : "Ask for changes before this can merge.",
                    "xmark", .diffDel)
            }

            HStack {
                if detail.pendingReviewID != nil {
                    Button("Discard Review…", role: .destructive) { confirmDiscard = true }
                        .disabled(busy)
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Submit Review") {
                    Task {
                        if await model.submitReview(event, body: summary.trimmingCharacters(in: .whitespacesAndNewlines)) {
                            model.drafts[draftKey] = nil
                            dismiss()
                        }
                    }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(!canSubmit || busy)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear { focused = true }
        .confirmationDialog(
            "Discard your pending review?", isPresented: $confirmDiscard
        ) {
            Button("Discard \(pending) \(pending == 1 ? "Comment" : "Comments")", role: .destructive) {
                Task {
                    if await model.discardReview() { dismiss() }
                }
            }
        } message: {
            Text("Your unsubmitted comments on this pull request will be deleted. This cannot be undone.")
        }
    }

    private func option(_ value: ReviewEvent, _ title: String, _ subtitle: String, _ symbol: String, _ color: Color)
        -> some View
    {
        let available = value == .comment || !detail.viewerDidAuthor
        let selected = event == value
        return Button {
            event = value
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).foregroundStyle(color).frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).fontWeight(.medium)
                    Text(subtitle).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                selected ? Color.accentColor.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 8)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(selected ? Color.accentColor : Color(nsColor: .separatorColor))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!available)
        .opacity(available ? 1 : 0.5)
    }
}
