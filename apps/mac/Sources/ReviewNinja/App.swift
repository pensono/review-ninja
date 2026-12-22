import AppKit
import ReviewCore
import SwiftUI
import WebKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onTerminate: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Run from the command line there is no bundle to say this is a regular app.
        NSApp.setActivationPolicy(.regular)
        #if DEBUG
        let activate = DevReload.shouldActivateOnLaunch
        #else
        let activate = true
        #endif
        if activate {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        onTerminate?()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct ReviewNinjaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppModel()
    @State private var quickOpen = QuickOpenModel()
    @State private var keys = KeyCommands()
    @State private var updater = UpdaterModel()

    var body: some Scene {
        Window("Review Ninja", id: "main") {
            MainWindowRoot(app: app, quickOpen: quickOpen, delegate: delegate, keys: keys)
        }
        .defaultSize(width: 1440, height: 900)
        .commands { AppCommands(app: app, keys: keys, updater: updater) }

        Window("Browser Sign-ins", id: "browser-sign-ins") {
            BrowserSignInsView(app: app)
        }
        .defaultSize(width: 540, height: 480)

        Settings {
            SettingsView(app: app)
        }
    }
}

private struct MainWindowRoot: View {
    let app: AppModel
    let quickOpen: QuickOpenModel
    let delegate: AppDelegate
    let keys: KeyCommands
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        RootView(app: app, quickOpen: quickOpen)
            .task {
                delegate.onTerminate = { [app] in
                    #if DEBUG
                    DevReload.shared.saveSnapshot(app: app)
                    #endif
                    app.flushPlaces()
                }
                keys.install(app: app, quickOpen: quickOpen)
                #if DEBUG
                DevReload.shared.installSignalHandler(app: app)
                DevReload.shared.startWatchingBuild()
                if let snapshot = DevReload.shared.consumeSnapshotAndPrepare(app: app) {
                    Task {
                        await DevReload.shared.restoreWindows(
                            snapshot,
                            openSettings: openSettings,
                            openWindow: openWindow
                        )
                    }
                }
                #endif
                await app.start()
            }
    }
}

/// Single-key commands, as in a mail client: no modifier needed, and inactive while typing.
/// An upper-case key is pressed with Shift.
enum KeyCommand: String, CaseIterable {
    case nextFile = "j"
    case previousFile = "k"
    case nextChange = "z"
    case previousChange = "Z"
    case toggleTab = "g"
    case toggleAgent = "a"
    case toggleComments = "m"
    case filterFiles = "f"
    case toggleViewed = "v"
    case markViewed = " "
    case comment = "c"
    case review = "r"
    case toggleLayout = "s"
    case toggleCollapse = "e"
    case toggleWrap = "w"
    case openOnGitHub = "o"
    case openQuickly = "t"
    case toggleStatus = "i"
    case togglePreview = "b"
    case togglePin = "P"

    var title: String {
        switch self {
        case .nextFile: "Next File"
        case .previousFile: "Previous File"
        case .nextChange: "Next Change"
        case .previousChange: "Previous Change"
        case .toggleTab: "Switch Between Overview and Changes"
        case .toggleAgent: "Switch Between Agent and Changes"
        case .toggleComments: "Switch Between Reviews and Changes"
        case .filterFiles: "Filter Files"
        case .toggleViewed: "Mark as Viewed and Continue"
        case .markViewed: "Mark as Viewed"
        case .comment: "Comment"
        case .review: "Submit Review…"
        case .toggleLayout: "Switch Between Unified and Split"
        case .toggleCollapse: "Collapse Unchanged Lines"
        case .toggleWrap: "Wrap Long Lines"
        case .openOnGitHub: "Open on GitHub"
        case .openQuickly: "Open Quickly…"
        case .toggleStatus: "Show or Hide Checks"
        case .togglePreview: "Switch Between Preview and Changes"
        case .togglePin: "Pin or Unpin"
        }
    }

    static func from(characters: String, shift: Bool) -> KeyCommand? {
        if let command = KeyCommand(rawValue: characters),
            // Caps Lock alone also types upper case.
            shift == (characters != characters.lowercased())
        {
            return command
        }
        guard !shift else { return nil }
        switch characters {
        case ".": return .toggleViewed
        case ",": return .nextChange
        default: return nil
        }
    }
}

@MainActor
final class KeyCommands {
    private var monitor: Any?
    private var mouseMonitor: Any?
    private var consumedMouseButtons: Set<Int> = []
    private weak var app: AppModel?
    private weak var quickOpen: QuickOpenModel?

