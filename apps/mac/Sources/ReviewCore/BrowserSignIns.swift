import Foundation

/// A snapshot of an HTTP cookie from the preview browser's website data store.
public struct BrowserCookieRecord: Equatable, Hashable, Sendable {
    public let domain: String
    public let name: String
    public let value: String
    public let expiresDate: Date?
    public let isHTTPOnly: Bool
    public let isSecure: Bool

    public init(
        domain: String,
        name: String,
        value: String = "",
        expiresDate: Date? = nil,
        isHTTPOnly: Bool = false,
        isSecure: Bool = false
    ) {
        self.domain = domain
        self.name = name
        self.value = value
        self.expiresDate = expiresDate
        self.isHTTPOnly = isHTTPOnly
        self.isSecure = isSecure
    }
}

/// A summary of a `WKWebsiteDataRecord` (domain display name + stored data type labels).
public struct BrowserDataRecord: Equatable, Hashable, Sendable {
    public let displayName: String
    public let dataTypes: Set<String>

    public init(displayName: String, dataTypes: Set<String>) {
        self.displayName = displayName
        self.dataTypes = dataTypes
    }
}

/// Non-sensitive metadata about a cookie shown when inspecting a sign-in or site entry.
public struct BrowserCookieSummary: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let domain: String
    public let expiresDate: Date?
    public let isHTTPOnly: Bool
    public let isSecure: Bool

    public init(
        name: String,
        domain: String,
        expiresDate: Date? = nil,
        isHTTPOnly: Bool = false,
        isSecure: Bool = false
    ) {
        self.id = "\(domain)|\(name)"
        self.name = name
        self.domain = domain
        self.expiresDate = expiresDate
        self.isHTTPOnly = isHTTPOnly
        self.isSecure = isSecure
    }
}

/// A detected active sign-in inside the preview browser.
public struct BrowserSignIn: Identifiable, Equatable, Hashable, Sendable {
    public enum Category: Int, Comparable, Equatable, Hashable, Sendable {
        case provider = 0
        case app = 1

        public static func < (lhs: Category, rhs: Category) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    public let id: String
    public let name: String
    public let domain: String
    public let relatedDomains: [String]
    public let category: Category
    public let detail: String?
    public let cookieCount: Int
    public let authCookieNames: [String]
    public let authCookies: [BrowserCookieSummary]
    public let dataTypes: [String]
    public let latestExpiry: Date?

    public var isSessionOnly: Bool { latestExpiry == nil }

    public init(
        id: String,
        name: String,
        domain: String,
        relatedDomains: [String],
        category: Category,
        detail: String? = nil,
        cookieCount: Int,
        authCookieNames: [String],
        authCookies: [BrowserCookieSummary] = [],
        dataTypes: [String] = [],
        latestExpiry: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.domain = domain
        self.relatedDomains = relatedDomains
        self.category = category
        self.detail = detail
        self.cookieCount = cookieCount
        self.authCookieNames = authCookieNames
        self.authCookies = authCookies
        self.dataTypes = dataTypes
        self.latestExpiry = latestExpiry
    }

    /// Whether a cookie's domain belongs to this sign-in entry (for targeted sign-out).
    public func matchesDomain(_ rawDomain: String) -> Bool {
        let normalized = BrowserSignInClassifier.normalizeDomain(rawDomain)
        if normalized == domain || normalized.hasSuffix(".\(domain)") { return true }
        return relatedDomains.contains { rel in
            normalized == rel || normalized.hasSuffix(".\(rel)")
        }
    }
}

/// A site holding browser storage (localStorage, IndexedDB, cookies) without a detected auth cookie.
public struct BrowserSiteData: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let displayName: String
    public let dataTypes: [String]
    public let cookies: [BrowserCookieSummary]

    public init(
        id: String,
        displayName: String,
        dataTypes: [String],
        cookies: [BrowserCookieSummary] = []
    ) {
        self.id = id
        self.displayName = displayName
        self.dataTypes = dataTypes
        self.cookies = cookies
    }
}

/// Result of inspecting the preview browser's cookies and website data records.
public struct BrowserSignInSnapshot: Equatable, Sendable {
    public let signIns: [BrowserSignIn]
    public let previewSignIns: [BrowserSignIn]
    public let otherSites: [BrowserSiteData]
    public let previewSites: [BrowserSiteData]

