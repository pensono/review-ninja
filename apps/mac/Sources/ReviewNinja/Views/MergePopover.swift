import AppKit
import ReviewCore
import SwiftUI

/// The button at the end of the toolbar: finishing a review, the viewer's approval, or merging their own
/// pull request. Each opens its popover, and so does R.
struct HeaderActionButton: View {
    let app: AppModel
    let model: PullModel

    var body: some View {
        let detail = model.detail
        let isReady = detail != nil && detail?.isPartial == false
        let action = detail?.headerAction ?? .review(update: false)
        let showsMerge = isReady && detail?.showsMergeInPopover == true
        let button = mergeButton(options: model.mergeOptions, isDraft: detail?.summary.isDraft == true)
        styled(
            Button {
                app.showReview.toggle()
            } label: {
                Text(Self.labelText(for: detail, mergeOptions: model.mergeOptions))
                    .padding(.horizontal, 6)
            },
            action: action, merge: button
        )
        .help(help(action, merge: button))
        .disabled(!isReady)
        .task(id: "\(showsMerge):\(detail?.headOid ?? "")") {
            if showsMerge { await model.loadMergeOptions() }
        }
        .popover(
            isPresented: Binding(get: { app.showReview && isReady }, set: { app.showReview = $0 }),
            arrowEdge: .bottom
        ) {
            HeaderActionPopoverContent(app: app, model: model)
        }
    }

    static func labelText(for detail: PullDetail?, mergeOptions: MergeOptions?) -> String {
        let action = detail?.headerAction ?? .review(update: false)
        let pending = detail?.pendingCommentCount ?? 0
        let merge = mergeButton(options: mergeOptions, isDraft: detail?.summary.isDraft == true)
        switch action {
        case .review(let update):
            if pending > 0 { return "Submit Review (\(pending))" }
            return update ? "Commented" : "Submit Review"
        case .approved:
            return "Approved"
        case .merge:
            switch merge {
            case .conflicts: return "Merge Conflicts"
            case .draft: return "Ready for Review"
            case .autoMerging: return "Auto-Merge Enabled"
            case .enableAutoMerge: return "Enable Auto Merge"
            case .ready, .merge: return "Merge"
            }
        case .merged:
            return "Merged"
        }
    }

    @ViewBuilder
    static func menuLabel(for detail: PullDetail?, mergeOptions: MergeOptions?) -> some View {
        let title = labelText(for: detail, mergeOptions: mergeOptions)
        let action = detail?.headerAction ?? .review(update: false)
        switch action {
        case .review:
            Label(title, systemImage: "text.bubble")
        case .approved:
            Label(title, systemImage: "checkmark.circle")
        case .merge:
            Label {
                Text(title)
            } icon: {
                Image(nsImage: GitIconKind.pullMerged.templateNSImage(size: 14))
            }
        case .merged:
            Label {
                Text(title)
            } icon: {
                Image(nsImage: GitIconKind.pullMerged.templateNSImage(size: 14))
            }
        }
    }

    static func estimatedWidth(for detail: PullDetail?, mergeOptions: MergeOptions?) -> CGFloat {
        let text = labelText(for: detail, mergeOptions: mergeOptions)
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        let textWidth = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        return textWidth + 46
    }

    private func help(_ action: HeaderAction, merge: MergeButton) -> String {
        switch action {
        case .review(let update):
            return "\(update ? "Update" : "Submit") your review (R)"
        case .approved:
            return "You approved this. Merge or change your review (R)"
        case .merge:
            switch merge {
            case .conflicts: return "This branch has conflicts to resolve first (R)"
            case .draft: return "Mark this pull request ready for review (R)"
            case .autoMerging(let method): return "Set to \(method.action.lowercased()) once requirements are met (R)"
            case .enableAutoMerge: return "Enable auto-merge for this pull request (R)"
            case .ready, .merge: return "Merge this pull request (R)"
            }
        case .merged:
            let verb = model.detail?.viewerHasReviewed == true ? "Update" : "Submit"
            return "This has merged. \(verb) a review anyway (R)"
        }
    }