    func install(app: AppModel, quickOpen: QuickOpenModel) {
        self.app = app
        self.quickOpen = quickOpen
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return MainActor.assumeIsolated { self.handle(event) } ? nil : event
            }
        }
        if mouseMonitor == nil {
            mouseMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.otherMouseDown, .otherMouseUp, .swipe]
            ) { [weak self] event in
                guard let self else { return event }
                return MainActor.assumeIsolated { self.handleMouseOrSwipe(event) } ? nil : event
            }
        }
    }

    /// Returns the active web tab's `WKWebView` (Preview or Agent) when it is focused or targeted by `event`,
    /// so back/forward inputs navigate the embedded browser instead of app-level history.
    private func previewTarget(in window: NSWindow, event: NSEvent) -> WKWebView? {
        guard let app, let pull = app.pull else { return nil }
        let tabs: PreviewTabs? =
            switch pull.tab {
            case .preview: app.cachedPreviewTabs(for: pull.ref)
            case .agent: app.cachedAgentTabs(for: pull.ref)
            default: nil
            }
        guard let tabs else { return nil }
        let webView = tabs.current.webView
        guard webView.window === window else { return nil }

        if let responder = window.firstResponder as? NSView {
            if sequence(first: responder, next: \.superview).contains(where: { $0 === webView }) {
                return webView
            }
            if let container = tabs.containerView, container.window === window, responder.window === window {
                let mid = NSPoint(x: responder.bounds.midX, y: responder.bounds.midY)
                if container.bounds.contains(container.convert(mid, from: responder)) {
                    return webView
                }
            }
        }

        let pointInWindow: NSPoint
        if event.type == .keyDown {
            pointInWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        } else if event.window === window {
            pointInWindow = event.locationInWindow
        } else {
            return nil
        }

        if let container = tabs.containerView, container.window === window,
            container.bounds.contains(container.convert(pointInWindow, from: nil))
        {
            return webView
        }
        if webView.bounds.contains(webView.convert(pointInWindow, from: nil)) {
            return webView
        }
        return nil
    }

    private func navigateBack(in window: NSWindow, event: NSEvent) {
        if let webView = previewTarget(in: window, event: event) {
            if webView.canGoBack { webView.goBack() }
        } else if let app, app.canGoBack {
            app.goBack()
        }
    }

    private func navigateForward(in window: NSWindow, event: NSEvent) {
        if let webView = previewTarget(in: window, event: event) {
            if webView.canGoForward { webView.goForward() }
        } else if let app, app.canGoForward {
            app.goForward()
        }
    }

    private func handleMouseOrSwipe(_ event: NSEvent) -> Bool {
        let window = event.window ?? NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.canBecomeMain }
        guard let app, let window, window.attachedSheet == nil, window.sheetParent == nil,
            !app.showQuickOpen, app.lightboxImage == nil
        else {
            return false
        }
        switch event.type {
        case .otherMouseDown:
            // Standard HID mouse side buttons: 3 = Back (XButton1), 4 = Forward (XButton2).
            switch event.buttonNumber {
            case 3:
                consumedMouseButtons.insert(3)
                navigateBack(in: window, event: event)
                return true
            case 4:
                consumedMouseButtons.insert(4)
                navigateForward(in: window, event: event)
                return true
            default:
                return false
            }
        case .otherMouseUp:
            return consumedMouseButtons.remove(event.buttonNumber) != nil
        case .swipe:
            // Mouse utilities (Logi Options+, LinearMouse, Mac Mouse Fix, BetterMouse) and trackpad
            // swipes send Cocoa `.swipe` events with deltaX > 0 for Back and deltaX < 0 for Forward.
            guard event.deltaX != 0, abs(event.deltaX) >= abs(event.deltaY) else { return false }
            if event.deltaX > 0 {
                navigateBack(in: window, event: event)
            } else {
                navigateForward(in: window, event: event)
            }
            return true
        default:
            return false
        }
    }

    func run(_ command: KeyCommand) {
        guard let app else { return }
        if command == .openQuickly {
            app.showQuickOpen = true
            return
        }
        guard let pull = app.pull else { return }
        if pull.isSession {
            switch command {
            case .toggleTab:
                pull.choosePreset(pull.preset == .all ? .unreviewed : .all)
                return
            case .review, .openOnGitHub, .toggleStatus, .toggleComments, .toggleAgent: return
            default: break
            }
        }
        switch command {
        case .nextFile: if pull.tab == .comments { pull.selectAdjacentThread(1) } else { pull.selectAdjacentFile(1) }
        case .previousFile:
            if pull.tab == .comments { pull.selectAdjacentThread(-1) } else { pull.selectAdjacentFile(-1) }
        case .nextChange: pull.goToChange(1)
        case .previousChange: pull.goToChange(-1)
        case .toggleTab: pull.showTab(pull.tab == .overview ? .changes : .overview)
        case .toggleAgent: pull.showTab(pull.tab == .agent ? .changes : .agent)
        case .toggleComments: pull.showTab(pull.tab == .comments ? .changes : .comments)
        case .filterFiles:
            pull.showTab(.changes)
            pull.focusFileFilter += 1
        case .toggleViewed: pull.toggleViewed()
        case .markViewed: pull.toggleViewed(advance: false)
        case .comment: pull.comment()
        case .review: if pull.detail != nil { app.showReview.toggle() }
        case .toggleLayout: app.setViewMode(app.viewMode == .unified ? .split : .unified)
        case .toggleCollapse: app.setCollapseUnchanged(!app.collapseUnchanged)
        case .toggleWrap: app.setWrapLines(!app.wrapLines)
        case .openOnGitHub: if let url = pull.detail?.summary.url { NSWorkspace.shared.open(url) }
        case .toggleStatus: pull.toggleStatus()
        case .togglePreview: pull.showTab(pull.tab == .preview ? .changes : .preview)
        case .togglePin:
            if let session = pull.session {
                app.togglePin(session)
            } else if let summary = pull.detail?.summary {
                app.togglePin(summary)
            }
        case .openQuickly: break
        }
    }

    /// Returns whether the key was used, in which case nothing else sees it.
    private func handle(_ event: NSEvent) -> Bool {
        // A key event names its window only while the app is active.
        let window = event.window ?? NSApp.mainWindow ?? NSApp.windows.first { $0.canBecomeMain }
        guard let app, let window, window.attachedSheet == nil, window.sheetParent == nil else { return false }
        let left = 123
        let right = 124
        let down = 125
        let up = 126
        let escape = 53
        let space = 49
        let code = Int(event.keyCode)

        if app.showQuickOpen {
            // The search field keeps these keys for itself, so they are taken here.
            switch code {
            case down: quickOpen?.move(1, app)
            case up: quickOpen?.move(-1, app)
            case escape: quickOpen?.close(app)
            default: return false
            }
            return true
        }
        if app.lightboxImage != nil {
            if code == escape {
                app.lightboxImage = nil
                return true
            }
            return false
        }

        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        // ⌘W closes a preview tab before it closes the window, as in a browser.
        if modifiers == [.command], event.charactersIgnoringModifiers?.lowercased() == "w",
            app.pull?.closePreviewTab() == true
        {
            return true
        }
        // ⌘[ / ⌘] (also emitted by mouse utilities using browser Back/Forward presets) go to the
        // preview browser when it is focused or under the pointer.
        if modifiers == [.command], let webView = previewTarget(in: window, event: event) {
            let chars = event.charactersIgnoringModifiers
            if chars == "[" {
                if webView.canGoBack { webView.goBack() }
                return true
            }
            if chars == "]" {
                if webView.canGoForward { webView.goForward() }
                return true
            }
        }
        // Selected text in a comment is still not typing.
        let typing = (window.firstResponder as? NSText)?.isEditable == true
        let inWebView =
            (window.firstResponder as? NSView).map { responder in
                sequence(first: responder, next: \.superview).contains { $0 is WKWebView }
            } ?? false
        // Mouse drivers and browser presets often emit ⌘← / ⌘→ for Back and Forward.
        if modifiers == [.command], !typing, !inWebView {
            if code == left {
                navigateBack(in: window, event: event)
                return true
            }
            if code == right {
                navigateForward(in: window, event: event)
                return true
            }
        }
        if let pull = app.pull, modifiers == [.control] || modifiers == [.control, .shift],
            event.charactersIgnoringModifiers?.lowercased() == "f"
        {
            // The ⌘ shortcuts are in the menus; these are their Control equivalents.
            if modifiers.contains(.shift) {
                pull.openSearch()
                return true
            }
            // In a text field ⌃F moves the cursor forward.
            if !typing {
                pull.openFind()
                return true
            }
            return false
        }

        guard modifiers.isEmpty || modifiers == [.shift] else { return false }
        // Typing in a text field, or in a web page, is typing, not a command.
        if typing || inWebView { return false }
        if code == escape {
            if app.pull?.cancel() == true { return true }
            guard app.showReview else { return false }
            app.showReview = false
            return true
        }
        // Space presses the focused button, which keyboard users rely on.
        if code == space, window.firstResponder is NSButton { return false }
        guard let characters = event.charactersIgnoringModifiers,
            let command = KeyCommand.from(characters: characters, shift: modifiers.contains(.shift))
        else {
            return false
        }
        run(command)
        return true
    }
}