    public var previewCount: Int { previewSignIns.count + previewSites.count }
    public var hasPreviewEntries: Bool { previewCount > 0 }
    public var isEmpty: Bool {
        signIns.isEmpty && previewSignIns.isEmpty && otherSites.isEmpty && previewSites.isEmpty
    }

    public static let empty = BrowserSignInSnapshot(signIns: [], previewSignIns: [], otherSites: [], previewSites: [])

    public init(
        signIns: [BrowserSignIn],
        previewSignIns: [BrowserSignIn] = [],
        otherSites: [BrowserSiteData] = [],
        previewSites: [BrowserSiteData] = []
    ) {
        self.signIns = signIns
        self.previewSignIns = previewSignIns
        self.otherSites = otherSites
        self.previewSites = previewSites
    }
}

/// Classifies preview browser cookies and website data records into recognizable sign-ins
/// (Google, Vercel, GitHub, preview apps, etc.) while filtering out anonymous analytics/consent cookies.
public enum BrowserSignInClassifier {
    private struct KnownProvider {
        let id: String
        let name: String
        let domains: [String]
        let authCookies: Set<String>
        let authPrefixes: [String]
        let allowGenericAuthMatch: Bool

        init(
            id: String,
            name: String,
            domains: [String],
            authCookies: Set<String> = [],
            authPrefixes: [String] = [],
            allowGenericAuthMatch: Bool = true
        ) {
            self.id = id
            self.name = name
            self.domains = domains
            self.authCookies = Set(authCookies.map { $0.lowercased() })
            self.authPrefixes = authPrefixes.map { $0.lowercased() }
            self.allowGenericAuthMatch = allowGenericAuthMatch
        }

        func matchesHost(_ host: String) -> Bool {
            domains.contains { host == $0 || host.hasSuffix(".\($0)") }
        }
    }

