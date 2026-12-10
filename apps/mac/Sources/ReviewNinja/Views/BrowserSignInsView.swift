import AppKit
import Observation
import ReviewCore
import SwiftUI
import WebKit

/// Loads and manages active sign-ins stored in the preview browser's persistent `WKWebsiteDataStore`.
@MainActor
@Observable
final class BrowserSignInsModel {
    private(set) var snapshot: BrowserSignInSnapshot = .empty
    private(set) var isLoading = false
    private(set) var busyIDs: Set<String> = []
    @ObservationIgnored private var rawCookies: [HTTPCookie] = []
    @ObservationIgnored private var rawRecords: [WKWebsiteDataRecord] = []
    @ObservationIgnored private var lastKnownPreviewDomains: Set<String> = []

    func refresh(knownPreviewDomains: Set<String>? = nil) async {
        if let knownPreviewDomains {
            lastKnownPreviewDomains = knownPreviewDomains
        }
        isLoading = true
        defer { isLoading = false }

        let store = WKWebsiteDataStore.default()
        let cookies = await store.httpCookieStore.allCookies()
        let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        rawCookies = cookies
        rawRecords = records

        let cookieRecords = cookies.map { cookie in
            BrowserCookieRecord(
                domain: cookie.domain,
                name: cookie.name,
                value: cookie.value,
                expiresDate: cookie.expiresDate,
                isHTTPOnly: cookie.isHTTPOnly,
                isSecure: cookie.isSecure
            )
        }
        let dataRecords = records.map { record in
            BrowserDataRecord(
                displayName: record.displayName,
                dataTypes: Set(record.dataTypes.compactMap(Self.friendlyDataType))
            )
        }
        snapshot = BrowserSignInClassifier.classify(
            cookies: cookieRecords,
            dataRecords: dataRecords,
            knownPreviewDomains: lastKnownPreviewDomains
        )
    }

    func signOut(_ signIn: BrowserSignIn) async {
        busyIDs.insert(signIn.id)
        defer { busyIDs.remove(signIn.id) }

        let store = WKWebsiteDataStore.default()
        let matchingCookies = rawCookies.filter { signIn.matchesDomain($0.domain) }
        for cookie in matchingCookies {
            await store.httpCookieStore.deleteCookie(cookie)
        }

        let matchingRecords = rawRecords.filter { signIn.matchesDomain($0.displayName) }
        if !matchingRecords.isEmpty {
            await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: matchingRecords)
        }

        await refresh()
    }

    func clearSiteData(_ site: BrowserSiteData) async {
        busyIDs.insert(site.id)
        defer { busyIDs.remove(site.id) }

        let store = WKWebsiteDataStore.default()
        let target = BrowserSignInClassifier.normalizeDomain(site.displayName)
        let matchingCookies = rawCookies.filter {
            let host = BrowserSignInClassifier.normalizeDomain($0.domain)
            return host == target || host.hasSuffix(".\(target)")
        }
        for cookie in matchingCookies {
            await store.httpCookieStore.deleteCookie(cookie)
        }

        let matchingRecords = rawRecords.filter {
            BrowserSignInClassifier.normalizeDomain($0.displayName) == target
        }
        if !matchingRecords.isEmpty {
            await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: matchingRecords)
        }

        await refresh()
    }

    func clearAllPreviews() async {
        isLoading = true
        defer { isLoading = false }

        let store = WKWebsiteDataStore.default()
        let previewSignIns = snapshot.previewSignIns
        let previewSiteTargets = Set(snapshot.previewSites.map { BrowserSignInClassifier.normalizeDomain($0.displayName) })

        let matchingCookies = rawCookies.filter { cookie in
            let host = BrowserSignInClassifier.normalizeDomain(cookie.domain)
            if previewSignIns.contains(where: { $0.matchesDomain(host) }) { return true }
            return previewSiteTargets.contains { host == $0 || host.hasSuffix(".\($0)") }
        }
        for cookie in matchingCookies {
            await store.httpCookieStore.deleteCookie(cookie)
        }

        let matchingRecords = rawRecords.filter { record in
            let host = BrowserSignInClassifier.normalizeDomain(record.displayName)
            if previewSignIns.contains(where: { $0.matchesDomain(host) }) { return true }
            return previewSiteTargets.contains(host)
        }
        if !matchingRecords.isEmpty {
            await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: matchingRecords)
        }

        await refresh()
    }

    func signOutAll() async {
        isLoading = true
        defer { isLoading = false }

        let store = WKWebsiteDataStore.default()
        for cookie in rawCookies {
            await store.httpCookieStore.deleteCookie(cookie)
        }
        if !rawRecords.isEmpty {
            await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: rawRecords)
        }
        await refresh()
    }

    private static func friendlyDataType(_ type: String) -> String? {
        switch type {
        case WKWebsiteDataTypeCookies: "Cookies"
        case WKWebsiteDataTypeLocalStorage: "Local Storage"
        case WKWebsiteDataTypeSessionStorage: "Session Storage"
        case WKWebsiteDataTypeIndexedDBDatabases: "IndexedDB"
        case WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache: "Cache"
        case WKWebsiteDataTypeServiceWorkerRegistrations: "Service Workers"
        default: nil
        }
    }
}

