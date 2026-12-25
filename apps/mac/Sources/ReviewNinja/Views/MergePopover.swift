import AppKit
import ReviewCore
import SwiftUI

/// The button at the end of the toolbar: finishing a review, the viewer's approval, or merging their own
/// pull request. Each opens its popover, and so does R.
struct HeaderActionButton: View {
    let app: AppModel
    let model: PullModel

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var presentedState: VisualState?
    @State private var displayedWidth: CGFloat = 0
    @State private var lastPullID: String?
    @State private var snapNextWidth = false

    private enum Tone: Equatable {
        case neutral
        case accent
        case merge
        case warning
        case draft
        case merged

        var isProminent: Bool { self != .neutral }

        var tintColor: Color {
            switch self {
            case .neutral: .clear
            case .accent: .accentColor
            case .merge: .merge
            case .warning: .warning
            case .draft: .draft
            case .merged: .merged
            }
        }
    }

    private struct VisualState: Equatable {
        let text: String
        let transitionKey: String
        let tone: Tone
        let isBusy: Bool
        let spinnerUsesSystemScheme: Bool
    }

    private struct ChangeToken: Equatable {
        let pullID: String?
        let state: VisualState
    }

    private var activeMergeActivity: PullModel.MergeActivity? {
        model.mergeActivity ?? (model.isSlow(.draft(false)) ? .readying : nil)
    }

    private var pillHeight: CGFloat {
        if #available(macOS 26, *) { return 32 }
        return 26
    }

    private var horizontalPadding: CGFloat {
        if #available(macOS 26, *) { return 14 }
        return 12
    }

    private var morphAnimation: Animation {
        reduceMotion
            ? .easeInOut(duration: 0.16)
            : .spring(duration: 0.42, bounce: 0.15)
    }

