import Foundation
import Testing

@testable import ReviewCore

@Suite("BrowserSignIns")
struct BrowserSignInsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("recognizes Google, Vercel, and GitHub sign-ins and ignores anonymous noise cookies")
    func recognizesKnownProvidersAndFiltersNoise() {
        let future = now.addingTimeInterval(86_400 * 30)
        let cookies = [
            // Google signed in across subdomains
            BrowserCookieRecord(domain: ".google.com", name: "__Secure-1PSID", value: "tok", expiresDate: future, isHTTPOnly: true, isSecure: true),
            BrowserCookieRecord(domain: "accounts.google.com", name: "LSID", value: "tok", expiresDate: future, isHTTPOnly: true, isSecure: true),
            BrowserCookieRecord(domain: ".google.com", name: "NID", value: "anon", expiresDate: future),
            // Vercel signed in + anonymous consent cookies
            BrowserCookieRecord(domain: ".vercel.com", name: "authorization", value: "jwt", expiresDate: future, isHTTPOnly: true, isSecure: true),
            BrowserCookieRecord(domain: ".vercel.com", name: "_v-consent", value: "1", expiresDate: future),
            // GitHub signed in with username hint
            BrowserCookieRecord(domain: "github.com", name: "user_session", value: "sess", expiresDate: future, isHTTPOnly: true, isSecure: true),
            BrowserCookieRecord(domain: ".github.com", name: "dotcom_user", value: "ethan", expiresDate: future),
            // Anonymous analytics-only site should NOT appear as signed in
            BrowserCookieRecord(domain: ".example.com", name: "_ga", value: "123", expiresDate: future),
            BrowserCookieRecord(domain: "example.com", name: "csrf_token", value: "abc", expiresDate: future),
        ]

        let snapshot = BrowserSignInClassifier.classify(cookies: cookies, now: now)
        #expect(snapshot.signIns.map(\.name) == ["GitHub", "Google", "Vercel"])
        #expect(snapshot.previewSignIns.isEmpty)
        #expect(snapshot.signIns.first { $0.id == "github.com" }?.detail == "@ethan")
        #expect(snapshot.signIns.first { $0.id == "google.com" }?.relatedDomains == ["accounts.google.com", "google.com"])
    }

    @Test("ignores anonymous Vercel SSO nonce and expired cookies")
    func ignoresVercelNonceAndExpiredCookies() {
        let future = now.addingTimeInterval(3600)
        let past = now.addingTimeInterval(-60)
        let cookies = [
            BrowserCookieRecord(domain: "vercel.com", name: "_vercel_sso_nonce", value: "xyz", expiresDate: future),
            BrowserCookieRecord(domain: "vercel.com", name: "_v-visitor-id", value: "abc", expiresDate: future),
            BrowserCookieRecord(domain: ".google.com", name: "SID", value: "old", expiresDate: past),
            BrowserCookieRecord(domain: "app.example.com", name: "__client_uat", value: "0", expiresDate: future),
            BrowserCookieRecord(domain: "github.com", name: "logged_in", value: "no", expiresDate: future),
        ]

        let snapshot = BrowserSignInClassifier.classify(cookies: cookies, now: now)
        #expect(snapshot.signIns.isEmpty)
        #expect(snapshot.previewSignIns.isEmpty)
    }

    @Test("routes preview deployments (sign-ins and stored data) into the hidden preview lists")
    func routesPreviewDomainsIntoPreviewLists() {
        let future = now.addingTimeInterval(3600)
        let cookies = [
            BrowserCookieRecord(
                domain: "regbase-research-git-feat.vercel.app",
                name: "_vercel_jwt",
                value: "eyJ...",
                expiresDate: future,
                isHTTPOnly: true,
                isSecure: true
            ),
            BrowserCookieRecord(
                domain: "regbase-research-git-feat.vercel.app",
                name: "sb-proj-auth-token.0",
                value: "base64-...",
                expiresDate: future,
                isSecure: true
            ),
            BrowserCookieRecord(
                domain: "pr-42.acme.dev",
                name: "next-auth.session-token",
                value: "sess",
                expiresDate: future,
                isHTTPOnly: true,
                isSecure: true
            ),
            BrowserCookieRecord(
                domain: "custom-staging.acme.dev",
                name: "_vercel_jwt",
                value: "eyJ...",
                expiresDate: future,
                isHTTPOnly: true,
                isSecure: true
            ),
            BrowserCookieRecord(
                domain: "app.acme.dev",
                name: "next-auth.session-token",
                value: "prod-sess",
                expiresDate: future,
                isHTTPOnly: true,
                isSecure: true
            ),
        ]
        let records = [
            BrowserDataRecord(displayName: "regbase-research-git-feat.vercel.app", dataTypes: ["Cookies", "Local Storage"]),
            BrowserDataRecord(displayName: "branch-12.pages.dev", dataTypes: ["Cache", "Local Storage"]),
            BrowserDataRecord(displayName: "known-preview.acme.dev", dataTypes: ["Local Storage"]),
            BrowserDataRecord(displayName: "cdn.example.net", dataTypes: ["Cache"]),
        ]

        let snapshot = BrowserSignInClassifier.classify(
            cookies: cookies,
            dataRecords: records,
            knownPreviewDomains: ["known-preview.acme.dev"],
            now: now
        )

        #expect(snapshot.signIns.map(\.name) == ["app.acme.dev"])
        #expect(snapshot.previewSignIns.map(\.name) == [
            "custom-staging.acme.dev",
            "pr-42.acme.dev",
            "regbase-research-git-feat.vercel.app",
        ])
        #expect(
            snapshot.previewSignIns.first { $0.name == "regbase-research-git-feat.vercel.app" }?.detail
                == "Vercel SSO · Supabase Auth"
        )
        let regbase = snapshot.previewSignIns.first { $0.name == "regbase-research-git-feat.vercel.app" }
        #expect(regbase?.dataTypes == ["Cookies", "Local Storage"])
        #expect(regbase?.authCookies.map(\.name) == ["_vercel_jwt", "sb-proj-auth-token.0"])
        #expect(regbase?.authCookies.first { $0.name == "_vercel_jwt" }?.isHTTPOnly == true)
        #expect(snapshot.previewSites.map(\.displayName) == ["branch-12.pages.dev", "known-preview.acme.dev"])
        #expect(snapshot.otherSites.map(\.displayName) == ["cdn.example.net"])
    }

    @Test("preview domain heuristics detect hosting platforms and preview subdomains without catching providers")
    func detectsPreviewDomainHeuristics() {
        #expect(BrowserSignInClassifier.isPreviewDomain("my-app-git-main.vercel.app"))
        #expect(BrowserSignInClassifier.isPreviewDomain("vercel.app"))
        #expect(BrowserSignInClassifier.isPreviewDomain("deploy-preview-88--site.netlify.app"))
        #expect(BrowserSignInClassifier.isPreviewDomain("abc123.docs.pages.dev"))
        #expect(BrowserSignInClassifier.isPreviewDomain("preview.company.com"))
        #expect(BrowserSignInClassifier.isPreviewDomain("feat-x.preview.company.com"))
        #expect(BrowserSignInClassifier.isPreviewDomain("pr-104.company.com"))
        #expect(BrowserSignInClassifier.isPreviewDomain("app-preview.company.com"))
        #expect(BrowserSignInClassifier.isPreviewDomain("staging.company.com", knownPreviewDomains: ["staging.company.com"]))

        #expect(!BrowserSignInClassifier.isPreviewDomain("vercel.com"))
        #expect(!BrowserSignInClassifier.isPreviewDomain("google.com"))
        #expect(!BrowserSignInClassifier.isPreviewDomain("github.com"))
        #expect(!BrowserSignInClassifier.isPreviewDomain("app.company.com"))
        #expect(!BrowserSignInClassifier.isPreviewDomain("localhost"))
        #expect(!BrowserSignInClassifier.isPreviewDomain("vercel.com", knownPreviewDomains: ["vercel.com"]))
    }
}
