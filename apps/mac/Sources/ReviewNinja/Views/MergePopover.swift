import AppKit
import ReviewCore
import SwiftUI

/// The button at the end of the toolbar: finishing a review, the viewer's approval, or merging their own
/// pull request. Each opens its popover, and so does R.
struct HeaderActionButton: View {
    let app: AppModel
    let model: PullModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var displayedWidth: CGFloat = 0
    @State private var targetWidth: CGFloat = 0
    @State private var widthTask: Task<Void, Never>?
    @State private var lastPullID: String?

    private struct MeasureKey: Equatable {
        let pullID: String?
        let prominent: Bool
        let busy: Bool
        let text: String
    }

    private struct WidthMeasurement: Equatable {
        let pullID: String?
        let width: CGFloat
    }

    private var activeMergeActivity: PullModel.MergeActivity? {
        model.mergeActivity ?? (model.isSlow(.draft(false)) ? .readying : nil)
    }

    private var liveMeasureKey: MeasureKey {
        let detail = model.detail
        let action = detail?.headerAction ?? .review(update: false)
        let merge = mergeButton(options: model.mergeOptions, isDraft: detail?.summary.isDraft == true)
        let activity = activeMergeActivity
        let tone = buttonTone(action: action, merge: merge, activity: activity)
        let text = activity?.label ?? Self.labelText(for: detail, mergeOptions: model.mergeOptions)
        return MeasureKey(pullID: detail?.summary.id, prominent: tone.prominent, busy: activity != nil, text: text)
    }

    private var morphAnimation: Animation {
        reduceMotion
            ? .easeInOut(duration: 0.16)
            : .easeOut(duration: 0.24)
    }

    private func animateWidth(to target: CGFloat) {
        widthTask?.cancel()
        widthTask = nil
        targetWidth = target
        let start = displayedWidth
        guard start > 0, abs(target - start) > 0.5 else {
            displayedWidth = target
            return
        }
        let duration: Double = reduceMotion ? 0.16 : 0.32
        widthTask = Task { @MainActor in
            let begin = ContinuousClock.now
            while !Task.isCancelled {
                let elapsed = begin.duration(to: .now)
                let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
                let t = min(max(seconds / duration, 0), 1)
                let eased = 1 - pow(1 - t, 3)
                displayedWidth = start + (target - start) * eased
                if t >= 1 { break }
                try? await Task.sleep(for: .milliseconds(8))
            }
            if !Task.isCancelled {
                displayedWidth = target
                widthTask = nil
            }
        }
    }

    var body: some View {
        let detail = model.detail
        let pullID = detail?.summary.id
        let isReady = detail != nil && detail?.isPartial == false
        let action = detail?.headerAction ?? .review(update: false)
        let showsMerge = isReady && detail?.showsMergeInPopover == true
        let button = mergeButton(options: model.mergeOptions, isDraft: detail?.summary.isDraft == true)
        let activity = activeMergeActivity
        let tone = buttonTone(action: action, merge: button, activity: activity)
        let text = activity?.label ?? Self.labelText(for: detail, mergeOptions: model.mergeOptions)
        let pending = detail?.pendingCommentCount ?? 0
        let transitionKey = (activity == nil && isReviewAction(action) && pending > 0) ? "review-pending" : text
        let measureKey = MeasureKey(pullID: pullID, prominent: tone.prominent, busy: activity != nil, text: text)
        let labelAnimation: Animation? = (pullID != lastPullID) ? nil : morphAnimation

        styled(
            Button {
                guard activity == nil else { return }
                app.showReview.toggle()
            } label: {
                ZStack {
                    applyLabelTransition(
                        labelContent(text: text, activity: activity)
                            .id(transitionKey)
                    )
                }
                .animation(labelAnimation, value: transitionKey)
                .frame(width: displayedWidth > 0 ? displayedWidth : nil)
                .clipped()
                .background {
                    labelContent(text: text, activity: activity)
                        .fixedSize()
                        .hidden()
                        .allowsHitTesting(false)
                        .onGeometryChange(for: WidthMeasurement.self) { proxy in
                            WidthMeasurement(pullID: pullID, width: ceil(proxy.size.width))
                        } action: { measured in
                            // Switching between prominent and default toolbar button styles briefly keeps
                            // the outgoing branch alive during teardown; ignore its stale width updates.
                            guard measured.width > 0, measureKey == liveMeasureKey else { return }
                            if displayedWidth == 0 || measured.pullID != lastPullID {
                                widthTask?.cancel()
                                widthTask = nil
                                lastPullID = measured.pullID
                                targetWidth = measured.width
                                displayedWidth = measured.width
                            } else if abs(measured.width - targetWidth) > 0.5 {
                                animateWidth(to: measured.width)
                            }
                        }
                }
            },
            tone: tone
        )
        .help(activity?.label ?? help(action, merge: button))
        .disabled(!isReady)
        .onDisappear {
            widthTask?.cancel()
            widthTask = nil
        }
        .onChange(of: pullID) { _, _ in
            widthTask?.cancel()
            widthTask = nil
        }
        .task(id: "\(showsMerge):\(detail?.headOid ?? "")") {
            if showsMerge { await model.loadMergeOptions() }
        }
        .popover(
            isPresented: Binding(
                get: { app.showReview && isReady && activity == nil },
                set: { app.showReview = $0 }
            ),
            arrowEdge: .bottom
        ) {
            HeaderActionPopoverContent(app: app, model: model)
        }
    }

