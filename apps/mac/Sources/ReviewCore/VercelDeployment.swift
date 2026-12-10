import Foundation

/// Deployment metadata extracted directly from Vercel HTTP response headers (and optional HTML snippet).
public struct VercelResponseInfo: Equatable, Hashable, Sendable {
    /// Normalized Vercel deployment ID (e.g. `dpl_EPDaNvd9f1D6Arh2EthtjD3MRUKH`), when present.
    public let deploymentID: String?
    /// Exact server timestamp when Vercel served this response (`Date` header, or `x-vercel-id` epoch fallback).
    public let responseDate: Date?
    /// `Last-Modified` header timestamp, when present.
    public let lastModified: Date?
    /// `Age` header value in seconds, when present.
    public let age: TimeInterval?
    /// `ETag` header value, when present.
    public let etag: String?
    /// Uppercased `x-vercel-cache` status (`HIT`, `MISS`, `PRERENDER`, `STALE`, etc.), when present.
    public let cacheStatus: String?
    /// Edge region code from `x-vercel-id` (e.g. `iad1`), when present.
    public let region: String?

    public init(
        deploymentID: String? = nil,
        responseDate: Date? = nil,
        lastModified: Date? = nil,
        age: TimeInterval? = nil,
        etag: String? = nil,
        cacheStatus: String? = nil,
        region: String? = nil
    ) {
        self.deploymentID = deploymentID
        self.responseDate = responseDate
        self.lastModified = lastModified
        self.age = age
        self.etag = etag
        self.cacheStatus = cacheStatus
        self.region = region
    }

    /// Best timestamp derivable purely from the Vercel HTTP response headers:
    /// `Last-Modified` if present, else `Date - Age` for cached responses (`Age > 0`), else `Date`.
    public var headerTimestamp: Date? {
        if let lastModified { return lastModified }
        if let responseDate, let age, age > 0 {
            return responseDate.addingTimeInterval(-age)
        }
        return responseDate
    }

    /// Returns a copy with `deploymentID` filled in (if not already present from headers).
    public func withDeploymentID(_ rawID: String?) -> VercelResponseInfo {
        guard deploymentID == nil, let normalized = Self.normalizeDeploymentID(rawID) else { return self }
        return VercelResponseInfo(
            deploymentID: normalized,
            responseDate: responseDate,
            lastModified: lastModified,
            age: age,
            etag: etag,
            cacheStatus: cacheStatus,
            region: region
        )
    }

    /// Whether a newer probe response from Vercel proves this loaded response is out of date.
    public func isSuperseded(by probe: VercelResponseInfo) -> Bool {
        if let loadedID = deploymentID, let probeID = probe.deploymentID {
            return loadedID != probeID
        }
        if let loadedMod = lastModified, let probeMod = probe.lastModified,
           probeMod.timeIntervalSince(loadedMod) > 1
        {
            return true
        }
        if let loadedETag = etag, let probeETag = probe.etag, loadedETag != probeETag,
           Self.isEdgeCached(cacheStatus), Self.isEdgeCached(probe.cacheStatus)
        {
            return true
        }
        return false
    }

    private static func isEdgeCached(_ status: String?) -> Bool {
        guard let status else { return false }
        return status == "HIT" || status == "PRERENDER" || status == "REVALIDATED"
    }

    /// Parses Vercel deployment metadata from raw HTTP response headers (case-insensitive) and an optional HTML snippet.
    /// Returns `nil` if the headers do not indicate a Vercel response (`Server: Vercel`, `x-vercel-id`, or `x-vercel-cache`).
    public static func parse(headers rawHeaders: [AnyHashable: Any], html: String? = nil) -> VercelResponseInfo? {
        var headers: [String: String] = [:]
        headers.reserveCapacity(rawHeaders.count)
        for (key, value) in rawHeaders {
            let name = String(describing: key).lowercased()
            let str = String(describing: value).trimmingCharacters(in: .whitespacesAndNewlines)
            if !str.isEmpty {
                headers[name] = str
            }
        }
        return parse(lowercasedHeaders: headers, html: html)
    }

