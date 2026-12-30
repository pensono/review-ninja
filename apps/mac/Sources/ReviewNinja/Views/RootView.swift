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
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            Sidebar(app: app)
                .navigationSplitViewColumnWidth(min: 220, ideal: 290, max: 440)
        } detail: {
            Group {
                if app.showingTriage {
                    TriageView(app: app)
                } else if let pull = app.pull {
                    PullView(app: app, model: pull, sidebarHidden: columnVisibility == .detailOnly)
                } else {
                    VStack(spacing: 10) {
                        GitIcon(.pullOpen, size: 30).foregroundStyle(.tertiary)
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
            .background(SidebarDividerInstaller())
            .modifier(GlassToolbarBackgroundModifier())
        }
    }
}

/// On macOS 26, hides the detail column's window toolbar background so AppKit does not insert an
/// `NSHardPocketView` behind the toolbar that lightens toolbar button glass platters relative to the tab bar.
private struct GlassToolbarBackgroundModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.toolbarBackground(.hidden, for: .windowToolbar)
        } else {
            content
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

/// A pane along the left, of a width the user chooses, beside a main pane that takes the rest.
struct SidePane<Side: View, Main: View>: View {
    @ViewBuilder let side: Side
    @ViewBuilder let main: Main

    @AppStorage("fileTreeWidth") private var width = 280.0
    @State private var widthAtDragStart: Double?

    private let mainMinimum = 420.0

    var body: some View {
        GeometryReader { geometry in
            let limit = max(180, min(560, geometry.size.width - mainMinimum))
            HStack(spacing: 0) {
                side.frame(width: min(max(180, width), limit))
                PaneDivider(
                    orientation: .vertical,
                    isDragging: widthAtDragStart != nil,
                    onDragChanged: { translation in
                        let start = widthAtDragStart ?? min(max(180, width), limit)
                        widthAtDragStart = start
                        width = min(max(180, start + translation.width), limit)
                    },
                    onDragEnded: { widthAtDragStart = nil }
                )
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

    private let mainMinimum = 200.0
    private let minimum = 120.0

    var body: some View {
        GeometryReader { geometry in
            let limit = max(minimum, geometry.size.height - mainMinimum)
            VStack(spacing: 0) {
                main.frame(maxWidth: .infinity, maxHeight: .infinity)
                if isOpen {
                    PaneDivider(
                        orientation: .horizontal,
                        isDragging: heightAtDragStart != nil,
                        onDragChanged: { translation in
                            let start = heightAtDragStart ?? min(max(minimum, height), limit)
                            heightAtDragStart = start
                            height = min(max(minimum, start - translation.height), limit)
                        },
                        onDragEnded: { heightAtDragStart = nil }
                    )
                    bottom.frame(height: min(max(minimum, height), limit))
                }
            }
        }
    }
}

/// A draggable pane divider that activates its blue highlight and resize cursor
/// immediately on press or after the pointer dwells over it for 200ms, avoiding
/// flashes when sweeping across the border.
private struct PaneDivider: View {
    enum Orientation {
        case vertical
        case horizontal

        var cursor: NSCursor {
            switch self {
            case .vertical: .resizeLeftRight
            case .horizontal: .resizeUpDown
            }
        }
    }

    let orientation: Orientation
    let isDragging: Bool
    let onDragChanged: (CGSize) -> Void
    let onDragEnded: () -> Void

    @State private var pointerInside = false
    @State private var hoverActive = false
    @State private var hoverTask: Task<Void, Never>?
    @State private var cursorPushed = false

    private var isActive: Bool { isDragging || hoverActive }

    private func setCursor(active: Bool) {
        guard active != cursorPushed else { return }
        cursorPushed = active
        if active {
            orientation.cursor.push()
        } else {
            NSCursor.pop()
        }
    }

    var body: some View {
        Divider()
            .overlay { if isActive { Color(nsColor: Theme.dragging) } }
            .overlay {
                // The line is one point wide; this makes it easy to grab.
                Color.clear
                    .frame(
                        width: orientation == .vertical ? 9 : nil,
                        height: orientation == .horizontal ? 9 : nil
                    )
                    .contentShape(Rectangle())
                    .onHover { inside in
                        pointerInside = inside
                        hoverTask?.cancel()
                        hoverTask = nil
                        if inside {
                            guard !isDragging, !hoverActive else { return }
                            hoverTask = Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(200))
                                guard !Task.isCancelled, pointerInside, !isDragging else { return }
                                hoverTask = nil
                                hoverActive = true
                                setCursor(active: true)
                            }
                        } else {
                            hoverActive = false
                            setCursor(active: isDragging)
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .global)
                            .onChanged { drag in
                                hoverTask?.cancel()
                                hoverTask = nil
                                setCursor(active: true)
                                onDragChanged(drag.translation)
                            }
                            .onEnded { _ in
                                onDragEnded()
                                hoverActive = pointerInside
                                setCursor(active: pointerInside)
                            })
            }
            .onDisappear {
                hoverTask?.cancel()
                hoverTask = nil
                pointerInside = false
                hoverActive = false
                setCursor(active: false)
            }
            .zIndex(1)
    }
}

/// Attaches a `SidebarDividerOverlayView` over `NavigationSplitView`'s underlying
/// `NSSplitView` divider so the main sidebar resize border uses the same 200ms
/// hover dwell and blue drag indicator as the custom pane dividers.
private struct SidebarDividerInstaller: NSViewRepresentable {
    func makeNSView(context: Context) -> SidebarDividerProbeView {
        SidebarDividerProbeView()
    }

    func updateNSView(_ view: SidebarDividerProbeView, context: Context) {
        view.attachIfNeeded()
    }

    static func dismantleNSView(_ view: SidebarDividerProbeView, coordinator: ()) {
        view.detach()
    }
}

private final class SidebarDividerProbeView: NSView {
    private var overlay: SidebarDividerOverlayView?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            detach()
        } else {
            attachIfNeeded()
        }
    }

    override func layout() {
        super.layout()
        attachIfNeeded()
    }

    func attachIfNeeded() {
        guard window != nil else { return }
        if let overlay {
            overlay.syncFrame()
            return
        }
        var current = superview
        while let candidate = current {
            if let splitView = candidate as? NSSplitView,
               let container = splitView.superview
            {
                let view = SidebarDividerOverlayView(splitView: splitView)
                container.addSubview(view, positioned: .above, relativeTo: splitView)
                view.syncFrame()
                overlay = view
                return
            }
            current = candidate.superview
        }
    }

    func detach() {
        overlay?.detach()
        overlay = nil
    }
}