    @ViewBuilder
    private func applyMorphTransition<V: View>(_ view: V, active: Bool) -> some View {
        if !active {
            view.transition(.identity)
        } else if reduceMotion {
            view.transition(.opacity)
        } else if #available(macOS 15, *) {
            view.transition(.blurReplace)
        } else {
            view.transition(.opacity.combined(with: .scale(scale: 0.94)))
        }
    }

    private func visualState(
        detail: PullDetail?, action: HeaderAction, merge: MergeButton, activity: PullModel.MergeActivity?
    ) -> VisualState {
        let text = activity?.label ?? Self.labelText(for: detail, mergeOptions: model.mergeOptions)
        let pending = detail?.pendingCommentCount ?? 0
        let transitionKey: String
        if activity == nil, case .review = action, pending > 0 {
            transitionKey = "review-pending"
        } else {
            transitionKey = text
        }
        let tone: Tone
        if let activity {
            switch activity {
            case .merging: tone = .merge
            case .enablingAutoMerge, .readying: tone = .accent
            case .disablingAutoMerge: tone = .neutral
            }
        } else {
            switch action {
            case .review: tone = .accent
            case .approved: tone = .merge
            case .merge:
                switch merge {
                case .conflicts: tone = .warning
                case .draft: tone = .draft
                case .ready, .autoMerging: tone = .merge
                case .merge, .enableAutoMerge: tone = .neutral
                }
            case .merged: tone = .merged
            }
        }
        return VisualState(
            text: text,
            transitionKey: transitionKey,
            tone: tone,
            isBusy: activity != nil,
            spinnerUsesSystemScheme: activity == .disablingAutoMerge
        )
    }

    var body: some View {
        let detail = model.detail
        let pullID = detail?.summary.id
        let isReady = detail != nil && detail?.isPartial == false
        let action = detail?.headerAction ?? .review(update: false)
        let showsMerge = isReady && detail?.showsMergeInPopover == true
        let button = mergeButton(options: model.mergeOptions, isDraft: detail?.summary.isDraft == true)
        let activity = activeMergeActivity
        let targetState = visualState(detail: detail, action: action, merge: button, activity: activity)
        let shownState = presentedState ?? targetState
        let token = ChangeToken(pullID: pullID, state: targetState)

        Button {
            guard activity == nil else { return }
            app.showReview.toggle()
        } label: {
            labelRow(for: shownState, animated: true)
                .frame(width: displayedWidth > 0 ? displayedWidth : nil, height: pillHeight)
                .clipShape(Capsule())
        }
        .buttonStyle(
            LiquidActionPillStyle(
                tone: shownState.tone,
                isDisabled: !isReady,
                activeState: controlActiveState,
                colorScheme: colorScheme
            )
        )
        .background {
            labelRow(for: targetState, animated: false)
                .hidden()
                .allowsHitTesting(false)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    ceil(proxy.size.width)
                } action: { newWidth in
                    guard newWidth > 0 else { return }
                    if displayedWidth == 0 || pullID != lastPullID || snapNextWidth {
                        displayedWidth = newWidth
                        snapNextWidth = false
                    } else if abs(newWidth - displayedWidth) > 0.5 {
                        withAnimation(morphAnimation) {
                            displayedWidth = newWidth
                        }
                    }
                }
        }
        .onAppear {
            lastPullID = pullID
            presentedState = targetState
        }
        .onChange(of: token) { _, next in
            if next.pullID != lastPullID {
                lastPullID = next.pullID
                presentedState = next.state
                snapNextWidth = true
            } else {
                snapNextWidth = false
                withAnimation(morphAnimation) {
                    presentedState = next.state
                }
            }
        }
        .help(activity?.label ?? help(action, merge: button))
        .disabled(!isReady)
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

    @ViewBuilder
    private func labelRow(for state: VisualState, animated: Bool) -> some View {
        let fgAlpha: Double = controlActiveState == .inactive ? 0.85 : 1.0
        let fgColor: Color = state.tone.isProminent
            ? Color.white.opacity(fgAlpha)
            : Color.primary.opacity(fgAlpha)

        HStack(spacing: 6) {
            if state.isBusy {
                applyMorphTransition(
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.7)
                        .frame(width: 12, height: 12)
                        .environment(
                            \.colorScheme,
                            state.spinnerUsesSystemScheme ? colorScheme : .dark
                        ),
                    active: animated
                )
            }
            applyMorphTransition(
                Text(state.text)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .contentTransition(.numericText())
                    .id(state.transitionKey),
                active: animated
            )
        }
        .foregroundStyle(fgColor)
        .padding(.horizontal, horizontalPadding)
        .fixedSize(horizontal: true, vertical: false)
    }

    private struct LiquidActionPillStyle: ButtonStyle {
        let tone: Tone
        let isDisabled: Bool
        let activeState: ControlActiveState
        let colorScheme: ColorScheme

        func makeBody(configuration: Configuration) -> some View {
            let pressed = configuration.isPressed && !isDisabled
            if #available(macOS 26, *) {
                configuration.label
                    .contentShape(Capsule())
                    .glassEffect(
                        .regular.tint(tone.tintColor).interactive(!isDisabled),
                        in: .capsule
                    )
                    .opacity(isDisabled ? 0.48 : (activeState == .inactive && tone.isProminent ? 0.86 : 1))
            } else {
                let neutralFill: Color = colorScheme == .dark
                    ? Color.white.opacity(pressed ? 0.16 : 0.11)
                    : Color.black.opacity(pressed ? 0.09 : 0.05)
                let fill: Color = tone.isProminent ? tone.tintColor : neutralFill
                let rim: Color = tone.isProminent
                    ? Color.white.opacity(0.22)
                    : Color(nsColor: .separatorColor).opacity(0.85)
                configuration.label
                    .background(Capsule().fill(fill))
                    .overlay { Capsule().strokeBorder(rim, lineWidth: 0.75) }
                    .brightness(pressed && tone.isProminent ? -0.06 : 0)
                    .scaleEffect(pressed ? 0.97 : 1)
                    .animation(.easeOut(duration: 0.12), value: pressed)
                    .contentShape(Capsule())
                    .opacity(isDisabled ? 0.48 : 1)
            }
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
                    model.startMerge(chosen)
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
