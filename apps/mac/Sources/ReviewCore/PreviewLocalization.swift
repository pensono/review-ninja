import Foundation

/// Localization, formatting, geolocation, and clock overrides applied to a preview browser tab.
public struct PreviewLocalization: Equatable, Hashable, Codable, Sendable {
    public enum TextDirection: String, CaseIterable, Hashable, Codable, Sendable {
        case auto
        case ltr
        case rtl

        public var label: String {
            switch self {
            case .auto: "Auto"
            case .ltr: "LTR"
            case .rtl: "RTL"
            }
        }
    }

    public enum HourCycle: String, CaseIterable, Hashable, Codable, Sendable {
        case system
        case h12
        case h23

        public var label: String {
            switch self {
            case .system: "Auto"
            case .h12: "12h"
            case .h23: "24h"
            }
        }
    }

    public enum CalendarSystem: String, CaseIterable, Hashable, Codable, Sendable {
        case system
        case gregory
        case japanese
        case buddhist
        case islamicCivil = "islamic-civil"
        case hebrew
        case persian

        public var label: String {
            switch self {
            case .system: "System"
            case .gregory: "Gregorian"
            case .japanese: "Japanese"
            case .buddhist: "Buddhist"
            case .islamicCivil: "Islamic"
            case .hebrew: "Hebrew"
            case .persian: "Persian"
            }
        }
    }

    public enum NumberingSystem: String, CaseIterable, Hashable, Codable, Sendable {
        case system
        case latn
        case arab
        case deva
        case hanidec

        public var label: String {
            switch self {
            case .system: "System"
            case .latn: "Western (123)"
            case .arab: "Arabic-Indic (١٢٣)"
            case .deva: "Devanagari (१२३)"
            case .hanidec: "Chinese (一二三)"
            }
        }
    }

    /// ISO weekday number for `Intl.Locale.prototype.weekInfo.firstDay` (1 = Mon … 7 = Sun).
    public enum FirstDayOfWeek: Int, CaseIterable, Hashable, Codable, Sendable {
        case system = 0
        case sunday = 7
        case monday = 1
        case saturday = 6

        public var label: String {
            switch self {
            case .system: "Auto"
            case .sunday: "Sun"
            case .monday: "Mon"
            case .saturday: "Sat"
            }
        }

        /// Weekend ISO weekday numbers matching the week start convention.
        public var weekendDays: [Int] {
            switch self {
            case .saturday: [5, 6]
            case .system, .sunday, .monday: [6, 7]
            }
        }
    }

    public enum GeolocationOverride: Equatable, Hashable, Codable, Sendable {
        case system
        case coordinates(latitude: Double, longitude: Double, accuracy: Double = 50)
        case unavailable

        public var isSystem: Bool {
            if case .system = self { return true }
            return false
        }
    }

    public enum DateTimeOverride: Equatable, Hashable, Codable, Sendable {
        case system
        /// Freezes `Date.now()` / `new Date()` to a specific timestamp (UTC epoch milliseconds).
        case fixed(Date)
        /// Shifts the live clock forward or backward by `seconds` while still ticking.
        case offset(TimeInterval)

        public var isSystem: Bool {
            if case .system = self { return true }
            return false
        }
    }

    public struct LanguageOption: Identifiable, Hashable, Sendable {
        public let tag: String
        public let name: String

        public var id: String { tag }

        public init(tag: String, name: String) {
            self.tag = tag
            self.name = name
        }
    }

    public struct TimeZoneOption: Identifiable, Hashable, Sendable {
        public let identifier: String
        public let label: String

        public var id: String { identifier }

        public init(identifier: String, label: String) {
            self.identifier = identifier
            self.label = label
        }
    }

    public struct GeoLocationPreset: Identifiable, Hashable, Sendable {
        public let id: String
        public let name: String
        public let country: String
        public let latitude: Double
        public let longitude: Double

        public init(id: String, name: String, country: String, latitude: Double, longitude: Double) {
            self.id = id
            self.name = name
            self.country = country
            self.latitude = latitude
            self.longitude = longitude
        }
    }

    public struct SavedPreset: Identifiable, Hashable, Codable, Sendable {
        public let id: UUID
        public var name: String
        public var localization: PreviewLocalization

        public init(id: UUID = UUID(), name: String, localization: PreviewLocalization) {
            self.id = id
            self.name = name
            self.localization = localization
        }
    }

    public struct Preset: Identifiable, Hashable, Sendable {
        public let id: String
        public let code: String
        public let city: String
        public let name: String
        public let localization: PreviewLocalization

        public init(id: String, code: String, city: String, name: String, localization: PreviewLocalization) {
            self.id = id
            self.code = code
            self.city = city
            self.name = name
            self.localization = localization
        }
    }

    /// Ordered BCP 47 language preferences (e.g. `["de-CH", "fr-CH", "en-US"]`); empty means system default.
    public var languages: [String]
    /// IANA time zone identifier (e.g. `"Asia/Tokyo"`), or `nil` for system default.
    public var timeZone: String?
    /// Optional document text direction override.
    public var direction: TextDirection
    /// Optional 12-hour / 24-hour clock override.
    public var hourCycle: HourCycle
    /// Optional Intl calendar system override.
    public var calendar: CalendarSystem
    /// Optional Intl numbering system override.
    public var numberingSystem: NumberingSystem
    /// Optional Intl.Locale weekInfo first-day-of-week override.
    public var firstDayOfWeek: FirstDayOfWeek
    /// Optional `navigator.geolocation` override.
    public var geolocation: GeolocationOverride
    /// Optional `Date.now()` / `new Date()` override.
    public var dateTime: DateTimeOverride
    /// Transforms visible text nodes with accented characters and ~35% length expansion to test i18n layouts.
    public var pseudoLocalization: Bool
    /// ISO 3166-1 alpha-2 country code sent via edge geo headers (`x-vercel-ip-country`, `cf-ipcountry`) on localhost.
    public var geoCountry: String?

    public static let `default` = PreviewLocalization()

    public init(
        languages: [String] = [],
        timeZone: String? = nil,
        direction: TextDirection = .auto,
        hourCycle: HourCycle = .system,
        calendar: CalendarSystem = .system,
        numberingSystem: NumberingSystem = .system,
        firstDayOfWeek: FirstDayOfWeek = .system,
        geolocation: GeolocationOverride = .system,
        dateTime: DateTimeOverride = .system,
        pseudoLocalization: Bool = false,
        geoCountry: String? = nil
    ) {
        var normalizedLanguages: [String] = []
        for raw in languages {
            if let tag = Self.normalizeLanguageTag(raw), !normalizedLanguages.contains(tag) {
                normalizedLanguages.append(tag)
            }
        }
        self.languages = normalizedLanguages
        self.timeZone = timeZone.flatMap(Self.normalizeTimeZone)
        self.direction = direction
        self.hourCycle = hourCycle
        self.calendar = calendar
        self.numberingSystem = numberingSystem
        self.firstDayOfWeek = firstDayOfWeek
        self.geolocation = geolocation
        self.dateTime = dateTime
        self.pseudoLocalization = pseudoLocalization
        self.geoCountry = geoCountry.flatMap(Self.normalizeCountryCode)
    }