    private static let providers: [KnownProvider] = [
        KnownProvider(
            id: "google.com",
            name: "Google",
            domains: ["google.com"],
            authCookies: [
                "sid", "ssid", "hsid", "apisid", "sapisid",
                "__secure-1psid", "__secure-3psid",
                "__secure-1papisid", "__secure-3papisid",
                "lsid", "osid", "__host-gapisid",
            ],
            allowGenericAuthMatch: false
        ),
        KnownProvider(
            id: "vercel.com",
            name: "Vercel",
            domains: ["vercel.com"],
            authCookies: [
                "authorization", "isloggedin",
                "__secure-next-auth.session-token", "next-auth.session-token",
            ],
            authPrefixes: ["__secure-next-auth.session-token.", "next-auth.session-token."],
            allowGenericAuthMatch: false
        ),
        KnownProvider(
            id: "github.com",
            name: "GitHub",
            domains: ["github.com"],
            authCookies: [
                "user_session", "__host-user_session_same_site", "dotcom_user",
            ],
            allowGenericAuthMatch: false
        ),
        KnownProvider(
            id: "apple.com",
            name: "Apple",
            domains: ["apple.com", "icloud.com"],
            authCookies: [
                "myacinfo", "acn01", "x-apple-webauth-token", "x-apple-webauth-user",
            ],
            allowGenericAuthMatch: false
        ),
        KnownProvider(
            id: "microsoft.com",
            name: "Microsoft",
            domains: ["microsoftonline.com", "live.com", "microsoft.com"],
            authCookies: [
                "estsauth", "estsauthpersistent", "estsauthlight", "mspssecauth", "wlssc", "rpstime",
            ],
            allowGenericAuthMatch: false
        ),
        KnownProvider(
            id: "supabase.com",
            name: "Supabase",
            domains: ["supabase.com", "supabase.co"],
            authCookies: ["sb-access-token", "sb-refresh-token", "supabase-auth-token"],
            authPrefixes: ["sb-"]
        ),
        KnownProvider(
            id: "clerk.com",
            name: "Clerk",
            domains: ["clerk.com", "clerk.accounts.dev", "clerk.dev"],
            authCookies: ["__session", "__client", "__client_uat"]
        ),
        KnownProvider(
            id: "auth0.com",
            name: "Auth0",
            domains: ["auth0.com"],
            authCookies: ["auth0", "auth0_compat", "appsession", "did"]
        ),
        KnownProvider(
            id: "okta.com",
            name: "Okta",
            domains: ["okta.com", "oktapreview.com"],
            authCookies: ["sid", "idx", "dt"]
        ),
        KnownProvider(id: "linear.app", name: "Linear", domains: ["linear.app"]),
        KnownProvider(id: "slack.com", name: "Slack", domains: ["slack.com"], authCookies: ["d"]),
        KnownProvider(id: "stripe.com", name: "Stripe", domains: ["stripe.com"]),
        KnownProvider(id: "figma.com", name: "Figma", domains: ["figma.com"], authCookies: ["__host-figma.authn"]),
        KnownProvider(id: "notion.so", name: "Notion", domains: ["notion.so"], authCookies: ["token_v2"]),
        KnownProvider(id: "x.com", name: "X", domains: ["x.com", "twitter.com"], authCookies: ["auth_token"]),
        KnownProvider(id: "discord.com", name: "Discord", domains: ["discord.com"]),
        KnownProvider(id: "atlassian.com", name: "Atlassian", domains: ["atlassian.com", "atlassian.net"]),
        KnownProvider(id: "aws.amazon.com", name: "AWS", domains: ["aws.amazon.com", "amazonaws.com"]),
        KnownProvider(id: "cloudflare.com", name: "Cloudflare", domains: ["cloudflare.com"]),
        KnownProvider(id: "workos.com", name: "WorkOS", domains: ["workos.com"]),
        KnownProvider(id: "firebaseapp.com", name: "Firebase", domains: ["firebaseapp.com"]),
        KnownProvider(id: "openai.com", name: "OpenAI", domains: ["openai.com", "chatgpt.com"]),
        KnownProvider(id: "claude.ai", name: "Claude", domains: ["claude.ai", "anthropic.com"], authCookies: ["sessionkey"]),
        KnownProvider(id: "cursor.com", name: "Cursor", domains: ["cursor.com"], authCookies: ["workoscursorsessiontoken"]),
        KnownProvider(id: "sentry.io", name: "Sentry", domains: ["sentry.io"]),
        KnownProvider(id: "posthog.com", name: "PostHog", domains: ["posthog.com"]),
        KnownProvider(id: "datadoghq.com", name: "Datadog", domains: ["datadoghq.com"]),
    ]

    /// Cookie names that are always anonymous/non-auth noise.
    private static let ignoredCookieNames: Set<String> = [
        "_vercel_sso_nonce", "_v-consent", "_v-visitor-id", "_v-visitor-id-renewed",
        "nid", "aec", "socs", "consent", "1p_jar", "otz", "ogpc", "dv", "g_state",
        "_ga", "_gid", "_gat", "_fbp", "_fbc", "_octo", "tz", "color_mode", "preferred_color_mode",
        "cf_clearance", "__cf_bm", "_cfuvid", "ak_bmsc", "bm_sz",
        "csrftoken", "csrf_token", "xsrf-token", "xsrf_token", "__host-next-auth.csrf-token", "next-auth.csrf-token",
        "__host-authjs.csrf-token", "authjs.csrf-token",
        "next-auth.callback-url", "__secure-next-auth.callback-url",
        "authjs.callback-url", "__secure-authjs.callback-url",
        "intercom-id", "intercom-session", "ajs_anonymous_id", "ph_phc",
    ]

    private static let noiseSubstrings: [String] = [
        "csrf", "xsrf", "nonce", "consent", "cookie", "analytics", "visitor",
        "tracking", "callback", "redirect", "locale", "theme", "color_mode",
        "utm_", "amplitude", "mixpanel", "hubspot", "intercom", "segment", "pk_id", "pk_ses",
    ]

    private static let exactGenericAuthNames: Set<String> = [
        "_vercel_jwt",
        "__session",
        "__client",
        "__client_uat",
        "connect.sid",
        "phpsessid",
        "jsessionid",
        "asp.net_sessionid",
        "_rails_session",
        "session_id",
        "sessionid",
        "sid",
        "auth_token",
        "access_token",
        "refresh_token",
        "id_token",
        "session_token",
        "next-auth.session-token",
        "__secure-next-auth.session-token",
        "authjs.session-token",
        "__secure-authjs.session-token",
        "better-auth.session_token",
        "__secure-better-auth.session_token",
    ]

