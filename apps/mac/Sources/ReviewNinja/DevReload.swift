#if DEBUG
import AppKit
import Foundation
import SwiftUI

/// Snapshots and restores live window/navigation state across `dev-watch` relaunches.
/// Active only when `REVIEW_NINJA_DEV_WATCH=1` is set by `scripts/dev-watch.mjs`.
@MainActor
final class DevReload {
    static let shared = DevReload()

    struct Rect: Codable {
        var x: Double
        var y: Double
        var width: Double
        var height: Double

        init(_ rect: NSRect) {
            x = rect.origin.x
            y = rect.origin.y
            width = rect.size.width
            height = rect.size.height
        }

        var nsRect: NSRect {
            NSRect(x: x, y: y, width: width, height: height)
        }
    }

    struct Snapshot: Codable {
        var showingTriage: Bool
        var mainFrame: Rect?
        var settingsOpen: Bool
        var settingsTab: SettingsTab
        var settingsTopLeft: Point?
        var settingsExpandedSections: [String]
        var settingsExpandedTriage: [String]
        var browserSignInsOpen: Bool
        var browserSignInsFrame: Rect?
        var frontWindow: String?
    }

    struct Point: Codable {
        var x: Double
        var y: Double

        init(_ point: NSPoint) {
            x = point.x
            y = point.y
        }

        var nsPoint: NSPoint {
            NSPoint(x: x, y: y)
        }
    }

    private let isWatching: Bool
    let isReloadLaunch: Bool
    private let shouldFocusOnReload: Bool
    private let stateFileURL: URL?

    private var signalSource: DispatchSourceSignal?
    private var pendingExpandedSections: Set<String>?
    private var pendingExpandedTriage: Set<String>?
    private var didRestore = false

    var settingsOpen = false
    var settingsExpandedSections: Set<String> = []
    var settingsExpandedTriage: Set<String> = []

    /// Whether the app should steal keyboard focus on launch.
    /// Initial launches activate normally; automatic watch reloads bring windows forward without
    /// pulling focus out of the editor unless `REVIEW_NINJA_DEV_FOCUS=1` is set.
    static var shouldActivateOnLaunch: Bool {
        let env = ProcessInfo.processInfo.environment
        guard env["REVIEW_NINJA_DEV_RELOAD"] == "1" else { return true }
        return env["REVIEW_NINJA_DEV_FOCUS"] == "1"
    }

    private init() {
        let env = ProcessInfo.processInfo.environment
        isWatching = env["REVIEW_NINJA_DEV_WATCH"] == "1"
        isReloadLaunch = env["REVIEW_NINJA_DEV_RELOAD"] == "1"
        shouldFocusOnReload = env["REVIEW_NINJA_DEV_FOCUS"] == "1"
        if let path = env["REVIEW_NINJA_DEV_STATE_FILE"], !path.isEmpty {
            stateFileURL = URL(fileURLWithPath: path)
        } else {
            stateFileURL = nil
        }
    }

