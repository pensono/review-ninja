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
        .overlay(alignment: .bottom) {
            if let toast = app.toast {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.warning)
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
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor)) }
                .shadow(color: .black.opacity(0.2), radius: 12, y: 4)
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
            }
        }
    }
}

/// A side pane of a width the user chooses, beside a main pane that takes the rest.
private struct SidePane<Side: View, Main: View>: View {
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

/// The open pull request: its files on the left, the selected one on the right.
private struct PullView: View {
    let app: AppModel
    let model: PullModel
    /// Follows the tab in its own animated change, so the toolbar animates without the page it shows.
    @State private var changeControlsShown: Bool?

    private var showsChangeControls: Bool { changeControlsShown ?? (model.tab == .changes) }

    var body: some View {
        Group {
            if let detail = model.detail {
                BottomPane(isOpen: model.searchOpen) {
                    switch model.selection {
                    case .overview:
                        OverviewView(model: model, detail: detail)
                    case .file(let path):
                        SidePane {
                            FileTreeView(model: model)
                        } main: {
                            if let message = model.rangeError {
                                Notice(
                                    symbol: "exclamationmark.triangle", title: "Could not load these commits",
                                    detail: message, action: ("Try Again", { model.retryCommits() }))
                            } else if model.isLoadingCommits {
                                SyncSpinner(active: true)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(Color(nsColor: Theme.background))
                            } else if model.showsCommits, model.files.isEmpty {
                                Notice(
                                    symbol: "doc",
                                    title: model.commitRange?.count == 1
                                        ? "This commit changes no files" : "These commits change no files",
                                    action: ("Show All Changes", { model.showCommits(nil) }))
                            } else if let file = model.displayedFile(at: path) {
                                FilePane(app: app, model: model, file: file)
                            }
                        }
                    case .preview:
                        if let browser = model.previewBrowser {
                            PreviewView(browser: browser, pages: detail.previewPages)
                        }
                    }
                } bottom: {
                    SearchPanel(app: app, model: model)
                }
            } else if let error = model.loadError {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 28)).foregroundStyle(.tertiary)
                    Text("Could not load \(model.ref.description)").font(.headline)
                    Text(error).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Try Again") { model.reload() }
                }
                .padding(40)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                SyncSpinner(active: true).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(model.detail?.summary.title ?? app.summary(for: model.ref)?.title ?? model.ref.description)
        .navigationSubtitle("\(model.ref.owner)/\(model.ref.repo) #\(String(model.ref.number))")
        .toolbar { toolbar }
        .onChange(of: model.tab) { _, tab in
            withAnimation(.snappy(duration: 0.2)) { changeControlsShown = tab == .changes }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("Show", selection: Binding(get: { model.tab }, set: { model.showTab($0) })) {
                Text("Overview").tag(PullTab.overview)
                Text("Changes").tag(PullTab.changes)
                if model.detail?.previewPages.isEmpty == false {
                    Text("Preview").tag(PullTab.preview)
                }
            }
            .pickerStyle(.segmented)
            .disabled(model.orderedFiles.isEmpty)
            .help("Overview, changes, or the deployment (G, B)")
        }
        if showsChangeControls {
            ToolbarItem {
                Picker("Layout", selection: Binding(get: { app.viewMode }, set: { app.setViewMode($0) })) {
                    // The segments show only their symbols, so each is named for assistive apps.
                    Image(systemName: "rectangle").accessibilityLabel("Unified").tag(ViewMode.unified)
                    Image(systemName: "rectangle.split.2x1").accessibilityLabel("Split").tag(ViewMode.split)
                }
                .pickerStyle(.segmented)
                .help("Unified or split view (S)")
            }
            ToolbarItem {
                Toggle(isOn: Binding(get: { app.collapseUnchanged }, set: { app.setCollapseUnchanged($0) })) {
                    Label("Collapse Unchanged", systemImage: "arrow.down.and.line.horizontal.and.arrow.up")
                }
                .help("Collapse unchanged lines (E)")
            }
            ToolbarItem {
                Toggle(isOn: Binding(get: { app.wrapLines }, set: { app.setWrapLines($0) })) {
                    Label("Wrap Lines", systemImage: "arrow.turn.down.left")
                }
                .help("Wrap long lines (W)")
            }
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed)
            }
        }
        ToolbarItem {
            if let detail = model.detail {
                StatusItems(model: model, detail: detail)
            }
        }
        if #available(macOS 26, *) {
            ToolbarSpacer(.fixed)
        }
        ToolbarItem {
            let pinned = model.detail.map { app.saved.isPinned($0.summary.id) } ?? false
            Toggle(
                isOn: Binding(
                    get: { pinned },
                    set: { _ in if let summary = model.detail?.summary { app.togglePin(summary) } })
            ) {
                Label(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.fill" : "pin")
            }
            .disabled(model.detail == nil)
            .help(pinned ? "Unpin (⇧P)" : "Pin (⇧P)")
        }
        ToolbarItem(placement: .primaryAction) {
            let pending = model.detail?.pendingCommentCount ?? 0
            let verb = model.detail?.viewerHasReviewed == true ? "Update" : "Submit"
            Button {
                app.showReview.toggle()
            } label: {
                Text(pending > 0 ? "\(verb) Review (\(pending))" : "\(verb) Review")
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.detail == nil)
            .help("\(verb) your review (R)")
            .popover(
                isPresented: Binding(get: { app.showReview && model.detail != nil }, set: { app.showReview = $0 }),
                arrowEdge: .bottom
            ) {
                if let detail = model.detail {
                    ReviewPopover(model: model, detail: detail) { app.showReview = false }
                }
            }
        }
    }
}