private final class SidebarDividerOverlayView: NSView {
    static let reach: CGFloat = 4
    static let hoverDelay: TimeInterval = 0.2

    private weak var splitView: NSSplitView?
    private weak var observedSidebar: NSView?
    private var observers: [NSObjectProtocol] = []
    private var tracking: NSTrackingArea?
    private var hoverWorkItem: DispatchWorkItem?
    private var dragStartX: CGFloat = 0
    private var initialDividerX: CGFloat = 0
    private var isFloatingSidebar = false

    var isActive: Bool { dragging || hoverActive }

    private var hoverActive = false {
        didSet {
            guard hoverActive != oldValue else { return }
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
            if !dragging {
                (hoverActive ? NSCursor.resizeLeftRight : NSCursor.arrow).set()
            }
        }
    }

    private var dragging = false {
        didSet {
            guard dragging != oldValue else { return }
            if dragging {
                NSCursor.resizeLeftRight.push()
            } else {
                NSCursor.pop()
            }
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }

    override var isFlipped: Bool { true }

    override var isHidden: Bool {
        didSet {
            if isHidden { cancelHover() }
        }
    }

    init(splitView: NSSplitView) {
        self.splitView = splitView
        super.init(frame: .zero)
        installObservers(for: splitView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func installObservers(for splitView: NSSplitView) {
        splitView.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        let sync: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.syncFrame() }
        }
        observers.append(center.addObserver(
            forName: NSSplitView.didResizeSubviewsNotification, object: splitView, queue: .main, using: sync))
        observers.append(center.addObserver(
            forName: NSView.frameDidChangeNotification, object: splitView, queue: .main, using: sync))
        observeSidebarIfNeeded()
    }

    private func observeSidebarIfNeeded() {
        guard let sidebar = splitView?.arrangedSubviews.first, sidebar !== observedSidebar else { return }
        observedSidebar = sidebar
        sidebar.postsFrameChangedNotifications = true
        let token = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: sidebar, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncFrame() }
        }
        observers.append(token)
    }

    func detach() {
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers.removeAll()
        cancelHover()
        if dragging { dragging = false }
        removeFromSuperview()
    }

    private func cancelHover() {
        hoverWorkItem?.cancel()
        hoverWorkItem = nil
        hoverActive = false
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            cancelHover()
            if dragging { dragging = false }
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        tracking = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: isActive ? .resizeLeftRight : .arrow)
    }

    override func cursorUpdate(with event: NSEvent) {
        (isActive ? NSCursor.resizeLeftRight : NSCursor.arrow).set()
    }

    func syncFrame() {
        observeSidebarIfNeeded()
        guard let splitView,
              let container = superview,
              splitView.arrangedSubviews.count >= 2
        else {
            if !dragging { isHidden = true }
            return
        }
        let sidebar = splitView.arrangedSubviews[0]
        let detail = splitView.arrangedSubviews[1]
        let collapsed = splitView.isSubviewCollapsed(sidebar) || sidebar.isHidden || sidebar.frame.width < 1
        if collapsed {
            if !dragging { isHidden = true }
            return
        }
        isHidden = false
        let floating = detail.frame.minX < sidebar.frame.maxX - 1
        if floating != isFloatingSidebar {
            isFloatingSidebar = floating
            needsDisplay = true
        }
        let dividerX = sidebar.frame.maxX
        let rectInSplit = NSRect(
            x: dividerX - Self.reach,
            y: 0,
            width: Self.reach * 2 + 1,
            height: splitView.bounds.height
        )
        let nextFrame = container.convert(rectInSplit, from: splitView)
        if frame != nextFrame {
            frame = nextFrame
            window?.invalidateCursorRects(for: self)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard !dragging, !hoverActive else { return }
        hoverWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isHidden, !self.dragging, let window = self.window, window.isKeyWindow else { return }
            let point = self.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            guard self.bounds.contains(point) else { return }
            self.hoverWorkItem = nil
            self.hoverActive = true
        }
        hoverWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hoverDelay, execute: work)
    }

    override func mouseExited(with event: NSEvent) {
        hoverWorkItem?.cancel()
        hoverWorkItem = nil
        if !dragging {
            hoverActive = false
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let splitView, let sidebar = splitView.arrangedSubviews.first else { return }
        hoverWorkItem?.cancel()
        hoverWorkItem = nil
        dragStartX = splitView.convert(event.locationInWindow, from: nil).x
        initialDividerX = sidebar.frame.maxX
        dragging = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging, let splitView else { return }
        let currentX = splitView.convert(event.locationInWindow, from: nil).x
        splitView.setPosition(initialDividerX + (currentX - dragStartX), ofDividerAt: 0)
        syncFrame()
    }

    override func mouseUp(with event: NSEvent) {
        guard dragging else { return }
        dragging = false
        syncFrame()
        let inside = !isHidden && bounds.contains(convert(event.locationInWindow, from: nil))
        hoverActive = inside
        if !inside {
            window?.invalidateCursorRects(for: self)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard let splitView, let container = splitView.superview else {
            super.scrollWheel(with: event)
            return
        }
        let target = splitView.hitTest(container.convert(event.locationInWindow, from: nil))
        (target ?? splitView).scrollWheel(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isActive else { return }
        Theme.dragging.setFill()
        if isFloatingSidebar {
            let inset = min(20, bounds.height / 4)
            let line = NSRect(x: Self.reach, y: inset, width: 1, height: max(0, bounds.height - inset * 2))
            NSBezierPath(roundedRect: line, xRadius: 0.5, yRadius: 0.5).fill()
        } else {
            NSRect(x: Self.reach, y: 0, width: 1, height: bounds.height).fill()
        }
    }
}

/// The open pull request, or Cursor session: its files on the left, the selected one on the right.
private struct PullView: View {
    let app: AppModel
    let model: PullModel
    var sidebarHidden = false
    /// Follows the tab in its own animated change, so the toolbar animates without the page it shows.
    @State private var changeControlsShown: Bool?
    @State private var previewControlsShown: Bool?
    @State private var tabTransition = PullTabTransition()
    @State private var detailWidth: CGFloat = 0
    @State private var tabBarWidth: CGFloat = 0
    @State private var statusWidth: CGFloat = 0

    private var showsChangeControls: Bool { changeControlsShown ?? (model.tab == .changes) }
    private var showsPreviewControls: Bool { previewControlsShown ?? (model.tab == .preview) }

    /// Groups folded into the `...` menu once the native title reaches its minimum width (~152 pt).
    private struct ToolbarFold: Equatable {
        var tabControls = false
        var pin = false
        var status = false
        var primaryAction = false
        var compactTabs = false

        var anyFolded: Bool { tabControls || pin || status || primaryAction }
    }

    private var toolbarFold: ToolbarFold {
        guard detailWidth > 0 else { return ToolbarFold() }

        // Fixed left chrome: back/forward (70) + margins/gaps (42) + native title minimum (152).
        // When the sidebar is hidden, traffic lights + Show Sidebar button share the detail toolbar (+140 pt).
        let leftChrome: CGFloat = sidebarHidden ? 404 : 264
        let overflowBuffer: CGFloat = 20

        if model.isSession {
            let tabsCost: CGFloat = model.hasPreview ? ((tabBarWidth > 0 ? tabBarWidth : 176) + 18) : 0
            let diffCost: CGFloat = model.tab == .changes ? 172 : 0
            let pinCost: CGFloat = 38
            let trailingMargin: CGFloat = 14
            var needed = leftChrome + tabsCost + diffCost + pinCost + trailingMargin + overflowBuffer
            var fold = ToolbarFold()
            if needed > detailWidth, diffCost > 0 {
                // Replacing Diff controls adds the `...` menu (~38pt) while removing Diff (172pt).
                fold.tabControls = true
                needed = needed - diffCost + 38
            }
            if needed > detailWidth {
                fold.pin = true
                needed -= pinCost
            }
            if needed > detailWidth, model.hasPreview {
                fold.compactTabs = true
            }
            return fold
        }

        let tabsCost: CGFloat = (tabBarWidth > 0 ? tabBarWidth : CGFloat(availableTabs.count) * 86) + 18
        let tabControlsCost: CGFloat = showsChangeControls ? 172 : (showsPreviewControls && model.previewTabs != nil ? 56 : 0)
        let pinCost: CGFloat = 34
        let statusCost: CGFloat = {
            guard let detail = model.detail else { return 0 }
            if detail.isPartial {
                guard detail.summary.checkState != nil else { return 0 }
                return (statusWidth > 0 ? statusWidth + 24 : 44) + 18
            }
            let pill: CGFloat
            if statusWidth > 0 {
                pill = statusWidth + 24
            } else {
                let stack: CGFloat = detail.stack == nil ? 0 : 30
                let checks: CGFloat = detail.checks.isEmpty ? 0 : (detail.checksBadge.count != nil ? 40 : 30)
                let otherBots = detail.bots.filter { !reviewingBots.contains($0.name) }.count
                pill = 12 + stack + checks + 48 + CGFloat(otherBots) * 32
            }
            return pill + 18
        }()
        let actionCost: CGFloat = HeaderActionButton.estimatedWidth(for: model.detail, mergeOptions: model.mergeOptions) + 18
        let menuAndMargin: CGFloat = 52  // `...` menu (38) + trailing margin (14)

        var needed = leftChrome + tabsCost + tabControlsCost + statusCost + pinCost + menuAndMargin + actionCost + overflowBuffer
        var fold = ToolbarFold()

        if needed > detailWidth, tabControlsCost > 0 {
            fold.tabControls = true
            needed -= tabControlsCost
        }
        if needed > detailWidth {
            fold.pin = true
            needed -= pinCost
        }
        if needed > detailWidth, statusCost > 0 {
            fold.status = true
            needed -= statusCost
        }
        if needed > detailWidth {
            fold.primaryAction = true
            needed -= actionCost
        }
        if needed > detailWidth {
            fold.compactTabs = true
        }
        return fold
    }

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
        .measureWidth { detailWidth = $0 }
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .environment(\.openPull, { app.open($0) })
        .environment(\.pullRepo, model.isSession ? nil : model.ref.repoRef)
        .onChange(of: model.ref) { _, _ in
            tabTransition.reset()
            statusWidth = 0
        }
        .task(id: "\(toolbarFold.primaryAction):\(model.detail?.isPartial == false && model.detail?.showsMergeInPopover == true):\(model.detail?.headOid ?? "")") {
            if toolbarFold.primaryAction, model.detail?.isPartial == false, model.detail?.showsMergeInPopover == true {
                await model.loadMergeOptions()
            }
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
        // Live GitHub Event Streams SSE watcher; falls back silently to ETag polling when unavailable or disconnected.
        .task(id: "\(model.ref.description)#\(app.eventSubscriptionsGeneration)") {
            guard !model.isSession else { return }
            await model.watchEvents()
        }
        // GitHub doesn't count an answer that nothing changed, so asking this often costs nothing until something
        // does. Relaxes from 10 s to 45 s while Event Streams is connected, snapping back immediately on disconnect.
        .task(id: model.ref) {
            guard !model.isSession else { return }
            var lastChecked = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard NSApp.occlusionState.contains(.visible) else { continue }
                let interval: Duration = model.isEventStreamConnected ? .seconds(45) : .seconds(10)
                guard lastChecked.duration(to: .now) >= interval else { continue }
                lastChecked = .now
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
        if model.isSession {
            let fold = toolbarFold
            if model.hasPreview {
                let tabsView = tabPicker(
                    tabs: [.changes, .preview],
                    disabled: false,
                    compact: fold.compactTabs,
                    help: "Changes or local browser and MCP preview (B)"
                )
                if fold.compactTabs {
                    ToolbarItem(placement: .primaryAction) { tabsView }
                } else if #available(macOS 26, *) {
                    ToolbarItem(placement: .principal) { tabsView }
                        .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .principal) { tabsView }
                }
            }
            if #available(macOS 26, *) {
                ToolbarSpacer(.flexible)
            }
            if model.tab == .changes && !fold.tabControls {
                DiffToolbarItems(app: app, placement: .primaryAction)
                if #available(macOS 26, *) {
                    ToolbarSpacer(.fixed, placement: .primaryAction)
                }
            }
            if !fold.pin {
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
            }
            if fold.anyFolded {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        if fold.tabControls && model.tab == .changes {
                            foldedDiffMenuItems
                        }
                        if fold.pin {
                            let pinned = model.session.map { app.saved.isSessionPinned($0.id) } ?? false
                            if fold.tabControls && model.tab == .changes { Divider() }
                            Button(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin") {
                                if let session = model.session { app.togglePin(session) }
                            }
                            .disabled(model.session == nil)
                        }
                    } label: {
                        Label("More Actions", systemImage: "ellipsis")
                    }
                    .menuIndicator(.hidden)
                    .help("More actions")
                }
            }
        } else {
            pullToolbar
        }
    }

    @ToolbarContentBuilder private var pullToolbar: some ToolbarContent {
        let fold = toolbarFold
        let tabsView = tabPicker(
            tabs: availableTabs,
            disabled: model.orderedFiles.isEmpty,
            compact: fold.compactTabs,
            help: "Overview, changes, reviews, or browser and MCP preview (G, M, B)"
        )
        if fold.compactTabs {
            ToolbarItem(placement: .primaryAction) { tabsView }
        } else if #available(macOS 26, *) {
            ToolbarItem(placement: .principal) { tabsView }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .principal) { tabsView }
        }
        if showsChangeControls && !fold.tabControls {
            DiffToolbarItems(app: app)
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed)
            }
        }
        if showsPreviewControls && !fold.tabControls, let tabs = model.previewTabs {
            PreviewCommentToolbarItem(app: app, model: model, tabs: tabs)
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed)
            }
        }
        if !fold.status, let detail = model.detail, !detail.isPartial || detail.summary.checkState != nil {
            ToolbarItem {
                StatusItems(app: app, model: model, detail: detail)
                    .measureWidth { statusWidth = $0 }
            }
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed)
            }
        }
        if !fold.pin {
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
        }
        ToolbarItem(placement: .primaryAction) {
            let summary = model.detail?.summary
            let hasDefaultItems = summary.map {
                $0.url != nil || PullStateButtons.available($0) || $0.viewerCanUpdate == true
            } ?? false
            if fold.anyFolded || hasDefaultItems {
                pullMoreMenu(fold: fold, summary: summary)
            }
        }
        if !fold.primaryAction {
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
            ToolbarItem(placement: .primaryAction) {
                HeaderActionButton(app: app, model: model)
            }
        }
    }

    @ViewBuilder private func tabPicker(tabs: [PullTab], disabled: Bool, compact: Bool, help: String) -> some View {
        if compact {
            Menu {
                Picker("View", selection: Binding(get: { model.tab }, set: { model.showTab($0) })) {
                    ForEach(tabs, id: \.self) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Text(model.tab.title)
            }
            .disabled(disabled)
            .help(help)
        } else {
            PullTabBar(
                tabs: tabs,
                selection: model.tab,
                disabled: disabled,
                transition: tabTransition,
                onSelect: { model.showTab($0) }
            )
            .measureWidth { tabBarWidth = $0 }
            .help(help)
        }
    }

    @ViewBuilder private var foldedDiffMenuItems: some View {
        Toggle(
            "Collapse Unchanged",
            systemImage: "arrow.down.and.line.horizontal.and.arrow.up",
            isOn: Binding(get: { app.collapseUnchanged }, set: { app.setCollapseUnchanged($0) })
        )
        Toggle(
            "Wrap Lines",
            systemImage: "arrow.turn.down.left",
            isOn: Binding(get: { app.wrapLines }, set: { app.setWrapLines($0) })
        )
        Picker("Layout", selection: Binding(get: { app.viewMode }, set: { app.setViewMode($0) })) {
            Label("Unified", systemImage: "rectangle").tag(ViewMode.unified)
            Label("Split", systemImage: "rectangle.split.2x1").tag(ViewMode.split)
        }
    }

    @ViewBuilder private func pullMoreMenu(fold: ToolbarFold, summary: PullSummary?) -> some View {
        let hasGeneral = fold.pin || summary?.url != nil || summary?.viewerCanUpdate == true
        let hasState = summary.map { PullStateButtons.available($0) } ?? false
        Menu {
            if fold.primaryAction {
                Section {
                    Button {
                        app.showReview = true
                    } label: {
                        HeaderActionButton.menuLabel(for: model.detail, mergeOptions: model.mergeOptions)
                    }
                    .disabled(model.detail == nil || model.detail?.isPartial == true)
                }
            }
            if fold.tabControls {
                if showsChangeControls {
                    Section { foldedDiffMenuItems }
                } else if showsPreviewControls, let tabs = model.previewTabs {
                    Section {
                        Button(
                            tabs.isSelectingScreenshotRegion ? "Cancel Screenshot Selection" : "Comment on Preview",
                            systemImage: "text.bubble"
                        ) {
                            if tabs.isSelectingScreenshotRegion {
                                tabs.isSelectingScreenshotRegion = false
                            } else if tabs.showCommentPopover {
                                tabs.showCommentPopover = false
                            } else {
                                tabs.startScreenshotComment()
                            }
                        }
                        .disabled(model.detail == nil || tabs.isCapturingScreenshot)
                    }
                }
            }
            if fold.status, let detail = model.detail, !detail.isPartial {
                Section {
                    if let stack = detail.stack {
                        Button(
                            "Stack (\(stack.position)/\(stack.size))",
                            systemImage: "square.stack.3d.up"
                        ) {
                            model.statusOpen = PullModel.stackStatus
                        }
                    }
                    if !detail.checks.isEmpty {
                        Button(
                            "Checks (\(detail.passingChecks)/\(detail.checks.count) passing)",
                            systemImage: "flask"
                        ) {
                            model.statusOpen = PullModel.checksStatus
                        }
                    }
                    Button("Reviews", systemImage: "text.bubble") {
                        model.statusOpen = PullModel.reviewsStatus
                    }
                    ForEach(detail.bots.filter { !reviewingBots.contains($0.name) }, id: \.name) { bot in
                        Button {
                            model.statusOpen = bot.name
                        } label: {
                            if let logo = BrandLogo.bots[bot.name] {
                                Label {
                                    Text("\(bot.name): \(bot.text)")
                                } icon: {
                                    Image(nsImage: logo.menuImage(size: bot.name == "Vercel" ? 13 : 14))
                                }
                            } else {
                                Label("\(bot.name): \(bot.text)", systemImage: "sparkles")
                            }
                        }
                    }
                }
            }
            if hasGeneral {
                Section {
                    if fold.pin {
                        let pinned = summary.map { app.saved.isPinned($0.id) } ?? false
                        Button(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin") {
                            if let summary { app.togglePin(summary) }
                        }
                        .disabled(summary == nil)
                    }
                    if let url = summary?.url {
                        Button("Copy GitHub Link", systemImage: "link") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(url.absoluteString, forType: .string)
                            app.showToast("Copied GitHub link", kind: .success)
                        }
                    }
                    if summary?.viewerCanUpdate == true {
                        Button("Rename Pull Request", systemImage: "pencil") {
                            model.beginTitleEdit()
                        }
                    }
                }
            }
            if hasState, let summary {
                Section {
                    PullStateButtons(app: app, pull: summary)
                }
            }
        } label: {
            Label("More Actions", systemImage: "ellipsis")
        }
        .menuIndicator(.hidden)
        .help("More actions")
        .popover(
            isPresented: Binding(
                get: { fold.primaryAction && app.showReview && model.detail != nil },
                set: { if !$0 { app.showReview = false } }
            ),
            arrowEdge: .bottom
        ) {
            HeaderActionPopoverContent(app: app, model: model)
        }
        .popover(
            isPresented: Binding(
                get: { fold.status && model.statusOpen != nil && model.detail != nil },
                set: { if !$0 { model.statusOpen = nil } }
            ),
            arrowEdge: .bottom
        ) {
            if let detail = model.detail, let statusID = model.statusOpen {
                StatusPopoverContent(app: app, model: model, detail: detail, statusID: statusID)
            }
        }
        .popover(
            isPresented: Binding(
                get: { fold.tabControls && showsPreviewControls && (model.previewTabs?.showCommentPopover == true) },
                set: { if !$0 { model.previewTabs?.showCommentPopover = false } }
            ),
            arrowEdge: .bottom
        ) {
            if let tabs = model.previewTabs {
                PreviewCommentPopover(app: app, model: model, tabs: tabs)
            }
        }
    }
}

private struct WidthObserver: ViewModifier {
    let onChange: (CGFloat) -> Void
    @State private var last: CGFloat = 0

    func body(content: Content) -> some View {
        content.background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { report(proxy.size.width) }
                    .onChange(of: proxy.size.width) { _, width in report(width) }
            }
        }
    }

    private func report(_ width: CGFloat) {
        guard width > 0, abs(width - last) >= 0.5 else { return }
        last = width
        onChange(width)
    }
}

extension View {
    func measureWidth(_ onChange: @escaping (CGFloat) -> Void) -> some View {
        modifier(WidthObserver(onChange: onChange))
    }
}
