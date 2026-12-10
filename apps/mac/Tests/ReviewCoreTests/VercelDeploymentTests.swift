import Foundation
import Testing

@testable import ReviewCore

@Suite("VercelDeployment")
struct VercelDeploymentTests {
    @Test("returns nil for non-Vercel response headers")
    func ignoresNonVercel() {
        let headers: [AnyHashable: Any] = [
            "Server": "nginx",
            "Date": "Thu, 10 Dec 2026 16:44:02 GMT",
        ]
        #expect(VercelResponseInfo.parse(headers: headers) == nil)
    }

    @Test("parses cached Vercel headers and derives Date minus Age timestamp")
    func parsesCachedHeaders() throws {
        let headers: [AnyHashable: Any] = [
            "Server": "Vercel",
            "Date": "Thu, 10 Dec 2026 16:44:02 GMT",
            "Age": "3600",
            "ETag": "\"abc123\"",
            "X-Vercel-Cache": "HIT",
            "X-Vercel-Id": "iad1::ljqwt-1796921041500-459007b3fc1b",
        ]
        let info = try #require(VercelResponseInfo.parse(headers: headers))
        #expect(info.region == "iad1")
        #expect(info.cacheStatus == "HIT")
        #expect(info.etag == "\"abc123\"")
        #expect(info.age == 3600)
        let responseDate = try #require(info.responseDate)
        let headerTimestamp = try #require(info.headerTimestamp)
        #expect(abs(responseDate.timeIntervalSince(headerTimestamp) - 3600) < 0.01)
    }

    @Test("prefers Last-Modified over Date minus Age when present")
    func prefersLastModified() throws {
        let headers: [AnyHashable: Any] = [
            "Server": "Vercel",
            "Date": "Thu, 10 Dec 2026 16:44:21 GMT",
            "Last-Modified": "Wed, 09 Dec 2026 12:48:46 GMT",
            "Age": "100",
        ]
        let info = try #require(VercelResponseInfo.parse(headers: headers))
        #expect(info.headerTimestamp == info.lastModified)
    }

    @Test("extracts deployment ID from headers, cookies, HTML, and inspector URL")
    func extractsDeploymentID() throws {
        let fromHeader = try #require(
            VercelResponseInfo.parse(headers: [
                "Server": "Vercel",
                "x-nextjs-deployment-id": "dpl_ABC123456",
            ]))
        #expect(fromHeader.deploymentID == "dpl_ABC123456")

        let fromCookie = try #require(
            VercelResponseInfo.parse(headers: [
                "Server": "Vercel",
                "Set-Cookie": "__vdpl=dpl_COOKIE123; Path=/; HttpOnly",
            ]))
        #expect(fromCookie.deploymentID == "dpl_COOKIE123")

        let fromHTML = try #require(
            VercelResponseInfo.parse(
                headers: ["Server": "Vercel"],
                html: "<html data-dpl-id=\"dpl_EPDaNvd9f1D6Arh2EthtjD3MRUKH\" lang=\"en\">"
            ))
        #expect(fromHTML.deploymentID == "dpl_EPDaNvd9f1D6Arh2EthtjD3MRUKH")

        let fromInspector = VercelResponseInfo.deploymentID(
            fromInspectorURL: "https://vercel.com/regbase/regbase-research/EPDaNvd9f1D6Arh2EthtjD3MRUKH"
        )
        #expect(fromInspector == "dpl_EPDaNvd9f1D6Arh2EthtjD3MRUKH")
        #expect(VercelResponseInfo.deploymentID(fromInspectorURL: "https://vercel.com/i/2") == nil)
    }

    @Test("detects out-of-date deployment from PR deployment ID mismatch and preserves old deployment timestamp")
    func outOfDateByDeploymentID() {
        let oldDate = Date(timeIntervalSince1970: 1_700_000_000)
        let newDate = Date(timeIntervalSince1970: 1_700_003_600)
        let loaded = VercelResponseInfo(
            deploymentID: "dpl_OLD12345",
            responseDate: oldDate.addingTimeInterval(60),
            region: "iad1"
        )
        let latestPage = PreviewPage(
            label: "web",
            url: URL(string: "https://web-git-feat.vercel.app")!,
            deploymentID: "dpl_NEW67890",
            deployedAt: newDate,
            deploymentReady: true,
            inspectorURL: URL(string: "https://vercel.com/acme/web/NEW67890")!
        )
        let status = VercelDeploymentStatus.resolve(
            loaded: loaded,
            latestPage: latestPage,
            knownDeploymentDates: ["dpl_OLD12345": oldDate]
        )
        #expect(status.isOutOfDate == true)
        #expect(status.timestamp == oldDate)
        #expect(status.latestDeploymentID == "dpl_NEW67890")
        #expect(status.latestTimestamp == newDate)
        #expect(status.deploymentURL == URL(string: "https://vercel.com/acme/web/OLD12345")!)
    }

    @Test("does not false-positive on dynamic SSR ETag changes")
    func noFalsePositiveOnDynamicSSR() {
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let loaded = VercelResponseInfo(responseDate: t1, etag: "\"a\"", cacheStatus: "MISS")
        let probe = VercelResponseInfo(responseDate: t1.addingTimeInterval(60), etag: "\"b\"", cacheStatus: "MISS")
        #expect(loaded.isSuperseded(by: probe) == false)

        let cachedLoaded = VercelResponseInfo(responseDate: t1, etag: "\"a\"", cacheStatus: "HIT")
        let cachedProbe = VercelResponseInfo(responseDate: t1.addingTimeInterval(60), etag: "\"b\"", cacheStatus: "HIT")
        #expect(cachedLoaded.isSuperseded(by: cachedProbe) == true)
    }
}