    func installSignalHandler(app: AppModel) {
        guard isWatching, signalSource == nil else { return }
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { [weak self, weak app] in
            MainActor.assumeIsolated {
                guard let self, let app else {
                    exit(0)
                }
                self.saveSnapshot(app: app)
                app.flushPlaces()
                NSApp.terminate(nil)
                // If a modal sheet or menu tracking prevents normal termination, exit cleanly anyway
                // since state and places are already flushed.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    exit(0)
                }
            }
        }
        source.resume()
        signalSource = source
    }

    func saveSnapshot(app: AppModel) {
        guard isWatching, let stateFileURL else { return }
        let mainWin = findMainWindow()
        let settingsWin = findSettingsWindow()
        let signInsWin = findBrowserSignInsWindow()
        let settingsVisible = settingsOpen || (settingsWin?.isVisible == true)
        let signInsVisible = signInsWin?.isVisible == true

        let keyWin = NSApp.keyWindow ?? NSApp.mainWindow
        let frontWindow: String?
        if let keyWin, keyWin === settingsWin {
            frontWindow = "settings"
        } else if let keyWin, keyWin === signInsWin {
            frontWindow = "browser-sign-ins"
        } else if let keyWin, keyWin === mainWin {
            frontWindow = "main"
        } else if settingsVisible {
            frontWindow = "settings"
        } else {
            frontWindow = "main"
        }

        let settingsTopLeft: Point? = settingsWin.map { win in
            Point(NSPoint(x: win.frame.minX, y: win.frame.maxY))
        }

        let snapshot = Snapshot(
            showingTriage: app.showingTriage,
            mainFrame: mainWin.map { Rect($0.frame) },
            settingsOpen: settingsVisible,
            settingsTab: app.settingsTab,
            settingsTopLeft: settingsTopLeft,
            settingsExpandedSections: Array(settingsExpandedSections).sorted(),
            settingsExpandedTriage: Array(settingsExpandedTriage).sorted(),
            browserSignInsOpen: signInsVisible,
            browserSignInsFrame: signInsWin.map { Rect($0.frame) },
            frontWindow: frontWindow
        )

        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: stateFileURL, options: .atomic)
        }
    }

    /// Loads and applies pre-start state (Triage mode, Settings tab, expanded Settings rows)
    /// before `app.start()` runs, returning the snapshot for window restoration.
    func consumeSnapshotAndPrepare(app: AppModel) -> Snapshot? {
        guard isWatching, isReloadLaunch, !didRestore, let stateFileURL else { return nil }
        didRestore = true
        guard let data = try? Data(contentsOf: stateFileURL),
            let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data)
        else {
            return nil
        }

        app.settingsTab = snapshot.settingsTab
        pendingExpandedSections = Set(snapshot.settingsExpandedSections)
        pendingExpandedTriage = Set(snapshot.settingsExpandedTriage)
        settingsExpandedSections = Set(snapshot.settingsExpandedSections)
        settingsExpandedTriage = Set(snapshot.settingsExpandedTriage)

        if snapshot.showingTriage {
            app.openTriage()
        }

        return snapshot
    }

    /// Restores window positions, auxiliary windows (Settings, Browser Sign-ins), and z-order.
    func restoreWindows(
        _ snapshot: Snapshot,
        openSettings: OpenSettingsAction,
        openWindow: OpenWindowAction
    ) async {
        // Let SwiftUI finish creating the initial main window.
        try? await Task.sleep(for: .milliseconds(40))

        if let mainFrame = snapshot.mainFrame, let mainWin = findMainWindow(),
            frameIntersectsVisibleScreen(mainFrame.nsRect)
        {
            mainWin.setFrame(mainFrame.nsRect, display: true)
        }

        if snapshot.browserSignInsOpen {
            openWindow(id: "browser-sign-ins")
        }

        if snapshot.settingsOpen {
            openSettings()
        }

        if snapshot.settingsOpen || snapshot.browserSignInsOpen {
            // Wait briefly for SwiftUI scenes to materialize their NSWindows.
            for _ in 0..<15 {
                let settingsReady = !snapshot.settingsOpen || findSettingsWindow() != nil
                let signInsReady = !snapshot.browserSignInsOpen || findBrowserSignInsWindow() != nil
                if settingsReady && signInsReady { break }
                try? await Task.sleep(for: .milliseconds(25))
            }

            if let signInsFrame = snapshot.browserSignInsFrame, let signInsWin = findBrowserSignInsWindow(),
                frameIntersectsVisibleScreen(signInsFrame.nsRect)
            {
                signInsWin.setFrame(signInsFrame.nsRect, display: true)
            }

            if let topLeft = snapshot.settingsTopLeft, let settingsWin = findSettingsWindow() {
                let probe = NSRect(
                    x: topLeft.x,
                    y: topLeft.y - settingsWin.frame.height,
                    width: settingsWin.frame.width,
                    height: settingsWin.frame.height
                )
                if frameIntersectsVisibleScreen(probe) {
                    settingsWin.setFrameTopLeftPoint(topLeft.nsPoint)
                }
            }
        }

        if !shouldFocusOnReload {
            // Bring restored windows forward visually without stealing keyboard focus from the editor.
            let mainWin = findMainWindow()
            let signInsWin = snapshot.browserSignInsOpen ? findBrowserSignInsWindow() : nil
            let settingsWin = snapshot.settingsOpen ? findSettingsWindow() : nil

            let ordered: [NSWindow?]
            switch snapshot.frontWindow {
            case "settings":
                ordered = [mainWin, signInsWin, settingsWin]
            case "browser-sign-ins":
                ordered = [mainWin, settingsWin, signInsWin]
            default:
                ordered = [signInsWin, settingsWin, mainWin]
            }
            for win in ordered.compactMap({ $0 }) {
                win.orderFrontRegardless()
            }
        }
    }

    func settingsDidAppear(
        expandedSections: inout Set<String>,
        expandedTriage: inout Set<String>
    ) {
        settingsOpen = true
        if let sections = pendingExpandedSections {
            expandedSections.formUnion(sections)
            pendingExpandedSections = nil
        }
        if let triage = pendingExpandedTriage {
            expandedTriage.formUnion(triage)
            pendingExpandedTriage = nil
        }
        settingsExpandedSections = expandedSections
        settingsExpandedTriage = expandedTriage
    }

    func settingsDidDisappear() {
        settingsOpen = false
    }

    private func findSettingsWindow() -> NSWindow? {
        NSApp.windows.first { win in
            let id = win.identifier?.rawValue ?? ""
            return id.localizedCaseInsensitiveContains("Settings")
        }
    }

    private func findBrowserSignInsWindow() -> NSWindow? {
        NSApp.windows.first { win in
            win.identifier?.rawValue.hasPrefix("browser-sign-ins") == true
        }
    }

    private func findMainWindow() -> NSWindow? {
        if let byID = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }) {
            return byID
        }
        return NSApp.windows.first { win in
            win.canBecomeMain
                && win !== findSettingsWindow()
                && win !== findBrowserSignInsWindow()
        }
    }

    private func frameIntersectsVisibleScreen(_ rect: NSRect) -> Bool {
        NSScreen.screens.contains { $0.visibleFrame.intersects(rect) }
    }
}
#endif
