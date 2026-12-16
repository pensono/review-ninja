import AppKit
import ReviewCore
import SwiftUI
import WebKit

/// Hosts the web UI of an AI coding agent session linked from a pull request (such as Cursor's "Open in Web").
struct AgentView: View {
    let tabs: PreviewTabs
    let sessions: [AgentSessionLink]
    @State private var copiedURL = false

    private var browser: PreviewBrowser { tabs.current }

    private var activeSession: AgentSessionLink? {
        if let current = browser.url {
            let currentKey = normalizeURL(current)
            if let match = sessions.first(where: { normalizeURL($0.url) == currentKey }) {
                return match
            }
        }
        return sessions.first
    }

    var body: some View {
        VStack(spacing: 0) {
            if !tabs.activeRoot.popups.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        PreviewSplitTabButton(
                            tab: tabs.activeRoot,
                            tabActive: true,
                            selectMain: { tabs.selectMain(at: tabs.active) },
                            selectPopup: { popupIndex in tabs.selectPopup(popupIndex, in: tabs.active) },
                            closePopup: { popupIndex in tabs.closePopup(popupIndex, in: tabs.active) }
                        )
                    }
                    .padding(.vertical, 1)
                }
                .padding(.horizontal, 10)
                .padding(.top, 6)
            }
            toolbar
            Divider()
            if sessions.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(sessions, id: \.url) { session in
                            sessionChip(session)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                }
                Divider()
            }
            ZStack(alignment: .top) {
                WebViewHost(webView: browser.webView)
                    .overlay { if let failure = browser.failure { failed(failure.message) } }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if browser.isLoading, browser.progress > 0, browser.progress < 1 {
                    GeometryReader { proxy in
                        Rectangle()
                            .fill(Color.accentColor)
                            .frame(width: proxy.size.width * browser.progress, height: 2)
                            .animation(.easeOut(duration: 0.15), value: browser.progress)
                    }
                    .frame(height: 2)
                    .allowsHitTesting(false)
                }
            }
        }
        .background {
            PreviewContainerAnchor { tabs.containerView = $0 }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                Button {
                    browser.webView.goBack()
                } label: {
                    Image(systemName: "chevron.left")
                        .frame(width: 24, height: 24)
                }
                .disabled(!browser.canGoBack)
                .help("Back")
                .accessibilityLabel("Back")

                Button {
                    browser.webView.goForward()
                } label: {
                    Image(systemName: "chevron.right")
                        .frame(width: 24, height: 24)
                }
                .disabled(!browser.canGoForward)
                .help("Forward")
                .accessibilityLabel("Forward")

                Button {
                    if browser.isLoading { browser.webView.stopLoading() } else { browser.reload() }
                } label: {
                    Image(systemName: browser.isLoading ? "xmark" : "arrow.clockwise")
                        .frame(width: 24, height: 24)
                }
                .help(browser.isLoading ? "Stop" : "Reload")
                .accessibilityLabel(browser.isLoading ? "Stop" : "Reload")
            }

            HStack(spacing: 6) {
                if let provider = activeSession?.provider {
                    Text(provider)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
                Text(displayLocation)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color(nsColor: .separatorColor))
            }

            HStack(spacing: 2) {
                if let url = browser.url {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url.absoluteString, forType: .string)
                        copiedURL = true
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(1.5))
                            copiedURL = false
                        }
                    } label: {
                        Image(systemName: copiedURL ? "checkmark" : "link")
                            .frame(width: 24, height: 24)
                    }
                    .help(copiedURL ? "Copied" : "Copy Link")
                    .accessibilityLabel("Copy Link")

                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        Image(systemName: "arrow.up.right.square")
                            .frame(width: 24, height: 24)
                    }
                    .help("Open in Default Browser")
                    .accessibilityLabel("Open in Default Browser")
                }
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.panel)
    }

    private var displayLocation: String {
        if let title = browser.title, !title.isEmpty {
            return title
        }
        return browser.url?.absoluteString ?? activeSession?.url.absoluteString ?? ""
    }

    private func sessionChip(_ session: AgentSessionLink) -> some View {
        let active = browser.url.map { normalizeURL($0) == normalizeURL(session.url) } ?? false
        return Button {
            browser.load(session.url)
        } label: {
            Text(session.label)
                .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? .primary : .secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(
                    active ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }

    private func failed(_ message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 26))
                .foregroundStyle(.secondary)
            Text("Couldn't load agent session")
                .font(.system(size: 14, weight: .semibold))
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            HStack(spacing: 8) {
                Button("Try Again") { browser.reload() }
                    .controlSize(.small)
                if let url = browser.url {
                    Button("Open in Default Browser") { NSWorkspace.shared.open(url) }
                        .controlSize(.small)
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func normalizeURL(_ url: URL) -> String {
        url.absoluteString.lowercased().replacing(#/\/+$/#, with: "")
    }
}
