import ReviewCore
import SwiftUI

/// The button at the end of the toolbar: finishing a review, the viewer's approval, or merging their own
/// pull request. Each opens its popover, and so does R.
struct HeaderActionButton: View {
    let app: AppModel
    let model: PullModel

    var body: some View {
        let detail = model.detail
        let action = detail?.headerAction ?? .review(update: false)
        let conflicted = model.mergeOptions?.status == .dirty
        styled(
            Button {
                app.showReview.toggle()
            } label: {
                label(action, pending: detail?.pendingCommentCount ?? 0, conflicted: conflicted)
            },
            action: action, conflicted: conflicted
        )
        .disabled(detail == nil)
        .task(id: detail?.headOid) {
            if action == .merge { await model.loadMergeOptions() }
        }
        .popover(
            isPresented: Binding(get: { app.showReview && detail != nil }, set: { app.showReview = $0 }),
            arrowEdge: .bottom
        ) {
            if let detail {
                if action == .merge {
                    MergePopover(model: model, detail: detail) { app.showReview = false }
                } else {
                    ReviewPopover(model: model, detail: detail) { app.showReview = false }
                }
            }
        }
    }

    @ViewBuilder private func label(_ action: HeaderAction, pending: Int, conflicted: Bool) -> some View {
        switch action {
        case .review(let update):
            let verb = update ? "Update" : "Submit"
            Text(pending > 0 ? "\(verb) Review (\(pending))" : "\(verb) Review").help("\(verb) your review (R)")
        case .approved:
            Label {
                Text("Approved")
            } icon: {
                Image(systemName: "checkmark").foregroundStyle(Color.diffAdd)
            }
            .labelStyle(.titleAndIcon)
            .help("You approved this. Review it again (R)")
        case .merge:
            if conflicted {
                Text("Merge Conflicts").help("This branch has conflicts to resolve first (R)")
            } else {
                Text("Merge").help("Merge this pull request (R)")
            }
        case .merged:
            let verb = model.detail?.viewerHasReviewed == true ? "Update" : "Submit"
            Text("Merged").help("This has merged. \(verb) a review anyway (R)")
        }
    }

    @ViewBuilder private func styled(_ button: some View, action: HeaderAction, conflicted: Bool) -> some View {
        switch action {
        case .review: button.buttonStyle(.borderedProminent)
        case .approved: button
        case .merge: button.buttonStyle(.borderedProminent).tint(conflicted ? .warning : .merge)
        case .merged: button.buttonStyle(.borderedProminent).tint(.merged)
        }
    }
}

/// Closing or reopening a pull request, and making it a draft or ready for review, as far as the viewer may.
struct PullStateButtons: View {
    let app: AppModel
    let pull: PullSummary

    var body: some View {
        let changes = pull.stateChanges
        Group {
            if let draft = changes.draft {
                Button(draft ? "Convert to Draft" : "Mark Ready for Review") { app.setDraft(pull, draft) }
            }
            if let closed = changes.closed {
                Button(closed ? "Close Pull Request" : "Reopen Pull Request") { app.setClosed(pull, closed) }
            }
        }
        .disabled(app.pull?.ref == pull.ref && app.pull?.isBusy("state") == true)
    }

    static func available(_ pull: PullSummary?) -> Bool {
        guard let changes = pull?.stateChanges else { return false }
        return changes.draft != nil || changes.closed != nil
    }
}

/// Merging the viewer's own pull request: whether GitHub would merge it now, how, and, for those allowed,
/// merging past the base branch's rules.
struct MergePopover: View {
    let model: PullModel
    let detail: PullDetail
    let onClose: () -> Void
    @State private var method: MergeMethod?
    @State private var bypass = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let options = model.mergeOptions {
                content(options)
            } else if let error = model.mergeOptionsError {
                status("exclamationmark.triangle.fill", .orange, "Could not check whether this can merge", error)
                HStack {
                    Spacer()
                    Button("Try Again") { Task { await model.loadMergeOptions() } }
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking whether this can merge…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            }
        }
        .font(.system(size: 13))
        .padding(14)
        .frame(width: 380)
        .task { await model.loadMergeOptions() }
    }

    @ViewBuilder private func content(_ options: MergeOptions) -> some View {
        let readiness =
            options.methods.isEmpty
            ? .blocked("The repository allows no merge method for this branch.")
            : mergeReadiness(
                status: options.status, isDraft: detail.summary.isDraft, decision: detail.summary.reviewDecision,
                canBypass: options.canBypass)
        let chosen = method ?? options.initialMethod
        let busy = model.isBusy("merge")

        switch readiness {
        case .ready(let note):
            status("checkmark.circle.fill", .diffAdd, "Ready to merge", note)
        case .needsBypass(let reason):
            status("exclamationmark.triangle.fill", .orange, "Merging is blocked", reason)
        case .blocked(let reason):
            status("xmark.octagon.fill", .diffDel, "This can't merge yet", reason)
        }

        if options.methods.count > 1 {
            Picker("Method", selection: Binding(get: { chosen }, set: { method = $0 })) {
                ForEach(options.methods, id: \.self) { Text($0.name).tag(Optional($0)) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.leading, Self.textInset)
        }

        if case .needsBypass = readiness {
            row {
                Toggle("Bypass rules and merge", isOn: $bypass).toggleStyle(.checkbox).labelsHidden()
            } content: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Bypass rules and merge")
                    Text("Merges now, without waiting for the requirements to be met.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
                .onTapGesture { bypass.toggle() }
                .accessibilityHidden(true)
            }
        }

        let blocked = if case .blocked = readiness { true } else { false }
        if !blocked, options.methods.count == 1, let chosen {
            Text(chosen.only).font(.caption).foregroundStyle(.tertiary).padding(.leading, Self.textInset)
        }

        HStack(spacing: 8) {
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            Button("Cancel", action: onClose)
            let allowed =
                switch readiness {
                case .ready: true
                case .needsBypass: bypass
                case .blocked: false
                }
            // Conflicts block it too, and are named first; readying it would not make it mergeable.
            if detail.summary.isDraft, options.status != .dirty, detail.summary.viewerCanUpdate == true {
                Button("Ready for Review") { model.setDraft(false) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isBusy("state"))
            } else {
                Button(chosen?.action ?? "Merge") {
                    guard let chosen else { return }
                    Task {
                        if await model.merge(chosen) { onClose() }
                    }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .tint(bypass ? .red : .merge)
                .disabled(!allowed || chosen == nil || busy)
            }
        }
        .controlSize(.small)
    }

    private static let markWidth: CGFloat = 18
    private static let markSpacing: CGFloat = 10
    /// Where text starts, past the column of status icons and checkboxes.
    private static let textInset = markWidth + markSpacing

    private func row(@ViewBuilder mark: () -> some View, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Self.markSpacing) {
            mark().frame(width: Self.markWidth)
            content()
        }
    }

    private func status(_ symbol: String, _ color: Color, _ title: String, _ detail: String?) -> some View {
        row {
            Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(color)
        } content: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                if let detail { Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }
}