    public static func parse(lowercasedHeaders headers: [String: String], html: String? = nil) -> VercelResponseInfo? {
        let server = headers["server"]?.lowercased() ?? ""
        let vercelID = headers["x-vercel-id"]
        let cacheStatus = headers["x-vercel-cache"]?.uppercased()

        let isVercel = server.contains("vercel") || vercelID != nil || cacheStatus != nil
        guard isVercel else { return nil }

        let parsedVercelID = vercelID.flatMap(parseVercelID)
        let responseDate = headers["date"].flatMap(parseHTTPDate) ?? parsedVercelID?.date
        let lastModified = headers["last-modified"].flatMap(parseHTTPDate)
        let age = headers["age"].flatMap(Double.init).flatMap { $0 >= 0 && $0.isFinite ? $0 : nil }
        let etag = headers["etag"].flatMap { $0.isEmpty ? nil : $0 }

        let headerDeploymentID =
            normalizeDeploymentID(headers["x-vercel-deployment-id"])
            ?? normalizeDeploymentID(headers["x-nextjs-deployment-id"])
            ?? normalizeDeploymentID(headers["x-deployment-id"])
            ?? headers["set-cookie"].flatMap(extractVdplCookie).flatMap(normalizeDeploymentID)
            ?? html.flatMap(extractDeploymentIDFromHTML)

        return VercelResponseInfo(
            deploymentID: headerDeploymentID,
            responseDate: responseDate,
            lastModified: lastModified,
            age: age,
            etag: etag,
            cacheStatus: cacheStatus,
            region: parsedVercelID?.region
        )
    }

    /// Extracts a Vercel deployment ID from an inspector URL like `https://vercel.com/<team>/<project>/<id>`.
    public static func deploymentID(fromInspectorURL raw: String) -> String? {
        guard let url = URL(string: raw),
              let host = url.host?.lowercased(),
              host == "vercel.com" || host == "www.vercel.com"
        else { return nil }
        let segments = url.pathComponents.filter { $0 != "/" }
        guard segments.count >= 3 else { return nil }
        let candidate = segments[2]
        guard candidate.count >= 8,
              candidate.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") })
        else { return nil }
        return normalizeDeploymentID(candidate)
    }

    /// Normalizes a deployment ID to `dpl_<id>` so HTML `dpl_...` IDs and inspector URL short IDs compare equal.
    public static func normalizeDeploymentID(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if trimmed.hasPrefix("dpl_") {
            return trimmed.count > 4 ? trimmed : nil
        }
        return "dpl_\(trimmed)"
    }

    /// Extracts a `dpl_...` deployment ID from an HTML document snippet (`data-dpl-id` or `?dpl=`).
    public static func extractDeploymentIDFromHTML(_ html: String) -> String? {
        if let match = html.firstMatch(of: #/data-dpl-id=["'](dpl_[A-Za-z0-9_-]+)["']/#) {
            return String(match.output.1)
        }
        if let match = html.firstMatch(of: #/[?&]dpl=(dpl_[A-Za-z0-9_-]+)/#) {
            return String(match.output.1)
        }
        return nil
    }

    private static func extractVdplCookie(_ setCookie: String) -> String? {
        guard let match = setCookie.firstMatch(of: #/(?:^|[,;\s])__vdpl=([^;\s,]+)/#) else { return nil }
        return String(match.output.1)
    }

    /// Parses region and request timestamp from `x-vercel-id` (e.g. `iad1::iad1::qq5jj-1796921085447-1d2c200331c2`).
    static func parseVercelID(_ value: String) -> (region: String?, date: Date?) {
        let parts = value.components(separatedBy: "::")
        let region = parts.first.flatMap { $0.isEmpty ? nil : $0 }
        var date: Date?
        if let tail = parts.last {
            let pieces = tail.split(separator: "-")
            if pieces.count >= 2, let ms = Double(pieces[1]), ms > 1_000_000_000_000 {
                date = Date(timeIntervalSince1970: ms / 1000.0)
            }
        }
        return (region, date)
    }

    /// Parses an RFC 7231 HTTP-date string (e.g. `Thu, 10 Dec 2026 16:44:37 GMT`).
    static func parseHTTPDate(_ value: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in [
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEEE, dd-MMM-yy HH:mm:ss zzz",
            "EEE MMM d HH:mm:ss yyyy",
        ] {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) { return date }
        }
        return nil
    }
}

