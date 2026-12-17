import ReviewCore
import SwiftUI

struct RootView: View {
    @Bindable var app: AppModel
    let quickOpen: QuickOpenModel

    var body: some View {
        Group {
            switch app.session {
            case .starting:
                SyncSpinner(active: true).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .signedOut:
                SignInView(app: app)
            case .signedIn:
                MainView(app: app)
            }
        }
        .frame(minWidth: 900, minHeight: 540)
        .environment(\.openImage, { app.lightboxImage = $0 })
        .overlay(alignment: .top) {
            if app.showQuickOpen {
                ZStack(alignment: .top) {
                    Color.black.opacity(0.12)
                        .ignoresSafeArea()
                        .onTapGesture { quickOpen.close(app) }
                    QuickOpen(app: app, model: quickOpen).padding(.top, 70)
                }
            }
        }
        .overlay {
            if let lightbox = app.lightboxImage {
                ImageLightboxOverlay(item: lightbox) {
                    app.lightboxImage = nil
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.14), value: app.lightboxImage)
        .overlay(alignment: .bottom) {
            if let toast = app.toast {
                HStack(spacing: 8) {
                    switch toast.kind {
                    case .warning:
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.warning)
                    case .success:
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.diffAdd)
                    }
                    Text(toast.message).lineLimit(3)
                    Button {
                        app.toast = nil
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .floatingGlass(cornerRadius: 12, shadowRadius: 12)
                .frame(maxWidth: 520)
                .padding(.bottom, 20)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.18), value: app.toast)
    }
}

private struct MainView: View {
    let app: AppModel

    var body: some View {
        NavigationSplitView {
            Sidebar(app: app)
                .navigationSplitViewColumnWidth(min: 220, ideal: 290, max: 440)
        } detail: {
            if let pull = app.pull {
                PullView(app: app, model: pull)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.pull").font(.system(size: 30)).foregroundStyle(.tertiary)
                    Text("Choose a pull request").font(.title3.weight(.medium))
                    Text("Pick one from the sidebar, or press ⌘K and paste a pull request URL.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: Theme.background))
                .navigationTitle("Review Ninja")
                .toolbar { NavigationHistoryToolbarItems(app: app) }
            }
        }
    }
}

/// Back and forward navigation buttons for the pull request history.
struct NavigationHistoryToolbarItems: ToolbarContent {
    let app: AppModel

    private var backHelp: String {
        if let target = app.backTarget { return "Back to \(app.navigationLabel(for: target)) (⌘[)" }
        return "Back (⌘[)"
    }

    private var forwardHelp: String {
        if let target = app.forwardTarget { return "Forward to \(app.navigationLabel(for: target)) (⌘])" }
        return "Forward (⌘])"
    }

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button {
                app.goBack()
            } label: {
                Label("Back", systemImage: "chevron.left")
            }
            .disabled(!app.canGoBack)
            .help(backHelp)

            Button {
                app.goForward()
            } label: {
                Label("Forward", systemImage: "chevron.right")
            }
            .disabled(!app.canGoForward)
            .help(forwardHelp)
        }
    }
}

/// A toolbar toggle rendered as a regular button with a subtle active indication
/// instead of the system toolbar toggle's heavy accent fill.
private struct ToolbarToggleButton: View {
    let label: String
    let systemImage: String
    let isOn: Bool
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: isOn ? .medium : .regular))
                .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
                .frame(width: 16, height: 16)
        }
        .disabled(disabled)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// How diffs are laid out: unified or split, unchanged lines collapsed, long lines wrapped.
struct DiffToolbarItems: ToolbarContent {
    let app: AppModel
    var placement: ToolbarItemPlacement = .automatic