    private func isReviewAction(_ action: HeaderAction) -> Bool {
        if case .review = action { return true }
        return false
    }

    @ViewBuilder
    private func applyLabelTransition<V: View>(_ view: V) -> some View {
        if reduceMotion {
            view.transition(.opacity)
        } else if #available(macOS 15, *) {
            view.transition(.blurReplace)
        } else {
            view.transition(.opacity)
        }
    }

    @ViewBuilder
    private func labelContent(text: String, activity: PullModel.MergeActivity?) -> some View {
        HStack(spacing: 6) {
            if let activity {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.7)
                    .frame(width: 12, height: 12)
                    .environment(
                        \.colorScheme,
                        activity == .disablingAutoMerge ? colorScheme : .dark
                    )
            }
            Text(text)
                .lineLimit(1)
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 6)
        .fixedSize(horizontal: true, vertical: false)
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
            if case .autoMerging = merge { return "Auto-Merge Enabled" }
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
            if case .autoMerging = mergeButton(options: mergeOptions, isDraft: detail?.summary.isDraft == true) {
                Label {
                    Text(title)
                } icon: {
                    Image(nsImage: GitIconKind.pullMerged.templateNSImage(size: 14))
                }
            } else {
                Label(title, systemImage: "checkmark.circle")
            }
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
            if case .autoMerging(let method) = merge {
                return "Set to \(method.action.lowercased()) once requirements are met (R)"
            }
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

    private func buttonTone(
        action: HeaderAction, merge: MergeButton, activity: PullModel.MergeActivity?
    ) -> (prominent: Bool, tint: Color?) {
        if let activity {
            switch activity {
            case .merging: return (true, .merge)
            case .enablingAutoMerge, .readying: return (true, nil)
            case .disablingAutoMerge: return (false, nil)
            }
        }
        switch action {
        case .review: return (true, nil)
        case .approved: return (true, .merge)
        case .merge:
            switch merge {
            case .conflicts: return (true, .warning)
            case .draft: return (true, .draft)
            case .ready, .autoMerging: return (true, .merge)
            case .merge, .enableAutoMerge: return (false, nil)
            }
        case .merged: return (true, .merged)
        }
    }

    @ViewBuilder private func styled(
        _ button: some View, tone: (prominent: Bool, tint: Color?)
    ) -> some View {
        if tone.prominent {
            button.buttonStyle(.borderedProminent).tint(tone.tint)
        } else {
            button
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
        VStack(alignment: .leading, spacing: 0) {
            if let options = model.mergeOptions {
                content(options)
            } else if let error = model.mergeOptionsError {
                VStack(alignment: .leading, spacing: 10) {
                    status("exclamationmark.triangle.fill", .orange, "Could not check whether this can merge", error)
                }
                .padding(14)
                footerTray {
                    Spacer()
                    if !embedded { ghostCancelButton }
                    Button("Try Again") { Task { await model.loadMergeOptions() } }
                        .controlSize(.small)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking whether this can merge…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                .padding(14)
            }
        }
        .font(.system(size: 13))
        .frame(width: embedded ? nil : 356)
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
        let busy = model.mergeActivity != nil || model.isBusy("merge")
        let blocked = if case .blocked = readiness { true } else { false }
        let showMethodControl = (autoMerge == nil || bypassing) && (!blocked || canAuto)
        let reviewComments = mergeComments(
            reviewers: detail.reviewers, activity: detail.activity, threads: detail.threads)

        let openCount = reviewComments.openThreads.count

        VStack(alignment: .leading, spacing: 10) {
            if let autoMerge {
                if options.status == .dirty {
                    status(
                        "xmark.octagon.fill", .diffDel, "Auto-merge is blocked by conflicts",
                        "This branch has conflicts to resolve first.", openCount: openCount)
                } else {
                    let base = "Will \(autoMerge.method.action.lowercased()) once ready."
                    let detail =
                        switch readiness {
                        case .blocked(let reason), .needsBypass(let reason): "\(base) \(reason)"
                        case .ready: base
                        }
                    status("clock.fill", .diffAdd, "Auto-merge enabled", detail, openCount: openCount)
                }
            } else {
                switch readiness {
                case .ready(let note):
                    status("checkmark.circle.fill", .diffAdd, "Ready to merge", note, openCount: openCount)
                case .needsBypass(let reason):
                    status("exclamationmark.triangle.fill", .orange, "Merging is blocked", reason, openCount: openCount)
                case .blocked(let reason):
                    if canAuto {
                        status(
                            "exclamationmark.triangle.fill", .orange, "Merging is blocked", reason, openCount: openCount)
                    } else {
                        status("xmark.octagon.fill", .diffDel, "This can't merge yet", reason, openCount: openCount)
                    }
                }
            }

            if let stack = detail.stack, !stack.openDownstackEntries.isEmpty {
                StackMergeCallout(stack: stack)
            }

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
                HStack(alignment: .top, spacing: Self.markSpacing) {
                    Toggle("Bypass rules and merge", isOn: $bypass)
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                        .frame(width: Self.markWidth)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Bypass rules and merge").fontWeight(.medium)
                        Text("Merges now, without waiting for the requirements to be met.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { bypass.toggle() }
                    .accessibilityHidden(true)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)

        footerTray {
            if showMethodControl {
                if options.methods.count > 1 {
                    Picker("Merge method", selection: Binding(get: { chosen }, set: { method = $0 })) {
                        ForEach(options.methods, id: \.self) { Text($0.name).tag(Optional($0)) }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                } else if let chosen {
                    Text(chosen.shortOnly)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer(minLength: 8)

            if !embedded { ghostCancelButton }

            let allowed =
                switch readiness {
                case .ready: true
                case .needsBypass: bypassing
                case .blocked: false
                }
            if autoMerge != nil, !bypassing {
                if options.canDisableAutoMerge {
                    Button("Disable Auto Merge") {
                        model.startDisableAutoMerge()
                        onClose()
                    }
                    .disabled(busy)
                }
            } else if detail.summary.isDraft, options.status != .dirty, detail.summary.viewerCanUpdate == true {
                // Conflicts block it too, and are named first; readying it would not make it mergeable.
                Button("Ready for Review") {
                    model.setDraft(false)
                    onClose()
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
            } else if canAuto, !bypassing {
                Button("Enable Auto Merge") {
                    guard let chosen else { return }
                    model.startEnableAutoMerge(chosen)
                    onClose()
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(chosen == nil || busy)
            } else {
                Button(chosen?.action ?? "Merge") {
                    guard let chosen else { return }
                    model.startMerge(chosen, bypass: bypassing)
                    onClose()
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .tint(bypassing ? .red : .merge)
                .disabled(!allowed || chosen == nil || busy)
            }
        }
    }

    private var ghostCancelButton: some View {
        Button("Cancel", action: onClose)
            .buttonStyle(PopoverGhostButtonStyle())
            .focusable(false)
    }

    private func footerTray<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                content()
            }
            .controlSize(.small)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(Color.primary.opacity(0.035))
        }
    }

    private static let markWidth: CGFloat = 18
    private static let markSpacing: CGFloat = 10

    private func row(@ViewBuilder mark: () -> some View, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Self.markSpacing) {
            mark().frame(width: Self.markWidth)
            content()
        }
    }

    private func status(
        _ symbol: String, _ color: Color, _ title: String, _ detail: String?, openCount: Int = 0
    ) -> some View {
        row {
            Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(color)
        } content: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title).fontWeight(.semibold)
                    Spacer(minLength: 4)
                    if openCount > 0 {
                        Text("\(openCount) Open \(openCount == 1 ? "Comment" : "Comments")")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.warning)
                            .fixedSize()
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.warning.opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
                    }
                }
                if let detail { Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }
}

private struct PopoverGhostButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(hovering || configuration.isPressed ? .primary : .secondary)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(
                configuration.isPressed
                    ? Color.primary.opacity(0.11)
                    : hovering ? Color.primary.opacity(0.065) : Color.clear,
                in: RoundedRectangle(cornerRadius: 5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 5))
            .onHover { hovering = $0 }
    }
}

/// Informational summary of approval notes and unresolved inline threads shown inside `MergePopover`
/// (and when clicking a reviewer's comment icon in the Overview sidebar).
struct MergeCommentsCallout: View {
    let comments: MergeCommentsSummary
    var titleOverride: String? = nil
    let onOpenThread: (ReviewThread) -> Void
    var onOpenAll: (() -> Void)? = nil

    var body: some View {
        let visibleThreads = Array(comments.openThreads.prefix(6))
        let overflow = max(0, comments.openThreads.count - visibleThreads.count)
        let hasOpen = !visibleThreads.isEmpty
        let hasNotes = !comments.approvalNotes.isEmpty
        let standalone = titleOverride != nil

        VStack(alignment: .leading, spacing: 8) {
            if let titleOverride {
                Text(titleOverride)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(hasOpen ? Color.warning : Color.secondary)
            }

            if hasNotes {
                let notesList = VStack(alignment: .leading, spacing: 5) {
                    ForEach(comments.approvalNotes) { note in
                        HStack(alignment: .top, spacing: 7) {
                            Avatar(actor: note.reviewer, size: 16)
                                .padding(.top, 1)
                            (Text(note.reviewer.login).fontWeight(.semibold)
                                + Text(" · ").foregroundColor(.secondary)
                                + Text(note.text))
                                .font(.system(size: 12))
                                .foregroundStyle(.primary)
                                .lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .help(note.text)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if standalone {
                    notesList
                } else {
                    notesList
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                }
            }

            if hasOpen {
                VStack(alignment: .leading, spacing: 4) {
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
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                hovering ? Color.warning.opacity(0.22) : Color.warning.opacity(0.14),
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .handCursor()
        .help("\(thread.path)\n\(excerpt)")
    }
}
