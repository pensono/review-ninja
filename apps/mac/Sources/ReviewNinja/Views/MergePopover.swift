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
        let showsMerge = detail?.showsMergeInPopover == true
        let button = mergeButton(options: model.mergeOptions, isDraft: detail?.summary.isDraft == true)
        styled(
            Button {
                app.showReview.toggle()
            } label: {
                label(action, pending: detail?.pendingCommentCount ?? 0, merge: button)
            },
            action: action, merge: button
        )
        .disabled(detail == nil)
        .task(id: "\(showsMerge):\(detail?.headOid ?? "")") {
            if showsMerge { await model.loadMergeOptions() }
        }
        .popover(
            isPresented: Binding(get: { app.showReview && detail != nil }, set: { app.showReview = $0 }),
            arrowEdge: .bottom
        ) {
            if let detail {
                if action == .merge {
                    MergePopover(model: model, detail: detail) { app.showReview = false }
                } else if detail.showsMergeInPopover {
                    VStack(alignment: .leading, spacing: 0) {
                        MergePopover(model: model, detail: detail, embedded: true) { app.showReview = false }
                        Divider()
                        ReviewPopover(model: model, detail: detail, embedded: true) { app.showReview = false }
                    }
                    .frame(width: 480)
                } else {
                    ReviewPopover(model: model, detail: detail) { app.showReview = false }
                }
            }
        }
    }

    @ViewBuilder private func label(_ action: HeaderAction, pending: Int, merge: MergeButton) -> some View {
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
            .help("You approved this. Merge or change your review (R)")
        case .merge:
            switch merge {
            case .conflicts:
                Text("Merge Conflicts").help("This branch has conflicts to resolve first (R)")
            case .draft:
                Text("Ready for Review").help("Mark this pull request ready for review (R)")
            case .autoMerging(let method):
                Text("Auto-Merge Enabled")
                    .help("Set to \(method.action.lowercased()) once requirements are met (R)")
            case .enableAutoMerge:
                Text("Enable Auto Merge").help("Enable auto-merge for this pull request (R)")
            case .ready, .merge:
                Text("Merge").help("Merge this pull request (R)")
            }
        case .merged:
            let verb = model.detail?.viewerHasReviewed == true ? "Update" : "Submit"
            Text("Merged").help("This has merged. \(verb) a review anyway (R)")
        }
    }

    @ViewBuilder private func styled(_ button: some View, action: HeaderAction, merge: MergeButton) -> some View {
        switch action {
        case .review: button.buttonStyle(.borderedProminent)
        case .approved: button
        case .merge:
            switch merge {
            case .conflicts: button.buttonStyle(.borderedProminent).tint(.warning)
            case .draft: button.buttonStyle(.borderedProminent).tint(.draft)
            case .ready, .autoMerging: button.buttonStyle(.borderedProminent).tint(.merge)
            case .merge, .enableAutoMerge: button
            }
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
                Button(
                    draft ? "Convert to Draft" : "Mark Ready for Review",
                    systemImage: draft ? "doc.text" : "checkmark.circle"
                ) {
                    app.setDraft(pull, draft)
                }
            }
            if let closed = changes.closed {
                Button(
                    closed ? "Close Pull Request" : "Reopen Pull Request",
                    systemImage: closed ? "xmark.circle" : "arrow.uturn.backward.circle"
                ) {
                    app.setClosed(pull, closed)
                }
            }
        }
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
    var embedded = false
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
        .frame(width: embedded ? nil : 380)
        .frame(maxWidth: embedded ? .infinity : nil, alignment: .leading)
        .task { await model.loadMergeOptions() }
    }

    @ViewBuilder private func content(_ options: MergeOptions) -> some View {
        let readiness =
            options.methods.isEmpty
            ? .blocked("The repository allows no merge method for this branch.")
            : mergeReadiness(
                status: options.status, isDraft: detail.summary.isDraft, decision: detail.summary.reviewDecision,
                canBypass: options.canBypass)
        let autoMerge = options.autoMerge
        let canAuto = options.canOfferAutoMerge(isDraft: detail.summary.isDraft)
        let isNeedsBypass = if case .needsBypass = readiness { true } else { false }
        let bypassing = isNeedsBypass && bypass
        let chosen = method.flatMap { options.methods.contains($0) ? $0 : nil } ?? options.initialMethod
        let busy = model.isBusy("merge")

        if let autoMerge {
            if options.status == .dirty {
                status(
                    "xmark.octagon.fill", .diffDel, "Auto-merge is blocked by conflicts",
                    "This branch has conflicts to resolve first.")
            } else {
                let base = "Will \(autoMerge.method.action.lowercased()) once ready."
                let detail =
                    switch readiness {
                    case .blocked(let reason), .needsBypass(let reason): "\(base) \(reason)"
                    case .ready: base
                    }
                status("clock.fill", .diffAdd, "Auto-merge enabled", detail)
            }
        } else {
            switch readiness {
            case .ready(let note):
                status("checkmark.circle.fill", .diffAdd, "Ready to merge", note)
            case .needsBypass(let reason):
                status("exclamationmark.triangle.fill", .orange, "Merging is blocked", reason)
            case .blocked(let reason):
                if canAuto {
                    status("exclamationmark.triangle.fill", .orange, "Merging is blocked", reason)
                } else {
                    status("xmark.octagon.fill", .diffDel, "This can't merge yet", reason)
                }
            }
        }

        if options.methods.count > 1, autoMerge == nil || bypassing {
            Picker("Method", selection: Binding(get: { chosen }, set: { method = $0 })) {
                ForEach(options.methods, id: \.self) { Text($0.name).tag(Optional($0)) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.leading, Self.textInset)
        }

        if isNeedsBypass {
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
        if autoMerge == nil || bypassing, !blocked || canAuto, options.methods.count == 1, let chosen {
            Text(chosen.only).font(.caption).foregroundStyle(.tertiary).padding(.leading, Self.textInset)
        }

        HStack(spacing: 8) {
            Spacer()
            if busy || model.isSlow(.draft(false)) { ProgressView().controlSize(.small) }
            if !embedded { Button("Cancel", action: onClose) }
            let allowed =
                switch readiness {
                case .ready: true
                case .needsBypass: bypassing
                case .blocked: false
                }
            if autoMerge != nil, !bypassing {
                if options.canDisableAutoMerge {
                    Button("Disable Auto Merge") {
                        Task {
                            if await model.disableAutoMerge() { onClose() }
                        }
                    }
                    .disabled(busy)
                }
            } else if detail.summary.isDraft, options.status != .dirty, detail.summary.viewerCanUpdate == true {
                // Conflicts block it too, and are named first; readying it would not make it mergeable.
                Button("Ready for Review") { model.setDraft(false) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
            } else if canAuto, !bypassing {
                Button("Enable Auto Merge") {
                    guard let chosen else { return }
                    Task {
                        if await model.enableAutoMerge(chosen) { onClose() }
                    }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(chosen == nil || busy)
            } else {
                Button(chosen?.action ?? "Merge") {
                    guard let chosen else { return }
                    Task {
                        if await model.merge(chosen) { onClose() }
                    }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .tint(bypassing ? .red : .merge)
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