    var body: some ToolbarContent {
        ToolbarItem(placement: placement) {
            ToolbarToggleButton(
                label: "Collapse Unchanged",
                systemImage: "arrow.down.and.line.horizontal.and.arrow.up",
                isOn: app.collapseUnchanged
            ) {
                app.setCollapseUnchanged(!app.collapseUnchanged)
            }
            .help(app.collapseUnchanged ? "Show whole files (E)" : "Collapse unchanged lines (E)")
        }
        ToolbarItem(placement: placement) {
            ToolbarToggleButton(
                label: "Wrap Lines",
                systemImage: "arrow.turn.down.left",
                isOn: app.wrapLines
            ) {
                app.setWrapLines(!app.wrapLines)
            }
            .help(app.wrapLines ? "Stop wrapping lines (W)" : "Wrap long lines (W)")
        }
        ToolbarItem(placement: placement) {
            Picker("Layout", selection: Binding(get: { app.viewMode }, set: { app.setViewMode($0) })) {
                // The segments show only their symbols, so each is named for assistive apps.
                Image(systemName: "rectangle").accessibilityLabel("Unified").tag(ViewMode.unified)
                Image(systemName: "rectangle.split.2x1").accessibilityLabel("Split").tag(ViewMode.split)
            }
            .pickerStyle(.segmented)
            .help("Unified or split view (S)")
        }
    }
}

/// A side pane of a width the user chooses, beside a main pane that takes the rest.
struct SidePane<Side: View, Main: View>: View {
    @ViewBuilder let side: Side
    @ViewBuilder let main: Main

    @AppStorage("fileTreeWidth") private var width = 280.0
    @State private var widthAtDragStart: Double?
    @State private var hovering = false

    private let mainMinimum = 420.0