/// Window showing every site/provider signed in inside the Preview browser, with per-site sign-out.
struct BrowserSignInsView: View {
    let app: AppModel
    @State private var model = BrowserSignInsModel()
    @State private var filter = ""
    @State private var showSignedIn = true
    @State private var showPreviewDomains = false
    @State private var showOtherSites = false
    @State private var confirmClearAll = false

    private var trimmedFilter: String {
        filter.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func matches(_ item: BrowserSignIn) -> Bool {
        guard !trimmedFilter.isEmpty else { return true }
        return item.name.localizedCaseInsensitiveContains(trimmedFilter)
            || item.domain.localizedCaseInsensitiveContains(trimmedFilter)
            || (item.detail?.localizedCaseInsensitiveContains(trimmedFilter) == true)
            || item.relatedDomains.contains { $0.localizedCaseInsensitiveContains(trimmedFilter) }
    }

    private func matches(_ site: BrowserSiteData) -> Bool {
        guard !trimmedFilter.isEmpty else { return true }
        return site.displayName.localizedCaseInsensitiveContains(trimmedFilter)
    }

    private var filteredSignIns: [BrowserSignIn] {
        model.snapshot.signIns.filter(matches)
    }

    private var filteredPreviewSignIns: [BrowserSignIn] {
        model.snapshot.previewSignIns.filter(matches)
    }

    private var filteredPreviewSites: [BrowserSiteData] {
        model.snapshot.previewSites.filter(matches)
    }

    private var filteredPreviewCount: Int {
        filteredPreviewSignIns.count + filteredPreviewSites.count
    }

    private var filteredOtherSites: [BrowserSiteData] {
        model.snapshot.otherSites.filter(matches)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .frame(minWidth: 460, minHeight: 360)
        .task { await model.refresh(knownPreviewDomains: app.knownPreviewDomains) }
        .confirmationDialog(
            "Sign out of all sites in the Preview browser?",
            isPresented: $confirmClearAll,
            titleVisibility: .visible
        ) {
            Button("Sign Out All", role: .destructive) {
                Task { await model.signOutAll() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This clears all cookies and site data stored in Review Ninja's Preview browser. Your GitHub app sign-in is not affected.")
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                TextField("Filter sign-ins", text: $filter)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                if !filter.isEmpty {
                    Button {
                        filter = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)) }

            Button {
                Task { await model.refresh(knownPreviewDomains: app.knownPreviewDomains) }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.borderless)
            .disabled(model.isLoading)
            .help("Refresh")

            if !model.snapshot.isEmpty {
                Button("Sign Out All…") {
                    confirmClearAll = true
                }
                .controlSize(.small)
                .disabled(model.isLoading)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var content: some View {
        if model.isLoading && model.snapshot.isEmpty {
            VStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Checking browser sign-ins…")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.snapshot.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "person.crop.circle.badge.checkmark")
                    .font(.system(size: 28))
                    .foregroundStyle(.tertiary)
                Text("No Browser Sign-ins")
                    .font(.system(size: 14, weight: .semibold))
                Text("When you sign in to Google, Vercel, or other sites in the Preview browser, they'll appear here.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if !filteredSignIns.isEmpty {
                        CollapsibleSection(
                            title: "Signed In (\(filteredSignIns.count))",
                            isExpanded: $showSignedIn
                        ) {
                            VStack(spacing: 0) {
                                ForEach(Array(filteredSignIns.enumerated()), id: \.element.id) { index, item in
                                    if index > 0 { Divider().padding(.leading, 44) }
                                    SignInRow(
                                        item: item,
                                        isBusy: model.busyIDs.contains(item.id),
                                        onSignOut: { Task { await model.signOut(item) } }
                                    )
                                }
                            }
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                            .overlay {
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6))
                            }
                        }
                    } else if !trimmedFilter.isEmpty {
                        if filteredPreviewCount == 0 && filteredOtherSites.isEmpty {
                            Text("No sign-ins match “\(trimmedFilter)”")
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 24)
                        } else {
                            Text("No main sign-ins match “\(trimmedFilter)”")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)
                        }
                    } else {
                        Text("No active account sign-ins detected.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                    }

                    if filteredPreviewCount > 0 {
                        CollapsibleSection(
                            title: "Preview Domains (\(filteredPreviewCount))",
                            isExpanded: $showPreviewDomains
                        ) {
                            VStack(spacing: 0) {
                                ForEach(Array(filteredPreviewSignIns.enumerated()), id: \.element.id) { index, item in
                                    if index > 0 { Divider().padding(.leading, 44) }
                                    SignInRow(
                                        item: item,
                                        isBusy: model.busyIDs.contains(item.id),
                                        onSignOut: { Task { await model.signOut(item) } }
                                    )
                                }
                                ForEach(Array(filteredPreviewSites.enumerated()), id: \.element.id) { index, site in
                                    if index > 0 || !filteredPreviewSignIns.isEmpty {
                                        Divider().padding(.leading, 12)
                                    }
                                    SiteDataRow(
                                        site: site,
                                        isBusy: model.busyIDs.contains(site.id),
                                        onClear: { Task { await model.clearSiteData(site) } }
                                    )
                                }
                            }
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                            .overlay {
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6))
                            }
                        } trailing: {
                            if showPreviewDomains {
                                Button("Clear All Previews") {
                                    Task { await model.clearAllPreviews() }
                                }
                                .controlSize(.small)
                                .disabled(model.isLoading)
                            }
                        }
                    }

                    if !filteredOtherSites.isEmpty {
                        CollapsibleSection(
                            title: "Other Sites with Stored Data (\(filteredOtherSites.count))",
                            isExpanded: $showOtherSites
                        ) {
                            VStack(spacing: 0) {
                                ForEach(Array(filteredOtherSites.enumerated()), id: \.element.id) { index, site in
                                    if index > 0 { Divider().padding(.leading, 12) }
                                    SiteDataRow(
                                        site: site,
                                        isBusy: model.busyIDs.contains(site.id),
                                        onClear: { Task { await model.clearSiteData(site) } }
                                    )
                                }
                            }
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                            .overlay {
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6))
                            }
                        }
                    }
                }
                .padding(14)
            }
        }
    }
}