    @ViewBuilder private func styled(_ button: some View, action: HeaderAction, merge: MergeButton) -> some View {
        switch action {
        case .review: button.buttonStyle(.borderedProminent)
        case .approved: button.buttonStyle(.borderedProminent).tint(.merge)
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

struct HeaderActionPopoverContent: View {
    let app: AppModel
    let model: PullModel

    var body: some View {
        if let detail = model.detail {
            let action = detail.headerAction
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

        let reviewComments = mergeComments(
            reviewers: detail.reviewers, activity: detail.activity, threads: detail.threads)
        if !reviewComments.isEmpty {
            MergeCommentsCallout(comments: reviewComments) { thread in
                onClose()
                model.openThread(path: thread.path, id: thread.id)
            } onOpenAll: {
                onClose()
                model.showTab(.comments)
            }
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

/// Informational summary of approval notes and unresolved inline threads shown inside `MergePopover`
/// (and when clicking a reviewer's comment icon in the Overview sidebar).
struct MergeCommentsCallout: View {
    let comments: MergeCommentsSummary
    var titleOverride: String? = nil
    let onOpenThread: (ReviewThread) -> Void
    var onOpenAll: (() -> Void)? = nil

    private var title: String {
        if let titleOverride { return titleOverride }
        let open = comments.openThreads.count
        let notes = comments.approvalNotes.count
        if open > 0 && notes > 0 {
            return "Comments from approvals (\(open) open)"
        } else if open > 0 {
            return "\(open) open \(open == 1 ? "comment" : "comments")"
        } else {
            return notes == 1 ? "Comment on approval" : "Comments on approvals"
        }
    }

    var body: some View {
        let visibleThreads = Array(comments.openThreads.prefix(6))
        let overflow = max(0, comments.openThreads.count - visibleThreads.count)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "text.bubble")
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
            }
            .foregroundStyle(comments.openThreads.isEmpty ? Color.secondary : Color.orange)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(comments.approvalNotes) { note in
                    HStack(alignment: .top, spacing: 7) {
                        Avatar(actor: note.reviewer, size: 16)
                            .padding(.top, 1)
                        (Text(note.reviewer.login).fontWeight(.semibold) + Text(": ") + Text(note.text))
                            .font(.system(size: 12))
                            .foregroundStyle(.primary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .help(note.text)
                }

                ForEach(visibleThreads) { thread in
                    MergeCommentThreadRow(thread: thread) {
                        onOpenThread(thread)
                    }
                }

                if overflow > 0, let onOpenAll {
                    Button {
                        onOpenAll()
                    } label: {
                        Text("View \(overflow) more in Comments →")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (comments.openThreads.isEmpty ? Color.primary.opacity(0.04) : Color.orange.opacity(0.08)),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(
                    comments.openThreads.isEmpty ? Color(nsColor: .separatorColor) : Color.orange.opacity(0.28)
                )
        }
    }
}

private struct MergeCommentThreadRow: View {
    let thread: ReviewThread
    let onOpen: () -> Void
    @State private var hovering = false

    private var location: String {
        let name = (thread.path as NSString).lastPathComponent
        if thread.isFileLevel { return name }
        if let line = thread.line { return "\(name):\(line)" }
        return name
    }

    private var excerpt: String {
        guard let body = thread.comments.first?.body else { return "" }
        return plainCommentExcerpt(body)
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 6) {
                if let author = thread.comments.first?.author {
                    Avatar(actor: author, size: 15)
                }
                Text(location)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Text(excerpt)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                hovering ? Color.primary.opacity(0.1) : Color.primary.opacity(0.05),
                in: RoundedRectangle(cornerRadius: 5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .handCursor()
        .help("\(thread.path)\n\(excerpt)")
    }
}