    var body: some View {
        GeometryReader { geometry in
            let limit = max(180, min(560, geometry.size.width - mainMinimum))
            HStack(spacing: 0) {
                side.frame(width: min(max(180, width), limit))
                Divider()
                    .overlay { if widthAtDragStart != nil { Color(nsColor: Theme.dragging) } }
                    .overlay {
                        // The line is one point wide; this makes it easy to grab.
                        Color.clear
                            .frame(width: 9)
                            .contentShape(Rectangle())
                            .onHover { inside in
                                guard inside != hovering else { return }
                                hovering = inside
                                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                            }
                            .gesture(
                                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                                    .onChanged { drag in
                                        let start = widthAtDragStart ?? min(max(180, width), limit)
                                        widthAtDragStart = start
                                        width = min(max(180, start + drag.translation.width), limit)
                                    }
                                    .onEnded { _ in widthAtDragStart = nil })
                    }
                    .zIndex(1)
                main.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

/// A pane along the bottom, of a height the user chooses, below a main pane that takes the rest.
private struct BottomPane<Main: View, Bottom: View>: View {
    let isOpen: Bool
    @ViewBuilder let main: Main
    @ViewBuilder let bottom: Bottom

    @AppStorage("searchPanelHeight") private var height = 280.0
    @State private var heightAtDragStart: Double?
    @State private var hovering = false

    private let mainMinimum = 200.0
    private let minimum = 120.0

    var body: some View {
        GeometryReader { geometry in
            let limit = max(minimum, geometry.size.height - mainMinimum)
            VStack(spacing: 0) {
                main.frame(maxWidth: .infinity, maxHeight: .infinity)
                if isOpen {
                    Divider()
                        .overlay { if heightAtDragStart != nil { Color(nsColor: Theme.dragging) } }
                        .overlay {
                            Color.clear
                                .frame(height: 9)
                                .contentShape(Rectangle())
                                .onHover { inside in
                                    guard inside != hovering else { return }
                                    hovering = inside
                                    if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
                                }
                                .gesture(
                                    DragGesture(minimumDistance: 0, coordinateSpace: .global)
                                        .onChanged { drag in
                                            let start = heightAtDragStart ?? min(max(minimum, height), limit)
                                            heightAtDragStart = start
                                            height = min(max(minimum, start - drag.translation.height), limit)
                                        }
                                        .onEnded { _ in heightAtDragStart = nil })
                        }
                        .zIndex(1)
                    bottom.frame(height: min(max(minimum, height), limit))
                }
            }
        }
    }
}

/// The open pull request, or Cursor session: its files on the left, the selected one on the right.
private struct PullView: View {
    let app: AppModel
    let model: PullModel
    /// Follows the tab in its own animated change, so the toolbar animates without the page it shows.
    @State private var changeControlsShown: Bool?
    @State private var previewControlsShown: Bool?
    @State private var tabTransition = PullTabTransition()

    private var showsChangeControls: Bool { changeControlsShown ?? (model.tab == .changes) }
    private var showsPreviewControls: Bool { previewControlsShown ?? (model.tab == .preview) }

    private var availableTabs: [PullTab] {
        var tabs: [PullTab] = [.overview]
        if model.hasAgent { tabs.append(.agent) }
        tabs.append(.changes)
        tabs.append(.comments)
        if model.hasPreview { tabs.append(.preview) }
        return tabs
    }

    var body: some View {
        Group {
            if let session = model.session, session.folder == nil {
                Notice(
                    symbol: session.isCloud ? "cloud" : "folder.badge.questionmark",
                    title: session.isCloud ? "This session runs in the cloud" : "This session has no folder",
                    detail: "Only changes in a folder on this Mac can be read.")
            } else if let detail = model.detail {
                BottomPane(isOpen: model.searchOpen) {
                    if model.isSession {
                        if model.hasPreview {
                            PullTabPager(
                                tabs: [.changes, .preview],
                                selection: model.tab,
                                enabled: !app.showQuickOpen && app.lightboxImage == nil,
                                transition: tabTransition,
                                onSelect: { model.showTab($0) }
                            ) { tab in
                                switch tab {
                                case .preview:
                                    preview
                                default:
                                    SidePane {
                                        FileTreeView(model: model)
                                    } main: {
                                        changes
                                    }
                                }
                            }
                        } else {
                            SidePane {
                                FileTreeView(model: model)
                            } main: {
                                changes
                            }
                        }
                    } else {
                        PullTabPager(
                            tabs: availableTabs,
                            selection: model.tab,
                            enabled: !model.orderedFiles.isEmpty && !app.showQuickOpen && app.lightboxImage == nil,
                            transition: tabTransition,
                            onSelect: { model.showTab($0) }
                        ) { tab in
                            switch tab {
                            case .overview:
                                OverviewView(app: app, model: model, detail: detail)
                            case .agent:
                                if let tabs = model.agentTabs {
                                    AgentView(tabs: tabs, sessions: detail.agentSessions)
                                }
                            case .changes:
                                SidePane {
                                    FileTreeView(model: model)
                                } main: {
                                    changes
                                }
                            case .comments:
                                CommentsView(model: model, detail: detail)
                            case .preview:
                                preview
                            }
                        }
                    }
                } bottom: {
                    SearchPanel(app: app, model: model)
                }
            } else if let error = model.loadError {
                Notice(
                    symbol: "exclamationmark.triangle",
                    title: model.isSession ? "Could not read the changes" : "Could not load \(model.ref.description)",
                    detail: error, action: ("Try Again", { model.reload() }))
            } else {
                SyncSpinner(active: true).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .toolbarTitleRemoved()
        .toolbar { toolbar }
        .environment(\.openPull, { app.open($0) })
        .environment(\.pullRepo, model.isSession ? nil : model.ref.repoRef)
        .onChange(of: model.ref) { _, _ in
            tabTransition.reset()
        }
        .onChange(of: model.tab) { _, tab in
            withAnimation(.snappy(duration: 0.2)) {
                changeControlsShown = tab == .changes
                previewControlsShown = tab == .preview
            }
        }
        .onChange(of: model.tab == .preview) { _, browserVisible in
            guard !browserVisible else { return }
            app.cachedPreviewTabs(for: model.ref)?.isSelectingScreenshotRegion = false
            app.cachedPreviewTabs(for: model.ref)?.showCommentPopover = false
        }
        // A session's agent may still be writing, so its changes are read again while the app is in front, as is
        // the checkout of one on a pull request's branch. Also check for running local `portless` dev servers.
        .task(id: model.ref) {
            guard !model.isSession || model.session?.folder != nil else { return }
            model.refreshPortlessPages()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                guard NSApp.isActive else { continue }
                model.refreshPortlessPages()
                if model.isSession { model.reload() } else { model.reloadCheckout() }
            }
        }
        // GitHub doesn't count an answer that nothing changed, so asking this often costs nothing until something
        // does. It asks while the window can be seen, in front or not.
        .task(id: model.ref) {
            guard !model.isSession else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard NSApp.occlusionState.contains(.visible) else { continue }
                await model.checkForChanges()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.checkForChanges() }
        }
    }

    @ViewBuilder private var preview: some View {
        if let tabs = model.previewTabs {
            PreviewView(tabs: tabs, pages: model.previewPages, model: model)
        }
    }

    private var title: String {
        if let session = model.session { return session.name }
        return model.detail?.summary.title ?? app.summary(for: model.ref)?.title ?? model.ref.description
    }

    private var subtitle: String {
        if let session = model.session {
            if session.isCloud { return "Runs in the cloud" }
            return [session.project, session.branch].compactMap { $0 }.joined(separator: " · ")
        }
        return "\(model.ref.owner)/\(model.ref.repo) #\(String(model.ref.number))"
    }

    private var displayedChangesPath: String? {
        if case .file(let path) = model.selection { return path }
        return model.lastFile ?? model.orderedFiles.first?.path
    }

    @ViewBuilder private var changes: some View {
        if let message = model.rangeError {
            Notice(
                symbol: "exclamationmark.triangle", title: "Could not load these commits",
                detail: message, action: ("Try Again", { model.retryCommits() }))
        } else if model.isLoadingCommits {
            SyncSpinner(active: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: Theme.background))
        } else if let path = displayedChangesPath,
            let file = model.displayedFile(at: path),
            !model.files.isEmpty || model.openedUnchangedPath == path
        {
            FilePane(app: app, model: model, file: file)
        } else if model.files.isEmpty, let empty = emptyNotice {
            Notice(symbol: empty.symbol, title: empty.title, detail: empty.detail, action: empty.action)
        }
    }

    /// What to say when no files are listed.
    private var emptyNotice: (symbol: String, title: String, detail: String?, action: (String, () -> Void)?)? {
        let showAll = ("Show All Changes", { model.choosePreset(.all) })
        if model.preset == .unreviewed {
            if model.isSession { return ("checkmark.circle", "Nothing is uncommitted", nil, showAll) }
            return ("checkmark.circle", "Nothing left to review", "Every file is marked as viewed.", showAll)
        }
        if model.preset == .all {
            return model.isSession ? ("checkmark.circle", "No changes on this branch", nil, nil) : nil
        }
        let title: String
        switch model.checkoutShown {
        case .commits(PullCommit.unstaged, _): title = "Nothing is left unstaged"
        case .commits(PullCommit.staged, PullCommit.staged): title = "Nothing is staged"
        case .lastAgentTurn: title = "No agent turn with file changes"
        case .turns:
            title = model.pickedTurnRange?.count == 1 ? "This turn changes no files" : "These turns change no files"
        default:
            title = model.pickedRange?.count == 1 ? "This commit changes no files" : "These commits change no files"
        }
        return ("doc", title, nil, showAll)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        NavigationHistoryToolbarItems(app: app)
        // A session is read again every few seconds, so only a pull request's reloads show the spinner.
        let titleView = WindowTitle(
            title: title, subtitle: subtitle, loading: !model.isSession && model.isLoading, asked: model.reloadAsked)
        if #available(macOS 26, *) {
            ToolbarItem(placement: .navigation) { titleView }
                .sharedBackgroundVisibility(.hidden)
        } else if #available(macOS 15, *) {
            ToolbarItem(placement: .navigation) { titleView }
        }
        if model.isSession {
            if model.hasPreview {
                let tabBar = PullTabBar(
                    tabs: [.changes, .preview],
                    selection: model.tab,
                    disabled: false,
                    transition: tabTransition,
                    onSelect: { model.showTab($0) }
                )
                .help("Changes or local browser and MCP preview (B)")
                if #available(macOS 26, *) {
                    ToolbarItem(placement: .principal) { tabBar }
                        .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .principal) { tabBar }
                }
            }
            if #available(macOS 26, *) {
                ToolbarSpacer(.flexible)
            }
            if model.tab == .changes {
                DiffToolbarItems(app: app, placement: .primaryAction)
                if #available(macOS 26, *) {
                    ToolbarSpacer(.fixed, placement: .primaryAction)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                let pinned = model.session.map { app.saved.isSessionPinned($0.id) } ?? false
                ToolbarToggleButton(
                    label: pinned ? "Unpin" : "Pin",
                    systemImage: pinned ? "pin.fill" : "pin",
                    isOn: pinned,
                    disabled: model.session == nil
                ) {
                    if let session = model.session { app.togglePin(session) }
                }
                .help(pinned ? "Unpin (⇧P)" : "Pin (⇧P)")
            }
        } else {
            pullToolbar
        }
    }

    @ToolbarContentBuilder private var pullToolbar: some ToolbarContent {
        let tabBar = PullTabBar(
            tabs: availableTabs,
            selection: model.tab,
            disabled: model.orderedFiles.isEmpty,
            transition: tabTransition,
            onSelect: { model.showTab($0) }
        )
        .help("Overview, changes, comments on the code, or browser and MCP preview (G, M, B)")
        if #available(macOS 26, *) {
            ToolbarItem(placement: .principal) { tabBar }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .principal) { tabBar }
        }
        if showsChangeControls {
            DiffToolbarItems(app: app)
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed)
            }
        }
        if showsPreviewControls, let tabs = model.previewTabs {
            PreviewCommentToolbarItem(app: app, model: model, tabs: tabs)
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed)
            }
        }
        ToolbarItem {
            if let detail = model.detail {
                StatusItems(app: app, model: model, detail: detail)
            }
        }
        if #available(macOS 26, *) {
            ToolbarSpacer(.fixed)
        }
        ToolbarItem {
            let pinned = model.detail.map { app.saved.isPinned($0.summary.id) } ?? false
            ToolbarToggleButton(
                label: pinned ? "Unpin" : "Pin",
                systemImage: pinned ? "pin.fill" : "pin",
                isOn: pinned,
                disabled: model.detail == nil
            ) {
                if let summary = model.detail?.summary { app.togglePin(summary) }
            }
            .help(pinned ? "Unpin (⇧P)" : "Pin (⇧P)")
        }
        ToolbarItem(placement: .primaryAction) {
            if let summary = model.detail?.summary,
                summary.url != nil || PullStateButtons.available(summary) || summary.viewerCanUpdate == true
            {
                let hasGeneral = summary.url != nil || summary.viewerCanUpdate == true
                Menu {
                    if let url = summary.url {
                        Button("Copy GitHub Link", systemImage: "link") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(url.absoluteString, forType: .string)
                            app.showToast("Copied GitHub link", kind: .success)
                        }
                    }
                    if summary.viewerCanUpdate == true {
                        Button("Rename Pull Request", systemImage: "pencil") {
                            model.beginTitleEdit()
                        }
                    }
                    if hasGeneral && PullStateButtons.available(summary) {
                        Divider()
                    }
                    if PullStateButtons.available(summary) {
                        PullStateButtons(app: app, pull: summary)
                    }
                } label: {
                    Label("More Actions", systemImage: "ellipsis")
                }
                .menuIndicator(.hidden)
                .help("More actions")
            }
        }
        if #available(macOS 26, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        ToolbarItem(placement: .primaryAction) {
            HeaderActionButton(app: app, model: model)
        }
    }
}

private extension View {
    /// Leaves the title to a `WindowTitle` in the toolbar. Before macOS 15 the toolbar keeps its own.
    @ViewBuilder
    func toolbarTitleRemoved() -> some View {
        if #available(macOS 15, *) {
            toolbar(removing: .title)
        } else {
            self
        }
    }
}

/// The window's title and subtitle as the toolbar draws them, drawn here so that a spinner can follow the title.
private struct WindowTitle: View {
    let title: String
    let subtitle: String
    let loading: Bool
    let asked: Bool
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        let inactive = activeState == .inactive
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(inactive ? .tertiary : .primary)
                SyncSpinner(active: loading, delay: .milliseconds(300), immediate: asked, keepsSpace: false)
                    .help("Refreshing")
            }
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(inactive ? .tertiary : .secondary)
        }
        .lineLimit(1)
    }
}