    private static let genericAuthPrefixes: [String] = [
        "next-auth.session-token.",
        "__secure-next-auth.session-token.",
        "authjs.session-token.",
        "__secure-authjs.session-token.",
        "better-auth.session_token.",
        "__secure-better-auth.session_token.",
        "sb-",
    ]

    /// Hosting domains dedicated to ephemeral / branch preview deployments.
    private static let previewDomainSuffixes: [String] = [
        "vercel.app",
        "vercel.sh",
        "now.sh",
        "netlify.app",
        "netlify.live",
        "pages.dev",
        "workers.dev",
        "onrender.com",
        "fly.dev",
        "up.railway.app",
        "herokuapp.com",
        "amplifyapp.com",
        "web.app",
        "surge.sh",
        "preview.app",
        "ngrok-free.app",
        "ngrok.io",
        "trycloudflare.com",
    ]

    public static func normalizeDomain(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
        }
        return cleaned
    }

    /// Returns whether `rawDomain` looks like a preview deployment domain (e.g. `*.vercel.app`,
    /// `*.netlify.app`, `*.pages.dev`, `preview.*`, `pr-123.*`, or a known PR preview host).
    /// Known identity/service providers (Google, Vercel, GitHub, etc.) are never treated as preview domains.
    public static func isPreviewDomain(_ rawDomain: String, knownPreviewDomains: Set<String> = []) -> Bool {
        let host = normalizeDomain(rawDomain)
        guard !host.isEmpty else { return false }
        if providers.contains(where: { $0.matchesHost(host) }) { return false }

        for known in knownPreviewDomains {
            let normalizedKnown = normalizeDomain(known)
            guard !normalizedKnown.isEmpty else { continue }
            if host == normalizedKnown || host.hasSuffix(".\(normalizedKnown)") {
                return true
            }
        }

        if previewDomainSuffixes.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) {
            return true
        }

        let labels = host.split(separator: ".").map(String.init)
        if labels.count >= 3 {
            for label in labels.dropLast(2) {
                if label == "preview" || label == "previews" { return true }
                if label.hasPrefix("preview-") || label.hasPrefix("deploy-preview-") || label.hasSuffix("-preview") {
                    return true
                }
                if label.hasPrefix("pr-") {
                    let rest = label.dropFirst(3)
                    if let first = rest.first, first.isNumber { return true }
                }
            }
        }

        return false
    }

    public static func classify(
        cookies: [BrowserCookieRecord],
        dataRecords: [BrowserDataRecord] = [],
        knownPreviewDomains: Set<String> = [],
        now: Date = .now
    ) -> BrowserSignInSnapshot {
        let normalizedKnownPreviews = Set(knownPreviewDomains.map(normalizeDomain).filter { !$0.isEmpty })
        let activeCookies = cookies.filter { cookie in
            if let expires = cookie.expiresDate, expires <= now { return false }
            return !normalizeDomain(cookie.domain).isEmpty && !cookie.name.isEmpty
        }

        // Group cookies by canonical site/provider key.
        struct Bucket {
            let id: String
            let name: String
            let domain: String
            let category: BrowserSignIn.Category
            let provider: KnownProvider?
            var relatedDomains: Set<String> = []
            var cookies: [BrowserCookieRecord] = []
        }

        var buckets: [String: Bucket] = [:]

        for cookie in activeCookies {
            let host = normalizeDomain(cookie.domain)
            if let provider = providers.first(where: { $0.matchesHost(host) }) {
                var bucket = buckets[provider.id] ?? Bucket(
                    id: provider.id,
                    name: provider.name,
                    domain: provider.id,
                    category: .provider,
                    provider: provider
                )
                bucket.relatedDomains.insert(host)
                bucket.cookies.append(cookie)
                buckets[provider.id] = bucket
            } else {
                let groupKey = appGroupKey(for: host)
                var bucket = buckets[groupKey] ?? Bucket(
                    id: groupKey,
                    name: groupKey,
                    domain: groupKey,
                    category: .app,
                    provider: nil
                )
                bucket.relatedDomains.insert(host)
                bucket.cookies.append(cookie)
                buckets[groupKey] = bucket
            }
        }

        var signIns: [BrowserSignIn] = []
        var previewSignIns: [BrowserSignIn] = []
        var vercelProtectedPreviewDomains = Set<String>()

        for bucket in buckets.values {
            let hasVercelProtectionCookie = bucket.provider == nil && bucket.cookies.contains {
                let lower = $0.name.lowercased()
                return lower == "_vercel_jwt" || lower == "_vercel_sso_nonce"
            }
            if hasVercelProtectionCookie {
                vercelProtectedPreviewDomains.insert(bucket.domain)
                vercelProtectedPreviewDomains.formUnion(bucket.relatedDomains)
            }

            let authCookies = bucket.cookies.filter { cookie in
                isAuthCookie(cookie, provider: bucket.provider)
            }
            guard !authCookies.isEmpty else { continue }

            let detail = extractDetail(from: bucket.cookies, authCookies: authCookies, provider: bucket.provider)
            let latestExpiry = authCookies.compactMap(\.expiresDate).max()
            let authNames = Array(Set(authCookies.map(\.name))).sorted()
            let authSummaries = summarizeCookies(authCookies)
            let related = bucket.relatedDomains.sorted()
            var matchedDataTypes: Set<String> = ["Cookies"]
            for record in dataRecords {
                let recordHost = normalizeDomain(record.displayName)
                guard !recordHost.isEmpty else { continue }
                let matchesBucket =
                    recordHost == bucket.domain || recordHost.hasSuffix(".\(bucket.domain)")
                    || related.contains { recordHost == $0 || recordHost.hasSuffix(".\($0)") }
                if matchesBucket {
                    matchedDataTypes.formUnion(record.dataTypes)
                }
            }

            let entry = BrowserSignIn(
                id: bucket.id,
                name: bucket.name,
                domain: bucket.domain,
                relatedDomains: related,
                category: bucket.category,
                detail: detail,
                cookieCount: bucket.cookies.count,
                authCookieNames: authNames,
                authCookies: authSummaries,
                dataTypes: matchedDataTypes.sorted(),
                latestExpiry: latestExpiry
            )

            let isPreview = bucket.provider == nil && (
                hasVercelProtectionCookie
                    || isPreviewDomain(bucket.domain, knownPreviewDomains: normalizedKnownPreviews)
                    || bucket.relatedDomains.contains { isPreviewDomain($0, knownPreviewDomains: normalizedKnownPreviews) }
            )
            if isPreview {
                previewSignIns.append(entry)
            } else {
                signIns.append(entry)
            }
        }

        let sortSignIns: (BrowserSignIn, BrowserSignIn) -> Bool = { lhs, rhs in
            if lhs.category != rhs.category { return lhs.category < rhs.category }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        signIns.sort(by: sortSignIns)
        previewSignIns.sort(by: sortSignIns)

        let allSignIns = signIns + previewSignIns
        let allKnownPreviews = normalizedKnownPreviews.union(vercelProtectedPreviewDomains)

        // Remaining website data records not already covered by a detected sign-in.
        var otherSites: [BrowserSiteData] = []
        var previewSites: [BrowserSiteData] = []
        var seenOther = Set<String>()
        for record in dataRecords {
            let name = normalizeDomain(record.displayName)
            guard !name.isEmpty, seenOther.insert(name).inserted else { continue }
            if allSignIns.contains(where: { $0.matchesDomain(name) }) { continue }
            let types = record.dataTypes.sorted()
            guard !types.isEmpty else { continue }
            let siteCookies = summarizeCookies(
                activeCookies.filter {
                    let host = normalizeDomain($0.domain)
                    return host == name || host.hasSuffix(".\(name)")
                }
            )
            let site = BrowserSiteData(id: name, displayName: record.displayName, dataTypes: types, cookies: siteCookies)
            if isPreviewDomain(name, knownPreviewDomains: allKnownPreviews) {
                previewSites.append(site)
            } else {
                otherSites.append(site)
            }
        }
        otherSites.sort { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        previewSites.sort { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }

        return BrowserSignInSnapshot(
            signIns: signIns,
            previewSignIns: previewSignIns,
            otherSites: otherSites,
            previewSites: previewSites
        )
    }

    private static func summarizeCookies(_ cookies: [BrowserCookieRecord]) -> [BrowserCookieSummary] {
        var byKey: [String: BrowserCookieSummary] = [:]
        for cookie in cookies {
            let host = normalizeDomain(cookie.domain)
            let summary = BrowserCookieSummary(
                name: cookie.name,
                domain: host,
                expiresDate: cookie.expiresDate,
                isHTTPOnly: cookie.isHTTPOnly,
                isSecure: cookie.isSecure
            )
            if let existing = byKey[summary.id] {
                let latestExpiry = [existing.expiresDate, summary.expiresDate].compactMap { $0 }.max()
                byKey[summary.id] = BrowserCookieSummary(
                    name: summary.name,
                    domain: summary.domain,
                    expiresDate: latestExpiry,
                    isHTTPOnly: existing.isHTTPOnly || summary.isHTTPOnly,
                    isSecure: existing.isSecure || summary.isSecure
                )
            } else {
                byKey[summary.id] = summary
            }
        }
        return byKey.values.sorted { lhs, rhs in
            let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.domain.localizedCaseInsensitiveCompare(rhs.domain) == .orderedAscending
        }
    }

    private static func appGroupKey(for host: String) -> String {
        // Keep individual `*.vercel.app` deployments and `localhost` distinct.
        if host.hasSuffix(".vercel.app") || host == "localhost" || host.hasPrefix("127.") {
            return host
        }
        if host.hasPrefix("www.") {
            return String(host.dropFirst(4))
        }
        return host
    }

    private static func isAuthCookie(_ cookie: BrowserCookieRecord, provider: KnownProvider?) -> Bool {
        let lower = cookie.name.lowercased()
        let value = cookie.value.trimmingCharacters(in: .whitespacesAndNewlines)

        if ignoredCookieNames.contains(lower) { return false }
        if lower == "logged_in", value.lowercased() == "no" || value == "0" || value.lowercased() == "false" {
            return false
        }
        if lower == "__client_uat", value == "0" || value.isEmpty {
            return false
        }

        if let provider {
            if provider.authCookies.contains(lower) { return true }
            if provider.authPrefixes.contains(where: { lower.hasPrefix($0) }) {
                if lower.hasPrefix("sb-") {
                    return lower.contains("auth-token")
                }
                return true
            }
            if !provider.allowGenericAuthMatch { return false }
        }

        if exactGenericAuthNames.contains(lower) { return true }
        if genericAuthPrefixes.contains(where: { lower.hasPrefix($0) }) {
            if lower.hasPrefix("sb-") {
                return lower.contains("auth-token")
            }
            return true
        }

        if noiseSubstrings.contains(where: { lower.contains($0) }) { return false }

        if lower.contains("session") || lower.contains("auth") || lower.contains("logged_in")
            || lower.contains("jwt") || lower.contains("access_token") || lower.contains("refresh_token")
            || lower.contains("id_token")
        {
            return true
        }

        return false
    }

    private static func extractDetail(
        from allCookies: [BrowserCookieRecord],
        authCookies: [BrowserCookieRecord],
        provider: KnownProvider?
    ) -> String? {
        if provider?.id == "github.com",
           let user = allCookies.first(where: { $0.name.lowercased() == "dotcom_user" })?.value
               .trimmingCharacters(in: .whitespacesAndNewlines),
           !user.isEmpty
        {
            return "@\(user)"
        }

        var tags: [String] = []
        let names = Set(authCookies.map { $0.name.lowercased() })
        if names.contains("_vercel_jwt") { tags.append("Vercel SSO") }
        if names.contains(where: { $0.hasPrefix("sb-") && $0.contains("auth-token") }) { tags.append("Supabase Auth") }
        if names.contains(where: { $0.contains("next-auth.session-token") || $0.contains("authjs.session-token") }) {
            tags.append("NextAuth")
        }
        if names.contains(where: { $0.contains("better-auth.session_token") }) { tags.append("Better Auth") }
        if names.contains("__session") || names.contains("__client_uat") {
            if provider?.id != "clerk.com" { tags.append("Clerk") }
        }

        return tags.isEmpty ? nil : tags.joined(separator: " · ")
    }
}