struct AppCommands: Commands {
    let app: AppModel
    let keys: KeyCommands
    let updater: UpdaterModel
    @Environment(\.openWindow) private var openWindow

    private func item(_ command: KeyCommand, title: String? = nil) -> some View {
        Button(title ?? command.title) { keys.run(command) }
            .keyboardShortcut(KeyEquivalent(Character(command.rawValue)), modifiers: [])
    }

    private var activeBrowserTabs: PreviewTabs? {
        guard let pull = app.pull else { return nil }
        if pull.tab == .agent, let tabs = app.cachedAgentTabs(for: pull.ref) {
            return tabs
        }
        if pull.hasPreview, let tabs = app.cachedPreviewTabs(for: pull.ref) {
            return tabs
        }
        return app.cachedAgentTabs(for: pull.ref)
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open Quickly…") { app.showQuickOpen = true }
                .keyboardShortcut("k")
            Button("Refresh") { app.refresh() }
                .keyboardShortcut("r")
            #if DEBUG
            Divider()
            Button("Reload Changes") { DevReload.shared.reloadNow(app: app) }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            #endif
        }
        CommandGroup(after: .textEditing) {
            Divider()
            Button("Find…") { app.pull?.openFind() }
                .keyboardShortcut("f")
            Button("Find Next") { app.pull?.stepFind(1) }
                .keyboardShortcut("g")
            Button("Find Previous") { app.pull?.stepFind(-1) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
            Divider()
            Button("Find in Repository…") { app.pull?.openSearch() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
        }
        CommandGroup(after: .toolbar) {
            item(.toggleLayout)
            item(.toggleCollapse)
            item(.toggleWrap)
            Button(
                app.commentDisplayStyle == .floating
                    ? "Show Comments Inline"
                    : "Show Comments in Floating Windows"
            ) {
                app.setCommentDisplayStyle(app.commentDisplayStyle == .floating ? .inline : .floating)
            }
            Button("Show or Hide Search") { app.pull?.toggleSearch() }
                .keyboardShortcut("j")
            item(.toggleStatus)
            Divider()
        }
        CommandMenu("Go") {
            Button("Triage") { app.openTriage() }
                .keyboardShortcut("1", modifiers: [.command, .shift])
                .disabled(app.viewer == nil)
            Divider()
            Button("Back") { app.goBack() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!app.canGoBack)
            Button("Forward") { app.goForward() }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(!app.canGoForward)
            Divider()
            item(.nextFile)
            item(.previousFile)
            Divider()
            item(.nextChange)
            item(.previousChange)
            Divider()
            item(.toggleTab)
            item(.toggleAgent)
            item(.toggleComments)
            item(.togglePreview)
            item(.filterFiles)
            item(.openQuickly)
            Divider()
            item(.togglePin)
            item(.openOnGitHub)
        }
        CommandMenu("Review") {
            let staging = app.pull?.stagesFiles == true
            item(.toggleViewed, title: staging ? "Stage and Continue" : nil)
            item(.markViewed, title: staging ? "Stage or Unstage" : nil)
            item(.comment)
            Button("Comment on File") { app.pull?.commentOnFile() }.disabled(app.pull?.canCommentOnFile != true)
            Divider()
            item(.review)
            if let summary = app.pull?.detail?.summary,
                PullStateButtons.available(summary) || summary.viewerCanUpdate == true
            {
                Divider()
                if summary.viewerCanUpdate == true {
                    Button("Rename Pull Request", systemImage: "pencil") {
                        app.pull?.beginTitleEdit()
                    }
                }
                if PullStateButtons.available(summary) {
                    PullStateButtons(app: app, pull: summary)
                }
            }
        }
        CommandMenu("Browser") {
            let tabs = activeBrowserTabs
            let browser = tabs?.current
            Button("Back") { browser?.webView.goBack() }
                .disabled(browser?.canGoBack != true)
            Button("Forward") { browser?.webView.goForward() }
                .disabled(browser?.canGoForward != true)
            Button("Reload") { browser?.reload() }
                .disabled(browser == nil)
            Button("Hard Reload") { browser?.hardReload() }
                .disabled(browser == nil)
            Divider()
            Button("New Tab") { app.pull?.newPreviewTab() }
                .keyboardShortcut("t")
                .disabled(app.pull?.hasPreview != true)
            Button("Close Tab") { _ = app.pull?.closePreviewTab() }
                .disabled(app.pull?.tab != .preview || (tabs?.browsers.count ?? 0) <= 1)
            Button("Open in Default Browser") {
                if let url = browser?.url, !MCPURL.isMCP(url) { NSWorkspace.shared.open(url) }
            }
            .disabled(browser?.url == nil || MCPURL.isMCP(browser?.url))
            Divider()
            Button("View Sign-ins…") {
                openWindow(id: "browser-sign-ins")
            }
        }
        CommandGroup(after: .appInfo) {
            if updater.isAvailable {
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.canCheckForUpdates)
            }
            Divider()
            Button("Sign Out") { app.signOut() }
        }
    }
}