    public init(
        language: String?,
        timeZone: String? = nil,
        direction: TextDirection = .auto,
        hourCycle: HourCycle = .system,
        calendar: CalendarSystem = .system,
        numberingSystem: NumberingSystem = .system,
        firstDayOfWeek: FirstDayOfWeek = .system,
        geolocation: GeolocationOverride = .system,
        dateTime: DateTimeOverride = .system,
        pseudoLocalization: Bool = false,
        geoCountry: String? = nil
    ) {
        self.init(
            languages: language.map { [$0] } ?? [],
            timeZone: timeZone,
            direction: direction,
            hourCycle: hourCycle,
            calendar: calendar,
            numberingSystem: numberingSystem,
            firstDayOfWeek: firstDayOfWeek,
            geolocation: geolocation,
            dateTime: dateTime,
            pseudoLocalization: pseudoLocalization,
            geoCountry: geoCountry
        )
    }

    /// Primary language tag (`languages.first`).
    public var language: String? {
        get { languages.first }
        set {
            if let value = newValue.flatMap(Self.normalizeLanguageTag) {
                var next = languages.filter { $0 != value }
                next.insert(value, at: 0)
                languages = next
            } else {
                languages = []
            }
        }
    }

    public var isDefault: Bool {
        languages.isEmpty
            && timeZone == nil
            && direction == .auto
            && hourCycle == .system
            && calendar == .system
            && numberingSystem == .system
            && firstDayOfWeek == .system
            && geolocation.isSystem
            && dateTime.isSystem
            && !pseudoLocalization
            && geoCountry == nil
    }

    public var hasLocaleOverrides: Bool {
        !languages.isEmpty || timeZone != nil || direction != .auto
    }

    public var hasFormatOverrides: Bool {
        hourCycle != .system
            || calendar != .system
            || numberingSystem != .system
            || firstDayOfWeek != .system
            || pseudoLocalization
    }

    public var hasEnvironmentOverrides: Bool {
        !geolocation.isSystem || !dateTime.isSystem || geoCountry != nil
    }

    public var activeOverrideCount: Int {
        var count = 0
        if !languages.isEmpty { count += 1 }
        if timeZone != nil { count += 1 }
        if direction != .auto { count += 1 }
        if hourCycle != .system { count += 1 }
        if calendar != .system { count += 1 }
        if numberingSystem != .system { count += 1 }
        if firstDayOfWeek != .system { count += 1 }
        if !geolocation.isSystem { count += 1 }
        if !dateTime.isSystem { count += 1 }
        if pseudoLocalization { count += 1 }
        if geoCountry != nil { count += 1 }
        return count
    }

    /// Ordered `navigator.languages` array expanding each tag with its base language fallback without duplicates.
    public var navigatorLanguages: [String]? {
        guard !languages.isEmpty else { return nil }
        var result: [String] = []
        for tag in languages {
            let parts = tag.split(separator: "-").map(String.init)
            for count in stride(from: parts.count, through: 1, by: -1) {
                let candidate = parts.prefix(count).joined(separator: "-")
                if !result.contains(candidate) {
                    result.append(candidate)
                }
            }
        }
        return result
    }

    /// HTTP `Accept-Language` header derived from `navigatorLanguages` (e.g. `"de-CH,de;q=0.9,fr-CH;q=0.8"`).
    public var acceptLanguageHeader: String? {
        guard let langs = navigatorLanguages, !langs.isEmpty else { return nil }
        return langs.enumerated().map { index, tag in
            if index == 0 { return tag }
            let quality = max(1, 10 - index)
            return "\(tag);q=0.\(quality)"
        }.joined(separator: ",")
    }

    /// Whether `host` is a local development address safe for injecting simulated edge geo headers.
    public static func isLocalHost(_ host: String?) -> Bool {
        guard let raw = host?.lowercased() else { return false }
        let host = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return host == "localhost"
            || host == "127.0.0.1"
            || host == "::1"
            || host.hasSuffix(".localhost")
            || host.hasSuffix(".local")
    }

    /// HTTP headers to attach for a request to `url`.
    public func requestHeaders(for url: URL) -> [String: String] {
        var headers: [String: String] = [:]
        if let acceptLanguage = acceptLanguageHeader {
            headers["Accept-Language"] = acceptLanguage
        }
        if Self.isLocalHost(url.host) {
            if let country = geoCountry {
                headers["x-vercel-ip-country"] = country
                headers["cf-ipcountry"] = country
            }
            if let timeZone {
                headers["x-vercel-ip-timezone"] = timeZone
            }
            if case .coordinates(let lat, let lng, _) = geolocation {
                headers["x-vercel-ip-latitude"] = String(format: "%.4f", lat)
                headers["x-vercel-ip-longitude"] = String(format: "%.4f", lng)
            }
        }
        return headers
    }

    /// Concise human-readable description for toolbar tooltips, footer, and accessibility labels.
    public var summaryDescription: String {
        guard !isDefault else { return "System" }
        var parts: [String] = []
        if !languages.isEmpty {
            parts.append(languages.count == 1 ? languages[0] : "\(languages[0]) +\(languages.count - 1)")
        }
        if let timeZone { parts.append(timeZone) }
        if direction != .auto { parts.append(direction.label) }
        if hourCycle != .system { parts.append(hourCycle.label) }
        if calendar != .system { parts.append(calendar.label) }
        if numberingSystem != .system { parts.append(numberingSystem.rawValue) }
        if firstDayOfWeek != .system { parts.append("Week:\(firstDayOfWeek.label)") }
        if pseudoLocalization { parts.append("Pseudo") }
        switch geolocation {
        case .system: break
        case .coordinates(let lat, let lng, _): parts.append(String(format: "%.2f, %.2f", lat, lng))
        case .unavailable: parts.append("Geo Denied")
        }
        switch dateTime {
        case .system: break
        case .fixed: parts.append("Fixed Clock")
        case .offset(let seconds): parts.append("Clock \(Self.formatDurationOffset(seconds))")
        }
        if let geoCountry { parts.append("Edge:\(geoCountry)") }
        return parts.joined(separator: " · ")
    }

    public static func formatDurationOffset(_ seconds: TimeInterval) -> String {
        let sign = seconds >= 0 ? "+" : "-"
        let absSec = Int(abs(seconds).rounded())
        let days = absSec / 86_400
        if days >= 365 && days % 365 == 0 { return "\(sign)\(days / 365)y" }
        if days >= 30 && days % 30 == 0 { return "\(sign)\(days / 30)mo" }
        if days > 0 { return "\(sign)\(days)d" }
        let hours = absSec / 3_600
        if hours > 0 { return "\(sign)\(hours)h" }
        let minutes = absSec / 60
        return "\(sign)\(minutes)m"
    }