/// Resolved deployment status for the Preview address bar badge.
public struct VercelDeploymentStatus: Equatable, Sendable {
    /// Timestamp to display as a relative time next to the Vercel triangle.
    public let timestamp: Date?
    /// Whether the currently loaded page is behind a newer Vercel deployment.
    public let isOutOfDate: Bool
    /// Deployment ID of the currently loaded page, when known.
    public let loadedDeploymentID: String?
    /// Deployment ID of the newer deployment that superseded this page, when known.
    public let latestDeploymentID: String?
    /// Timestamp of the newer deployment that superseded this page, when known.
    public let latestTimestamp: Date?
    /// Vercel edge region from response headers (e.g. `iad1`).
    public let region: String?
    /// Vercel edge cache status (`HIT`, `MISS`, etc.).
    public let cacheStatus: String?
    /// Vercel deployment inspector URL for the currently loaded deployment, when derivable.
    public let deploymentURL: URL?

    /// Builds a Vercel inspector URL for `deploymentID` using the `<team>/<project>` prefix from `baseInspectorURL`.
    public static func deploymentInspectorURL(baseInspectorURL: URL?, deploymentID: String?) -> URL? {
        guard let baseInspectorURL else { return nil }
        guard let deploymentID else { return baseInspectorURL }
        let shortID = deploymentID.hasPrefix("dpl_") ? String(deploymentID.dropFirst(4)) : deploymentID
        guard !shortID.isEmpty, var components = URLComponents(url: baseInspectorURL, resolvingAgainstBaseURL: false)
        else { return baseInspectorURL }
        let segments = components.path.split(separator: "/").map(String.init)
        guard segments.count >= 3 else { return baseInspectorURL }
        components.path = "/\(segments[0])/\(segments[1])/\(shortID)"
        return components.url ?? baseInspectorURL
    }

    /// Resolves badge state by combining Vercel response headers from the loaded page,
    /// an optional live header probe, and optional PR deployment metadata from the Vercel bot.
    public static func resolve(
        loaded: VercelResponseInfo,
        latestPage: PreviewPage? = nil,
        probe: VercelResponseInfo? = nil,
        knownDeploymentDates: [String: Date] = [:]
    ) -> VercelDeploymentStatus {
        let latestReady = latestPage?.deploymentReady ?? true
        let latestID = latestPage?.deploymentID
        let latestDate = latestPage?.deployedAt

        var isOutOfDate = false
        var newerID: String?
        var newerDate: Date?

        if let probe, loaded.isSuperseded(by: probe) {
            isOutOfDate = true
            newerID = probe.deploymentID
            newerDate = probe.headerTimestamp
        }

        if latestReady, let latestPage {
            if let loadedID = loaded.deploymentID, let pageID = latestPage.deploymentID {
                if loadedID != pageID {
                    isOutOfDate = true
                    newerID = pageID
                    newerDate = latestPage.deployedAt ?? newerDate
                }
            } else if loaded.deploymentID == nil,
                      let pageDate = latestPage.deployedAt,
                      let servedAt = loaded.responseDate,
                      pageDate.timeIntervalSince(servedAt) > 5
            {
                isOutOfDate = true
                newerID = latestPage.deploymentID ?? newerID
                newerDate = pageDate
            }
        }

        let timestamp: Date?
        if let loadedID = loaded.deploymentID, let latestID, loadedID == latestID, let latestDate {
            timestamp = latestDate
        } else if let loadedID = loaded.deploymentID, let known = knownDeploymentDates[loadedID] {
            timestamp = known
        } else if !isOutOfDate,
                  loaded.deploymentID == nil,
                  let latestDate,
                  let servedAt = loaded.responseDate,
                  servedAt.timeIntervalSince(latestDate) >= -5
        {
            timestamp = latestDate
        } else {
            timestamp = loaded.headerTimestamp
        }

        let deploymentURL = Self.deploymentInspectorURL(
            baseInspectorURL: latestPage?.inspectorURL,
            deploymentID: loaded.deploymentID
        )

        return VercelDeploymentStatus(
            timestamp: timestamp,
            isOutOfDate: isOutOfDate,
            loadedDeploymentID: loaded.deploymentID,
            latestDeploymentID: isOutOfDate ? newerID : nil,
            latestTimestamp: isOutOfDate ? newerDate : nil,
            region: loaded.region,
            cacheStatus: loaded.cacheStatus,
            deploymentURL: deploymentURL
        )
    }
}