private struct CollapsibleSection<Content: View, Trailing: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    @ViewBuilder let content: Content
    @ViewBuilder let trailing: Trailing

    init(
        title: String,
        isExpanded: Binding<Bool>,
        @ViewBuilder content: () -> Content,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self._isExpanded = isExpanded
        self.content = content()
        self.trailing = trailing()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { isExpanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .frame(width: 10)
                        Text(title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                trailing
            }

            if isExpanded {
                content
            }
        }
    }
}

private struct SiteDataRow: View {
    let site: BrowserSiteData
    let isBusy: Bool
    let onClear: () -> Void
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { isExpanded.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .frame(width: 10)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(site.displayName)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(site.dataTypes.joined(separator: " · "))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button("Clear", action: onClear)
                    .controlSize(.small)
                    .disabled(isBusy)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    DetailRow(label: "Domain") {
                        Text(site.displayName)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    DetailRow(label: "Stored Data") {
                        Text(site.dataTypes.joined(separator: ", "))
                            .font(.system(size: 11))
                    }
                    if !site.cookies.isEmpty {
                        CookieDetailList(
                            title: "Cookies (\(site.cookies.count))",
                            cookies: site.cookies,
                            primaryDomain: BrowserSignInClassifier.normalizeDomain(site.displayName)
                        )
                    } else {
                        DetailRow(label: "Cookies") {
                            Text("None (storage or cache only)")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.leading, 30)
                .padding(.trailing, 12)
                .padding(.top, 2)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.025))
            }
        }
    }
}