    /// Validates and normalizes a BCP 47 language tag (accepting `_` as `-`).
    public static func normalizeLanguageTag(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "-")
        guard !trimmed.isEmpty, trimmed.count <= 35 else { return nil }
        let subtags = trimmed.split(separator: "-", omittingEmptySubsequences: false)
        guard let first = subtags.first, (2...3).contains(first.count), first.allSatisfy(\.isASCII),
            first.allSatisfy(\.isLetter)
        else { return nil }
        for subtag in subtags.dropFirst() {
            guard (1...8).contains(subtag.count),
                subtag.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
            else { return nil }
        }
        var formatted: [String] = [first.lowercased()]
        for (index, subtag) in subtags.dropFirst().enumerated() {
            let s = String(subtag)
            if index == 0 && s.count == 4 && s.allSatisfy(\.isLetter) {
                formatted.append(s.prefix(1).uppercased() + s.dropFirst().lowercased())
            } else if s.count == 2 && s.allSatisfy(\.isLetter) {
                formatted.append(s.uppercased())
            } else {
                formatted.append(s.lowercased())
            }
        }
        return formatted.joined(separator: "-")
    }

    /// Validates an ISO 3166-1 alpha-2 country code (e.g. `"US"`, `"JP"`).
    public static func normalizeCountryCode(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard trimmed.count == 2, trimmed.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        return trimmed
    }

    /// Validates an IANA time zone identifier.
    public static func normalizeTimeZone(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let tz = TimeZone(identifier: trimmed) else { return nil }
        if trimmed.uppercased() == "UTC" { return "UTC" }
        return tz.identifier
    }

    /// Formats a UTC offset label like `"UTC"`, `"UTC-5"`, `"UTC+9"`, or `"UTC+5:30"`.
    public static func utcOffsetLabel(for identifier: String, at date: Date = Date()) -> String {
        guard let tz = TimeZone(identifier: identifier) else { return "" }
        let seconds = tz.secondsFromGMT(for: date)
        if seconds == 0 { return "UTC" }
        let sign = seconds >= 0 ? "+" : "-"
        let absSeconds = abs(seconds)
        let hours = absSeconds / 3600
        let minutes = (absSeconds % 3600) / 60
        if minutes == 0 {
            return "UTC\(sign)\(hours)"
        }
        return String(format: "UTC%@%d:%02d", sign, hours, minutes)
    }

    public static let commonLanguages: [LanguageOption] = [
        LanguageOption(tag: "en-US", name: "English (US)"),
        LanguageOption(tag: "en-GB", name: "English (UK)"),
        LanguageOption(tag: "es-ES", name: "Spanish (Spain)"),
        LanguageOption(tag: "es-MX", name: "Spanish (Mexico)"),
        LanguageOption(tag: "fr-FR", name: "French"),
        LanguageOption(tag: "de-DE", name: "German"),
        LanguageOption(tag: "de-CH", name: "German (Switzerland)"),
        LanguageOption(tag: "it-IT", name: "Italian"),
        LanguageOption(tag: "pt-BR", name: "Portuguese (Brazil)"),
        LanguageOption(tag: "nl-NL", name: "Dutch"),
        LanguageOption(tag: "sv-SE", name: "Swedish"),
        LanguageOption(tag: "pl-PL", name: "Polish"),
        LanguageOption(tag: "tr-TR", name: "Turkish"),
        LanguageOption(tag: "ja-JP", name: "Japanese"),
        LanguageOption(tag: "ko-KR", name: "Korean"),
        LanguageOption(tag: "zh-CN", name: "Chinese (Simplified)"),
        LanguageOption(tag: "zh-TW", name: "Chinese (Traditional)"),
        LanguageOption(tag: "hi-IN", name: "Hindi"),
        LanguageOption(tag: "ar-SA", name: "Arabic"),
        LanguageOption(tag: "he-IL", name: "Hebrew"),
    ]

    public static let commonTimeZones: [TimeZoneOption] = [
        TimeZoneOption(identifier: "UTC", label: "UTC"),
        TimeZoneOption(identifier: "America/Los_Angeles", label: "Los Angeles"),
        TimeZoneOption(identifier: "America/Denver", label: "Denver"),
        TimeZoneOption(identifier: "America/Chicago", label: "Chicago"),
        TimeZoneOption(identifier: "America/New_York", label: "New York"),
        TimeZoneOption(identifier: "America/Sao_Paulo", label: "São Paulo"),
        TimeZoneOption(identifier: "Europe/London", label: "London"),
        TimeZoneOption(identifier: "Europe/Paris", label: "Paris"),
        TimeZoneOption(identifier: "Europe/Berlin", label: "Berlin"),
        TimeZoneOption(identifier: "Africa/Cairo", label: "Cairo"),
        TimeZoneOption(identifier: "Asia/Jerusalem", label: "Jerusalem"),
        TimeZoneOption(identifier: "Asia/Riyadh", label: "Riyadh"),
        TimeZoneOption(identifier: "Asia/Dubai", label: "Dubai"),
        TimeZoneOption(identifier: "Asia/Kolkata", label: "Kolkata"),
        TimeZoneOption(identifier: "Asia/Singapore", label: "Singapore"),
        TimeZoneOption(identifier: "Asia/Shanghai", label: "Shanghai"),
        TimeZoneOption(identifier: "Asia/Tokyo", label: "Tokyo"),
        TimeZoneOption(identifier: "Asia/Seoul", label: "Seoul"),
        TimeZoneOption(identifier: "Australia/Sydney", label: "Sydney"),
        TimeZoneOption(identifier: "Pacific/Auckland", label: "Auckland"),
    ]

    public static let commonGeoLocations: [GeoLocationPreset] = [
        GeoLocationPreset(id: "nyc", name: "New York", country: "US", latitude: 40.7128, longitude: -74.0060),
        GeoLocationPreset(id: "sf", name: "San Francisco", country: "US", latitude: 37.7749, longitude: -122.4194),
        GeoLocationPreset(id: "lon", name: "London", country: "GB", latitude: 51.5072, longitude: -0.1276),
        GeoLocationPreset(id: "par", name: "Paris", country: "FR", latitude: 48.8566, longitude: 2.3522),
        GeoLocationPreset(id: "ber", name: "Berlin", country: "DE", latitude: 52.5200, longitude: 13.4050),
        GeoLocationPreset(id: "ruh", name: "Riyadh", country: "SA", latitude: 24.7136, longitude: 46.6753),
        GeoLocationPreset(id: "blr", name: "Bengaluru", country: "IN", latitude: 12.9716, longitude: 77.5946),
        GeoLocationPreset(id: "tyo", name: "Tokyo", country: "JP", latitude: 35.6762, longitude: 139.6503),
        GeoLocationPreset(id: "syd", name: "Sydney", country: "AU", latitude: -33.8688, longitude: 151.2093),
        GeoLocationPreset(id: "gru", name: "São Paulo", country: "BR", latitude: -23.5505, longitude: -46.6333),
    ]

    public static let commonCountries: [(code: String, name: String)] = [
        ("US", "United States"),
        ("GB", "United Kingdom"),
        ("CA", "Canada"),
        ("DE", "Germany"),
        ("FR", "France"),
        ("ES", "Spain"),
        ("CH", "Switzerland"),
        ("BR", "Brazil"),
        ("JP", "Japan"),
        ("KR", "South Korea"),
        ("CN", "China"),
        ("IN", "India"),
        ("SA", "Saudi Arabia"),
        ("IL", "Israel"),
        ("AU", "Australia"),
    ]

    public static let presets: [Preset] = [
        Preset(
            id: "us",
            code: "US",
            city: "New York",
            name: "United States",
            localization: PreviewLocalization(
                language: "en-US",
                timeZone: "America/New_York",
                direction: .ltr,
                hourCycle: .h12,
                firstDayOfWeek: .sunday,
                geolocation: .coordinates(latitude: 40.7128, longitude: -74.0060),
                geoCountry: "US"
            )
        ),
        Preset(
            id: "gb",
            code: "UK",
            city: "London",
            name: "United Kingdom",
            localization: PreviewLocalization(
                language: "en-GB",
                timeZone: "Europe/London",
                direction: .ltr,
                hourCycle: .h23,
                firstDayOfWeek: .monday,
                geolocation: .coordinates(latitude: 51.5072, longitude: -0.1276),
                geoCountry: "GB"
            )
        ),
        Preset(
            id: "de",
            code: "DE",
            city: "Berlin",
            name: "Germany",
            localization: PreviewLocalization(
                language: "de-DE",
                timeZone: "Europe/Berlin",
                direction: .ltr,
                hourCycle: .h23,
                firstDayOfWeek: .monday,
                geolocation: .coordinates(latitude: 52.5200, longitude: 13.4050),
                geoCountry: "DE"
            )
        ),
        Preset(
            id: "fr",
            code: "FR",
            city: "Paris",
            name: "France",
            localization: PreviewLocalization(
                language: "fr-FR",
                timeZone: "Europe/Paris",
                direction: .ltr,
                hourCycle: .h23,
                firstDayOfWeek: .monday,
                geolocation: .coordinates(latitude: 48.8566, longitude: 2.3522),
                geoCountry: "FR"
            )
        ),
        Preset(
            id: "jp",
            code: "JP",
            city: "Tokyo",
            name: "Japan",
            localization: PreviewLocalization(
                language: "ja-JP",
                timeZone: "Asia/Tokyo",
                direction: .ltr,
                hourCycle: .h23,
                firstDayOfWeek: .sunday,
                geolocation: .coordinates(latitude: 35.6762, longitude: 139.6503),
                geoCountry: "JP"
            )
        ),
        Preset(
            id: "sa",
            code: "SA",
            city: "Riyadh · RTL",
            name: "Saudi Arabia",
            localization: PreviewLocalization(
                language: "ar-SA",
                timeZone: "Asia/Riyadh",
                direction: .rtl,
                hourCycle: .h12,
                firstDayOfWeek: .sunday,
                geolocation: .coordinates(latitude: 24.7136, longitude: 46.6753),
                geoCountry: "SA"
            )
        ),
        Preset(
            id: "in",
            code: "IN",
            city: "Kolkata",
            name: "India",
            localization: PreviewLocalization(
                language: "hi-IN",
                timeZone: "Asia/Kolkata",
                direction: .ltr,
                hourCycle: .h12,
                firstDayOfWeek: .sunday,
                geolocation: .coordinates(latitude: 12.9716, longitude: 77.5946),
                geoCountry: "IN"
            )
        ),
        Preset(
            id: "br",
            code: "BR",
            city: "São Paulo",
            name: "Brazil",
            localization: PreviewLocalization(
                language: "pt-BR",
                timeZone: "America/Sao_Paulo",
                direction: .ltr,
                hourCycle: .h23,
                firstDayOfWeek: .sunday,
                geolocation: .coordinates(latitude: -23.5505, longitude: -46.6333),
                geoCountry: "BR"
            )
        ),
    ]

    /// Document-start JavaScript that applies the active overrides inside a `WKWebView`, or `nil` when default.
    public func userScriptSource() -> String? {
        guard !isDefault else { return nil }

        let langLiteral = jsString(language)
        let langsLiteral = jsStringArray(navigatorLanguages)
        let acceptLangLiteral = jsString(acceptLanguageHeader)
        let tzLiteral = jsString(timeZone)
        let dirLiteral = jsString(direction == .auto ? nil : direction.rawValue)
        let hcLiteral = jsString(hourCycle == .system ? nil : hourCycle.rawValue)
        let calLiteral = jsString(calendar == .system ? nil : calendar.rawValue)
        let numLiteral = jsString(numberingSystem == .system ? nil : numberingSystem.rawValue)
        let firstDayLiteral = firstDayOfWeek == .system ? "null" : String(firstDayOfWeek.rawValue)
        let weekendLiteral =
            firstDayOfWeek == .system
            ? "null"
            : "[\(firstDayOfWeek.weekendDays.map(String.init).joined(separator: ","))]"
        let pseudoLiteral = pseudoLocalization ? "true" : "false"
        let countryLiteral = jsString(geoCountry)

        let geoLiteral: String =
            switch geolocation {
            case .system: "null"
            case .unavailable: "{ mode: 'denied' }"
            case .coordinates(let lat, let lng, let accuracy):
                "{ mode: 'coords', lat: \(lat), lng: \(lng), accuracy: \(accuracy) }"
            }

        let clockLiteral: String =
            switch dateTime {
            case .system: "null"
            case .fixed(let date):
                "{ mode: 'fixed', ms: \(Int64((date.timeIntervalSince1970 * 1000).rounded())) }"
            case .offset(let seconds):
                "{ mode: 'offset', ms: \(Int64((seconds * 1000).rounded())) }"
            }

        return """
        (() => {
          'use strict';
          const LANG = \(langLiteral);
          const LANGS = \(langsLiteral);
          const ACCEPT_LANG = \(acceptLangLiteral);
          const TZ = \(tzLiteral);
          const DIR = \(dirLiteral);
          const HC = \(hcLiteral);
          const CAL = \(calLiteral);
          const NUM = \(numLiteral);
          const FIRST_DAY = \(firstDayLiteral);
          const WEEKEND = \(weekendLiteral);
          const GEO = \(geoLiteral);
          const CLOCK = \(clockLiteral);
          const PSEUDO = \(pseudoLiteral);
          const COUNTRY = \(countryLiteral);

          // 1. Navigator language overrides
          if (LANG && typeof Navigator !== 'undefined' && Navigator.prototype) {
            const frozenLangs = Object.freeze(LANGS.slice());
            try {
              Object.defineProperty(Navigator.prototype, 'language', {
                get() { return LANG; },
                configurable: true,
              });
              Object.defineProperty(Navigator.prototype, 'languages', {
                get() { return frozenLangs; },
                configurable: true,
              });
            } catch (_) {}
          }

          // 2. Same-origin Accept-Language + localhost edge geo header injection for fetch and XHR
          if ((ACCEPT_LANG || COUNTRY || TZ || (GEO && GEO.mode === 'coords')) && typeof location !== 'undefined') {
            const isSameOrigin = (rawUrl) => {
              try {
                return new URL(String(rawUrl), location.href).origin === location.origin;
              } catch (_) {
                return false;
              }
            };
            const isLocal = (() => {
              const h = (location.hostname || '').toLowerCase();
              return h === 'localhost' || h === '127.0.0.1' || h === '::1' || h === '[::1]'
                || h.endsWith('.localhost') || h.endsWith('.local');
            })();

            const extraHeaders = {};
            if (ACCEPT_LANG) extraHeaders['Accept-Language'] = ACCEPT_LANG;
            if (isLocal) {
              if (COUNTRY) {
                extraHeaders['x-vercel-ip-country'] = COUNTRY;
                extraHeaders['cf-ipcountry'] = COUNTRY;
              }
              if (TZ) extraHeaders['x-vercel-ip-timezone'] = TZ;
              if (GEO && GEO.mode === 'coords') {
                extraHeaders['x-vercel-ip-latitude'] = GEO.lat.toFixed(4);
                extraHeaders['x-vercel-ip-longitude'] = GEO.lng.toFixed(4);
              }
            }
            const extraEntries = Object.entries(extraHeaders);

            if (extraEntries.length > 0 && typeof fetch === 'function') {
              const origFetch = fetch;
              globalThis.fetch = function(input, init) {
                try {
                  const targetUrl = typeof input === 'string'
                    ? input
                    : (input && typeof input.url === 'string' ? input.url : String(input));
                  if (isSameOrigin(targetUrl)) {
                    const headers = new Headers(
                      (init && init.headers) || (input && typeof input === 'object' && input.headers) || undefined
                    );
                    let changed = false;
                    for (const [k, v] of extraEntries) {
                      if (!headers.has(k.toLowerCase())) {
                        headers.set(k, v);
                        changed = true;
                      }
                    }
                    if (changed) {
                      const nextInit = Object.assign({}, init, { headers });
                      return origFetch.call(this, input, nextInit);
                    }
                  }
                } catch (_) {}
                return origFetch.call(this, input, init);
              };
            }

            if (extraEntries.length > 0 && typeof XMLHttpRequest !== 'undefined' && XMLHttpRequest.prototype) {
              const origOpen = XMLHttpRequest.prototype.open;
              const origSetHeader = XMLHttpRequest.prototype.setRequestHeader;
              const origSend = XMLHttpRequest.prototype.send;
              XMLHttpRequest.prototype.open = function(method, url) {
                this.__rnSameOrigin = isSameOrigin(url);
                this.__rnHeaders = new Set();
                return origOpen.apply(this, arguments);
              };
              XMLHttpRequest.prototype.setRequestHeader = function(name, value) {
                if (this.__rnHeaders) this.__rnHeaders.add(String(name).toLowerCase());
                return origSetHeader.apply(this, arguments);
              };
              XMLHttpRequest.prototype.send = function() {
                if (this.__rnSameOrigin && this.__rnHeaders) {
                  for (const [k, v] of extraEntries) {
                    if (!this.__rnHeaders.has(k.toLowerCase())) {
                      try { origSetHeader.call(this, k, v); } catch (_) {}
                    }
                  }
                }
                return origSend.apply(this, arguments);
              };
            }
          }

          // 3. Intl locale, timeZone, hourCycle, calendar, numberingSystem, and weekInfo overrides
          const OrigDateTimeFormat = Intl.DateTimeFormat;
          const OrigNumberFormat = Intl.NumberFormat;

          const patchDateTimeArgs = (locales, options, applyHourCycle) => {
            const effLocales = locales === undefined && LANG ? LANG : locales;
            const needTZ = Boolean(TZ && (!options || options.timeZone === undefined));
            const needHC = Boolean(
              applyHourCycle && HC && (!options || (options.hourCycle === undefined && options.hour12 === undefined))
            );
            const needCal = Boolean(CAL && (!options || options.calendar === undefined));
            const needNum = Boolean(NUM && (!options || options.numberingSystem === undefined));
            if (!needTZ && !needHC && !needCal && !needNum) {
              return [effLocales, options];
            }
            const effOptions = options === undefined ? {} : Object.assign({}, options);
            if (needTZ) effOptions.timeZone = TZ;
            if (needHC) effOptions.hourCycle = HC;
            if (needCal) effOptions.calendar = CAL;
            if (needNum) effOptions.numberingSystem = NUM;
            return [effLocales, effOptions];
          };

          const patchNumberArgs = (locales, options) => {
            const effLocales = locales === undefined && LANG ? LANG : locales;
            const needNum = Boolean(NUM && (!options || options.numberingSystem === undefined));
            if (!needNum) return [effLocales, options];
            const effOptions = options === undefined ? {} : Object.assign({}, options);
            effOptions.numberingSystem = NUM;
            return [effLocales, effOptions];
          };

          if (LANG || TZ || HC || CAL || NUM) {
            function PatchedDateTimeFormat(locales, options) {
              const [l, o] = patchDateTimeArgs(locales, options, true);
              if (new.target) {
                return Reflect.construct(OrigDateTimeFormat, [l, o], new.target);
              }
              return OrigDateTimeFormat(l, o);
            }
            PatchedDateTimeFormat.prototype = OrigDateTimeFormat.prototype;
            Object.setPrototypeOf(PatchedDateTimeFormat, OrigDateTimeFormat);
            PatchedDateTimeFormat.supportedLocalesOf = OrigDateTimeFormat.supportedLocalesOf.bind(OrigDateTimeFormat);
            Intl.DateTimeFormat = PatchedDateTimeFormat;
          }

          if (LANG || NUM) {
            function PatchedNumberFormat(locales, options) {
              const [l, o] = patchNumberArgs(locales, options);
              if (new.target) {
                return Reflect.construct(OrigNumberFormat, [l, o], new.target);
              }
              return OrigNumberFormat(l, o);
            }
            PatchedNumberFormat.prototype = OrigNumberFormat.prototype;
            Object.setPrototypeOf(PatchedNumberFormat, OrigNumberFormat);
            PatchedNumberFormat.supportedLocalesOf = OrigNumberFormat.supportedLocalesOf.bind(OrigNumberFormat);
            Intl.NumberFormat = PatchedNumberFormat;

            const origNumberLocale = Number.prototype.toLocaleString;
            Number.prototype.toLocaleString = function(locales, options) {
              const [l, o] = patchNumberArgs(locales, options);
              return origNumberLocale.call(this, l, o);
            };
            if (typeof BigInt !== 'undefined' && BigInt.prototype && BigInt.prototype.toLocaleString) {
              const origBigIntLocale = BigInt.prototype.toLocaleString;
              BigInt.prototype.toLocaleString = function(locales, options) {
                const [l, o] = patchNumberArgs(locales, options);
                return origBigIntLocale.call(this, l, o);
              };
            }
          }

          if (LANG) {
            const otherConstructors = [
              'Collator', 'PluralRules', 'RelativeTimeFormat', 'ListFormat', 'DisplayNames', 'Segmenter', 'DurationFormat'
            ];
            for (const name of otherConstructors) {
              const Orig = Intl[name];
              if (typeof Orig !== 'function') continue;
              function Patched(locales, options) {
                const l = locales === undefined ? LANG : locales;
                if (new.target) {
                  return Reflect.construct(Orig, [l, options], new.target);
                }
                return Orig(l, options);
              }
              Patched.prototype = Orig.prototype;
              Object.setPrototypeOf(Patched, Orig);
              if (typeof Orig.supportedLocalesOf === 'function') {
                Patched.supportedLocalesOf = Orig.supportedLocalesOf.bind(Orig);
              }
              Intl[name] = Patched;
            }

            const origArrayLocale = Array.prototype.toLocaleString;
            Array.prototype.toLocaleString = function(locales, options) {
              return origArrayLocale.call(this, locales === undefined ? LANG : locales, options);
            };
            const origLocaleCompare = String.prototype.localeCompare;
            String.prototype.localeCompare = function(compareString, locales, options) {
              return origLocaleCompare.call(this, compareString, locales === undefined ? LANG : locales, options);
            };
          }

          if (FIRST_DAY !== null && typeof Intl.Locale === 'function' && Intl.Locale.prototype) {
            const buildWeekInfo = (base) => ({
              firstDay: FIRST_DAY,
              weekend: WEEKEND.slice(),
              minimalDays: (base && typeof base.minimalDays === 'number') ? base.minimalDays : 1,
            });
            const origGetWeekInfo = Intl.Locale.prototype.getWeekInfo;
            const origWeekInfoDesc = Object.getOwnPropertyDescriptor(Intl.Locale.prototype, 'weekInfo');
            if (typeof origGetWeekInfo === 'function') {
              Intl.Locale.prototype.getWeekInfo = function() {
                return buildWeekInfo(origGetWeekInfo.call(this));
              };
            }
            if (origWeekInfoDesc && typeof origWeekInfoDesc.get === 'function') {
              Object.defineProperty(Intl.Locale.prototype, 'weekInfo', {
                get() { return buildWeekInfo(origWeekInfoDesc.get.call(this)); },
                configurable: true,
              });
            } else {
              Object.defineProperty(Intl.Locale.prototype, 'weekInfo', {
                get() { return buildWeekInfo(null); },
                configurable: true,
              });
            }
          }

          // 4. Date locale, timezone, and clock overrides
          const OrigDate = Date;
          const OrigDateNow = OrigDate.now.bind(OrigDate);
          const OrigGetTime = OrigDate.prototype.getTime;
          const OrigSetTime = OrigDate.prototype.setTime;

          const currentNowMs = () => {
            if (!CLOCK) return OrigDateNow();
            if (CLOCK.mode === 'fixed') return CLOCK.ms;
            return OrigDateNow() + CLOCK.ms;
          };

          if (LANG || TZ || HC || CAL || NUM) {
            const origToLocaleString = OrigDate.prototype.toLocaleString;
            const origToLocaleDateString = OrigDate.prototype.toLocaleDateString;
            const origToLocaleTimeString = OrigDate.prototype.toLocaleTimeString;
            OrigDate.prototype.toLocaleString = function(locales, options) {
              const [l, o] = patchDateTimeArgs(locales, options, true);
              return origToLocaleString.call(this, l, o);
            };
            OrigDate.prototype.toLocaleDateString = function(locales, options) {
              const [l, o] = patchDateTimeArgs(locales, options, false);
              return origToLocaleDateString.call(this, l, o);
            };
            OrigDate.prototype.toLocaleTimeString = function(locales, options) {
              const [l, o] = patchDateTimeArgs(locales, options, true);
              return origToLocaleTimeString.call(this, l, o);
            };
          }

          let wallToUTCFn = null;

          if (TZ) {
            const WEEKDAYS = { Sun: 0, Mon: 1, Tue: 2, Wed: 3, Thu: 4, Fri: 5, Sat: 6 };
            const MONTH_NAMES = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
            const DAY_NAMES = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
            const partsFmt = new OrigDateTimeFormat('en-US', {
              timeZone: TZ,
              year: 'numeric',
              month: '2-digit',
              day: '2-digit',
              weekday: 'short',
              hour: '2-digit',
              minute: '2-digit',
              second: '2-digit',
              hourCycle: 'h23',
            });
            const longTzFmt = new OrigDateTimeFormat('en-US', {
              timeZone: TZ,
              timeZoneName: 'long',
            });

            const getWallParts = (ms) => {
              if (!Number.isFinite(ms)) return null;
              const out = { year: 1970, month: 1, day: 1, weekday: 0, hour: 0, minute: 0, second: 0 };
              for (const part of partsFmt.formatToParts(ms)) {
                switch (part.type) {
                  case 'year': out.year = Number(part.value); break;
                  case 'month': out.month = Number(part.value); break;
                  case 'day': out.day = Number(part.value); break;
                  case 'weekday': out.weekday = WEEKDAYS[part.value] ?? 0; break;
                  case 'hour': {
                    const h = Number(part.value);
                    out.hour = h === 24 ? 0 : h;
                    break;
                  }
                  case 'minute': out.minute = Number(part.value); break;
                  case 'second': out.second = Number(part.value); break;
                }
              }
              return out;
            };

            const offsetMinutes = (ms) => {
              const p = getWallParts(ms);
              if (!p) return NaN;
              const wall = new OrigDate(0);
              wall.setUTCFullYear(p.year, p.month - 1, p.day);
              wall.setUTCHours(p.hour, p.minute, p.second, 0);
              const utcWhole = Math.floor(ms / 1000) * 1000;
              const off = Math.round((utcWhole - OrigGetTime.call(wall)) / 60000);
              return off === 0 ? 0 : off;
            };

            const wallToUTC = (year, month, day, hour, minute, second, msPart) => {
              const naive = new OrigDate(0);
              naive.setUTCFullYear(year, month, day);
              naive.setUTCHours(hour, minute, second, msPart);
              const naiveMs = OrigGetTime.call(naive);
              if (!Number.isFinite(naiveMs)) return NaN;
              const o1 = offsetMinutes(naiveMs);
              const t1 = naiveMs + o1 * 60000;
              const o2 = offsetMinutes(t1);
              return naiveMs + o2 * 60000;
            };
            wallToUTCFn = wallToUTC;

            const pad2 = (n) => String(n).padStart(2, '0');
            const pad4 = (n) => (n < 0 ? '-' + String(-n).padStart(4, '0') : String(n).padStart(4, '0'));

            const formatDatePart = (p) =>
              `${DAY_NAMES[p.weekday]} ${MONTH_NAMES[p.month - 1]} ${pad2(p.day)} ${pad4(p.year)}`;

            const formatTimePart = (ms, p) => {
              const off = offsetMinutes(ms);
              const sign = off <= 0 ? '+' : '-';
              const abs = Math.abs(off);
              const hh = pad2(Math.floor(abs / 60));
              const mm = pad2(abs % 60);
              let tzName = TZ;
              try {
                const namePart = longTzFmt.formatToParts(ms).find((part) => part.type === 'timeZoneName');
                if (namePart && namePart.value) tzName = namePart.value;
              } catch (_) {}
              return `${pad2(p.hour)}:${pad2(p.minute)}:${pad2(p.second)} GMT${sign}${hh}${mm} (${tzName})`;
            };

            OrigDate.prototype.getTimezoneOffset = function() {
              return offsetMinutes(OrigGetTime.call(this));
            };
            OrigDate.prototype.getFullYear = function() {
              const p = getWallParts(OrigGetTime.call(this));
              return p ? p.year : NaN;
            };
            OrigDate.prototype.getMonth = function() {
              const p = getWallParts(OrigGetTime.call(this));
              return p ? p.month - 1 : NaN;
            };
            OrigDate.prototype.getDate = function() {
              const p = getWallParts(OrigGetTime.call(this));
              return p ? p.day : NaN;
            };
            OrigDate.prototype.getDay = function() {
              const p = getWallParts(OrigGetTime.call(this));
              return p ? p.weekday : NaN;
            };
            OrigDate.prototype.getHours = function() {
              const p = getWallParts(OrigGetTime.call(this));
              return p ? p.hour : NaN;
            };
            OrigDate.prototype.getMinutes = function() {
              const p = getWallParts(OrigGetTime.call(this));
              return p ? p.minute : NaN;
            };
            OrigDate.prototype.getSeconds = function() {
              const p = getWallParts(OrigGetTime.call(this));
              return p ? p.second : NaN;
            };

            const applyWallUpdate = (dateObj, updater) => {
              const ms = OrigGetTime.call(dateObj);
              const p = getWallParts(ms);
              if (!p) return OrigSetTime.call(dateObj, NaN);
              const msPart = ((ms % 1000) + 1000) % 1000;
              const next = updater(p, msPart);
              return OrigSetTime.call(
                dateObj,
                wallToUTC(next.year, next.month, next.day, next.hour, next.minute, next.second, next.ms)
              );
            };

            OrigDate.prototype.setFullYear = function(y, m, d) {
              const argc = arguments.length;
              const ms = OrigGetTime.call(this);
              const base = getWallParts(ms) || { year: 1970, month: 1, day: 1, hour: 0, minute: 0, second: 0 };
              const msPart = Number.isFinite(ms) ? ((ms % 1000) + 1000) % 1000 : 0;
              const year = Number(y);
              const month = argc >= 2 ? Number(m) : base.month - 1;
              const day = argc >= 3 ? Number(d) : base.day;
              return OrigSetTime.call(this, wallToUTC(year, month, day, base.hour, base.minute, base.second, msPart));
            };
            OrigDate.prototype.setMonth = function(m, d) {
              const argc = arguments.length;
              return applyWallUpdate(this, (p, msPart) => ({
                year: p.year,
                month: Number(m),
                day: argc >= 2 ? Number(d) : p.day,
                hour: p.hour,
                minute: p.minute,
                second: p.second,
                ms: msPart,
              }));
            };
            OrigDate.prototype.setDate = function(d) {
              return applyWallUpdate(this, (p, msPart) => ({
                year: p.year,
                month: p.month - 1,
                day: Number(d),
                hour: p.hour,
                minute: p.minute,
                second: p.second,
                ms: msPart,
              }));
            };
            OrigDate.prototype.setHours = function(h, m, s, msArg) {
              const argc = arguments.length;
              return applyWallUpdate(this, (p, msPart) => ({
                year: p.year,
                month: p.month - 1,
                day: p.day,
                hour: Number(h),
                minute: argc >= 2 ? Number(m) : p.minute,
                second: argc >= 3 ? Number(s) : p.second,
                ms: argc >= 4 ? Number(msArg) : msPart,
              }));
            };
            OrigDate.prototype.setMinutes = function(m, s, msArg) {
              const argc = arguments.length;
              return applyWallUpdate(this, (p, msPart) => ({
                year: p.year,
                month: p.month - 1,
                day: p.day,
                hour: p.hour,
                minute: Number(m),
                second: argc >= 2 ? Number(s) : p.second,
                ms: argc >= 3 ? Number(msArg) : msPart,
              }));
            };
            OrigDate.prototype.setSeconds = function(s, msArg) {
              const argc = arguments.length;
              return applyWallUpdate(this, (p, msPart) => ({
                year: p.year,
                month: p.month - 1,
                day: p.day,
                hour: p.hour,
                minute: p.minute,
                second: Number(s),
                ms: argc >= 2 ? Number(msArg) : msPart,
              }));
            };

            OrigDate.prototype.toDateString = function() {
              const p = getWallParts(OrigGetTime.call(this));
              return p ? formatDatePart(p) : 'Invalid Date';
            };
            OrigDate.prototype.toTimeString = function() {
              const ms = OrigGetTime.call(this);
              const p = getWallParts(ms);
              return p ? formatTimePart(ms, p) : 'Invalid Date';
            };
            OrigDate.prototype.toString = function() {
              const ms = OrigGetTime.call(this);
              const p = getWallParts(ms);
              return p ? `${formatDatePart(p)} ${formatTimePart(ms, p)}` : 'Invalid Date';
            };
          }

          if (TZ || CLOCK) {
            function PatchedDate(...args) {
              if (!new.target) {
                return new PatchedDate().toString();
              }
              if (args.length === 0) {
                return Reflect.construct(OrigDate, CLOCK ? [currentNowMs()] : [], new.target);
              }
              if (args.length === 1 || !wallToUTCFn) {
                return Reflect.construct(OrigDate, args, new.target);
              }
              let year = Number(args[0]);
              if (Number.isFinite(year) && year >= 0 && year <= 99) {
                year = 1900 + Math.trunc(year);
              }
              const month = Number(args[1]);
              const day = args.length > 2 ? Number(args[2]) : 1;
              const hour = args.length > 3 ? Number(args[3]) : 0;
              const minute = args.length > 4 ? Number(args[4]) : 0;
              const second = args.length > 5 ? Number(args[5]) : 0;
              const msPart = args.length > 6 ? Number(args[6]) : 0;
              const epoch = wallToUTCFn(year, month, day, hour, minute, second, msPart);
              return Reflect.construct(OrigDate, [epoch], new.target);
            }
            PatchedDate.prototype = OrigDate.prototype;
            Object.setPrototypeOf(PatchedDate, OrigDate);
            if (CLOCK) {
              PatchedDate.now = () => currentNowMs();
            }
            Object.defineProperty(OrigDate.prototype, 'constructor', {
              value: PatchedDate,
              writable: true,
              configurable: true,
            });
            globalThis.Date = PatchedDate;
          }

          // 5. Geolocation override
          if (GEO && typeof navigator !== 'undefined') {
            const makePosition = () => ({
              coords: {
                latitude: GEO.lat,
                longitude: GEO.lng,
                accuracy: GEO.accuracy,
                altitude: null,
                altitudeAccuracy: null,
                heading: null,
                speed: null,
              },
              timestamp: currentNowMs(),
            });
            const makeDeniedError = () => ({
              code: 1,
              PERMISSION_DENIED: 1,
              POSITION_UNAVAILABLE: 2,
              TIMEOUT: 3,
              message: 'User denied Geolocation',
            });
            let nextWatchId = 1;
            const activeWatches = new Set();
            const schedule = (fn) => {
              if (typeof queueMicrotask === 'function') queueMicrotask(fn);
              else if (typeof setTimeout === 'function') setTimeout(fn, 0);
              else fn();
            };
            const mockGeolocation = {
              getCurrentPosition(success, error) {
                schedule(() => {
                  if (GEO.mode === 'coords') {
                    if (typeof success === 'function') success(makePosition());
                  } else if (typeof error === 'function') {
                    error(makeDeniedError());
                  }
                });
              },
              watchPosition(success, error) {
                const id = nextWatchId++;
                activeWatches.add(id);
                schedule(() => {
                  if (!activeWatches.has(id)) return;
                  if (GEO.mode === 'coords') {
                    if (typeof success === 'function') success(makePosition());
                  } else if (typeof error === 'function') {
                    error(makeDeniedError());
                  }
                });
                return id;
              },
              clearWatch(id) {
                activeWatches.delete(id);
              },
            };
            try {
              const target = (typeof Navigator !== 'undefined' && Navigator.prototype) || navigator;
              Object.defineProperty(target, 'geolocation', {
                get() { return mockGeolocation; },
                configurable: true,
              });
            } catch (_) {}

            if (navigator.permissions && typeof navigator.permissions.query === 'function') {
              const origQuery = navigator.permissions.query.bind(navigator.permissions);
              navigator.permissions.query = function(desc) {
                if (desc && desc.name === 'geolocation') {
                  const state = GEO.mode === 'coords' ? 'granted' : 'denied';
                  return Promise.resolve({
                    name: 'geolocation',
                    state,
                    onchange: null,
                    addEventListener() {},
                    removeEventListener() {},
                    dispatchEvent() { return false; },
                  });
                }
                return origQuery(desc);
              };
            }
          }

          // 6. Document text direction override
          if (DIR && typeof document !== 'undefined') {
            const applyDir = () => {
              const root = document.documentElement;
              if (root && root.getAttribute('dir') !== DIR) {
                root.setAttribute('dir', DIR);
              }
            };
            applyDir();
            if (typeof document.addEventListener === 'function') {
              document.addEventListener('DOMContentLoaded', applyDir, { once: true });
            }
            if (typeof MutationObserver === 'function') {
              const startObserver = () => {
                const root = document.documentElement;
                if (!root) return false;
                applyDir();
                const observer = new MutationObserver(() => applyDir());
                observer.observe(root, { attributes: true, attributeFilter: ['dir'] });
                return true;
              };
              if (!startObserver() && typeof document.addEventListener === 'function') {
                document.addEventListener('readystatechange', () => {
                  if (document.documentElement) startObserver();
                }, { once: true });
              }
            }
          }

          // 7. Pseudo-localization (accented glyphs + ~35% length expansion for i18n layout QA)
          if (PSEUDO && typeof document !== 'undefined') {
            const MAP = {
              a: 'á', b: 'ƀ', c: 'ç', d: 'đ', e: 'é', f: 'ƒ', g: 'ğ', h: 'ĥ',
              i: 'ï', j: 'ĵ', k: 'ķ', l: 'ĺ', m: 'ɱ', n: 'ñ', o: 'ö', p: 'þ',
              q: 'ǫ', r: 'ŕ', s: 'š', t: 'ţ', u: 'ü', v: 'ṽ', w: 'ŵ', x: 'ẋ',
              y: 'ý', z: 'ž',
              A: 'Å', B: 'Ɓ', C: 'Ç', D: 'Đ', E: 'É', F: 'Ƒ', G: 'Ğ', H: 'Ĥ',
              I: 'Ï', J: 'Ĵ', K: 'Ķ', L: 'Ĺ', M: 'Ṁ', N: 'Ñ', O: 'Ö', P: 'Þ',
              Q: 'Ǫ', R: 'Ŕ', S: 'Š', T: 'Ţ', U: 'Ü', V: 'Ṽ', W: 'Ŵ', X: 'Ẋ',
              Y: 'Ý', Z: 'Ž',
            };
            const SKIP_TAGS = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'CODE', 'PRE', 'TEXTAREA', 'SVG', 'MATH']);
            const PAD_WORDS = ['ĺöŕéɱ', 'ïþšüɱ', 'đöĺöŕ'];
            const processed = new WeakSet();

            const pseudoString = (raw) => {
              if (!raw || !/[A-Za-z]/.test(raw)) return raw;
              const lead = raw.match(/^\\s*/)[0];
              const trail = raw.match(/\\s*$/)[0];
              const core = raw.slice(lead.length, raw.length - trail.length);
              if (!core || (core.startsWith('[') && core.endsWith(']'))) return raw;
              // Preserve {{handlebars}}, {placeholders}, and %s/%d format tokens.
              const tokens = core.split(/(\\{\\{[^}]+\\}\\}|\\{[^}]+\\}|%[sdif])/g);
              let out = '';
              let letterCount = 0;
              for (let i = 0; i < tokens.length; i++) {
                const part = tokens[i];
                if (i % 2 === 1) {
                  out += part;
                } else {
                  for (const ch of part) {
                    if (MAP[ch]) {
                      out += MAP[ch];
                      letterCount++;
                    } else {
                      out += ch;
                    }
                  }
                }
              }
              if (letterCount === 0) return raw;
              const extra = Math.max(2, Math.round(letterCount * 0.35));
              let pad = '';
              let idx = 0;
              while (pad.length < extra) {
                pad += (pad ? ' ' : '') + PAD_WORDS[idx++ % PAD_WORDS.length];
              }
              return `${lead}[${out} ${pad.slice(0, extra)}]${trail}`;
            };

            const shouldSkipNode = (node) => {
              let el = node.parentElement;
              while (el) {
                if (SKIP_TAGS.has(el.tagName) || el.isContentEditable) return true;
                el = el.parentElement;
              }
              return false;
            };

            const transformTextNode = (node) => {
              if (!node || node.nodeType !== 3 || processed.has(node) || shouldSkipNode(node)) return;
              const next = pseudoString(node.nodeValue);
              processed.add(node);
              if (next !== node.nodeValue) node.nodeValue = next;
            };

            const walk = (root) => {
              if (!root) return;
              if (root.nodeType === 3) {
                transformTextNode(root);
                return;
              }
              if (root.nodeType !== 1) return;
              if (SKIP_TAGS.has(root.tagName)) return;
              if (root.placeholder && !root.dataset.__rnPseudoPlaceholder) {
                root.dataset.__rnPseudoPlaceholder = '1';
                root.placeholder = pseudoString(root.placeholder);
              }
              if (typeof document.createTreeWalker === 'function') {
                const walker = document.createTreeWalker(root, 4);
                let current;
                while ((current = walker.nextNode())) transformTextNode(current);
              }
            };

            const initPseudo = () => {
              if (!document.body) return;
              walk(document.body);
              if (typeof MutationObserver === 'function') {
                const observer = new MutationObserver((mutations) => {
                  for (const m of mutations) {
                    if (m.type === 'characterData') {
                      transformTextNode(m.target);
                    } else if (m.addedNodes) {
                      for (const n of m.addedNodes) walk(n);
                    }
                  }
                });
                observer.observe(document.body, { childList: true, subtree: true, characterData: true });
              }
            };

            if (document.readyState === 'loading') {
              document.addEventListener('DOMContentLoaded', initPseudo, { once: true });
            } else {
              initPseudo();
            }
          }
        })();
        """
    }

    private func jsString(_ value: String?) -> String {
        guard let value,
            let data = try? JSONSerialization.data(withJSONObject: [value]),
            let json = String(data: data, encoding: .utf8),
            json.count >= 2
        else { return "null" }
        return String(json.dropFirst().dropLast())
    }

    private func jsStringArray(_ values: [String]?) -> String {
        guard let values,
            let data = try? JSONSerialization.data(withJSONObject: values),
            let json = String(data: data, encoding: .utf8)
        else { return "null" }
        return json
    }
}