private struct SignInRow: View {
    let item: BrowserSignIn
    let isBusy: Bool
    let onSignOut: () -> Void
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { isExpanded.toggle() }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .frame(width: 10)

                        ProviderBadge(item: item)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(item.name)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if let detail = item.detail {
                                    Text(detail)
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Color.primary.opacity(0.06), in: Capsule())
                                        .lineLimit(1)
                                }
                            }
                            HStack(spacing: 6) {
                                if item.name.lowercased() != item.domain.lowercased() {
                                    Text(item.domain)
                                        .lineLimit(1)
                                    Text("·")
                                }
                                if let expiry = item.latestExpiry {
                                    Text("Expires \(expiry.formatted(date: .abbreviated, time: .omitted))")
                                } else {
                                    Text("Session")
                                }
                            }
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        }

                        Spacer(minLength: 8)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button("Sign Out", action: onSignOut)
                    .controlSize(.small)
                    .disabled(isBusy)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    if !item.relatedDomains.isEmpty {
                        DetailRow(label: item.relatedDomains.count == 1 ? "Domain" : "Domains") {
                            Text(item.relatedDomains.joined(separator: ", "))
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }

                    DetailRow(label: "Stored Data") {
                        let summary = item.dataTypes.isEmpty ? "Cookies" : item.dataTypes.joined(separator: ", ")
                        let cookieLabel = item.cookieCount == 1 ? "1 cookie" : "\(item.cookieCount) cookies"
                        Text("\(summary) (\(cookieLabel))")
                            .font(.system(size: 11))
                    }

                    if !item.authCookies.isEmpty {
                        CookieDetailList(
                            title: "Auth Cookies (\(item.authCookies.count))",
                            cookies: item.authCookies,
                            primaryDomain: item.domain
                        )
                    }
                }
                .padding(.leading, 48)
                .padding(.trailing, 12)
                .padding(.top, 2)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.025))
            }
        }
    }
}

private struct DetailRow<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 72, alignment: .leading)
            content
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct CookieDetailList: View {
    let title: String
    let cookies: [BrowserCookieSummary]
    let primaryDomain: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 4) {
                ForEach(cookies) { cookie in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(cookie.name)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)

                        if cookie.domain != primaryDomain {
                            Text(cookie.domain)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Spacer(minLength: 6)

                        if cookie.isHTTPOnly {
                            CookieFlagTag(text: "HttpOnly")
                        }
                        if cookie.isSecure {
                            CookieFlagTag(text: "Secure")
                        }
                        Text(cookie.expiresDate.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "Session")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.7), in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45))
            }
        }
    }
}

private struct CookieFlagTag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 3))
    }
}

private struct ProviderBadge: View {
    let item: BrowserSignIn

    private var tint: Color {
        switch item.id {
        case "google.com": Color(red: 0.26, green: 0.52, blue: 0.96)
        case "vercel.com": Color.primary
        case "github.com": Color.primary
        case "supabase.com": Color(red: 0.24, green: 0.81, blue: 0.56)
        case "clerk.com": Color(red: 0.42, green: 0.28, blue: 1.0)
        case "linear.app": Color(red: 0.37, green: 0.42, blue: 0.82)
        case "stripe.com": Color(red: 0.39, green: 0.36, blue: 1.0)
        case "slack.com": Color(red: 0.29, green: 0.08, blue: 0.29)
        case "apple.com": Color.primary
        case "microsoft.com": Color(red: 0.0, green: 0.47, blue: 0.84)
        case "cloudflare.com": Color(red: 0.95, green: 0.50, blue: 0.13)
        default: Color.accentColor
        }
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(tint.opacity(0.12))
                .frame(width: 26, height: 26)
            if item.id == "vercel.com" {
                Path { path in
                    path.move(to: CGPoint(x: 6, y: 1))
                    path.addLine(to: CGPoint(x: 11.5, y: 10.5))
                    path.addLine(to: CGPoint(x: 0.5, y: 10.5))
                    path.closeSubpath()
                }
                .fill(Color.primary)
                .frame(width: 12, height: 11)
            } else if item.category == .app {
                Image(systemName: "globe")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            } else {
                Text(String(item.name.prefix(1)).uppercased())
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(tint)
            }
        }
    }
}
