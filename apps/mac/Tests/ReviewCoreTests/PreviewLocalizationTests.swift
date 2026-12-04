import Foundation
import JavaScriptCore
import ReviewCore
import Testing

@Suite struct PreviewLocalizationTests {
    @Test func normalizesLanguageTagsAndBuildsMultiLanguageAcceptLanguageHeader() {
        #expect(PreviewLocalization.normalizeLanguageTag("en_us") == "en-US")
        #expect(PreviewLocalization.normalizeLanguageTag("zh_hans_cn") == "zh-Hans-CN")
        #expect(PreviewLocalization.normalizeLanguageTag("  ja-jp  ") == "ja-JP")
        #expect(PreviewLocalization.normalizeLanguageTag("fr") == "fr")
        #expect(PreviewLocalization.normalizeLanguageTag("") == nil)
        #expect(PreviewLocalization.normalizeLanguageTag("1234") == nil)
        #expect(PreviewLocalization.normalizeLanguageTag("en-US; bad") == nil)

        let jp = PreviewLocalization(language: "ja-JP")
        #expect(jp.navigatorLanguages == ["ja-JP", "ja"])
        #expect(jp.acceptLanguageHeader == "ja-JP,ja;q=0.9")

        let multi = PreviewLocalization(languages: ["de-CH", "fr-CH", "en-US"])
        #expect(multi.language == "de-CH")
        #expect(multi.navigatorLanguages == ["de-CH", "de", "fr-CH", "fr", "en-US", "en"])
        #expect(multi.acceptLanguageHeader == "de-CH,de;q=0.9,fr-CH;q=0.8,fr;q=0.7,en-US;q=0.6,en;q=0.5")
    }

    @Test func validatesTimeZonesOffsetsAndLocalGeoHeaders() throws {
        #expect(PreviewLocalization.normalizeTimeZone("Asia/Tokyo") == "Asia/Tokyo")
        #expect(PreviewLocalization.normalizeTimeZone("UTC") == "UTC")
        #expect(PreviewLocalization.normalizeTimeZone("Not/A_Zone") == nil)

        let july = Date(timeIntervalSince1970: 1_783_166_400)
        #expect(PreviewLocalization.utcOffsetLabel(for: "UTC", at: july) == "UTC")
        #expect(PreviewLocalization.utcOffsetLabel(for: "Asia/Tokyo", at: july) == "UTC+9")
        #expect(PreviewLocalization.utcOffsetLabel(for: "Asia/Kolkata", at: july) == "UTC+5:30")
        #expect(PreviewLocalization.utcOffsetLabel(for: "America/New_York", at: july) == "UTC-4")

        let loc = PreviewLocalization(
            language: "ja-JP",
            timeZone: "Asia/Tokyo",
            geolocation: .coordinates(latitude: 35.6762, longitude: 139.6503),
            geoCountry: "jp"
        )
        let localURL = try #require(URL(string: "http://localhost:3000/pricing"))
        let localHeaders = loc.requestHeaders(for: localURL)
        #expect(localHeaders["Accept-Language"] == "ja-JP,ja;q=0.9")
        #expect(localHeaders["x-vercel-ip-country"] == "JP")
        #expect(localHeaders["cf-ipcountry"] == "JP")
        #expect(localHeaders["x-vercel-ip-timezone"] == "Asia/Tokyo")
        #expect(localHeaders["x-vercel-ip-latitude"] == "35.6762")
        #expect(localHeaders["x-vercel-ip-longitude"] == "139.6503")

        let remoteURL = try #require(URL(string: "https://example.com/pricing"))
        let remoteHeaders = loc.requestHeaders(for: remoteURL)
        #expect(remoteHeaders["Accept-Language"] == "ja-JP,ja;q=0.9")
        #expect(remoteHeaders["x-vercel-ip-country"] == nil)
        #expect(remoteHeaders["cf-ipcountry"] == nil)
    }

    @Test func defaultLocalizationInjectsNoScript() {
        #expect(PreviewLocalization.default.isDefault)
        #expect(PreviewLocalization.default.activeOverrideCount == 0)
        #expect(PreviewLocalization.default.summaryDescription == "System")
        #expect(PreviewLocalization.default.userScriptSource() == nil)
    }

    @Test func injectedScriptOverridesNavigatorIntlDateCalendarNumberingAndWeekInfo() throws {
        let loc = PreviewLocalization(
            languages: ["de-DE", "en-US"],
            timeZone: "America/New_York",
            direction: .rtl,
            hourCycle: .h23,
            calendar: .japanese,
            numberingSystem: .arab,
            firstDayOfWeek: .saturday
        )
        let script = try #require(loc.userScriptSource())

        let context = try #require(JSContext())
        var jsError: String?
        context.exceptionHandler = { _, exception in
            jsError = exception?.toString()
        }

        context.evaluateScript("""
            function Navigator() {}
            globalThis.Navigator = Navigator;
            globalThis.navigator = new Navigator();
            """)
        context.evaluateScript(script)
        #expect(jsError == nil)

        #expect(context.evaluateScript("navigator.language")?.toString() == "de-DE")
        #expect(context.evaluateScript("navigator.languages.join(',')")?.toString() == "de-DE,de,en-US,en")

        #expect(context.evaluateScript("Intl.DateTimeFormat().resolvedOptions().locale")?.toString() == "de-DE")
        #expect(
            context.evaluateScript("Intl.DateTimeFormat().resolvedOptions().timeZone")?.toString()
                == "America/New_York"
        )
        #expect(context.evaluateScript("Intl.DateTimeFormat().resolvedOptions().calendar")?.toString() == "japanese")
        #expect(
            context.evaluateScript("Intl.DateTimeFormat().resolvedOptions().numberingSystem")?.toString() == "arab"
        )
        #expect(
            context.evaluateScript("Intl.DateTimeFormat(undefined, { timeStyle: 'short' }).resolvedOptions().hourCycle")?
                .toString() == "h23"
        )
        // Arabic-Indic digits from numberingSystem: arab
        let formattedNumber = context.evaluateScript("new Intl.NumberFormat().format(123)")?.toString() ?? ""
        #expect(formattedNumber.contains("١٢٣"))

        // First day of week override via Intl.Locale
        #expect(context.evaluateScript("new Intl.Locale('en-US').weekInfo.firstDay")?.toInt32() == 6)
        #expect(context.evaluateScript("new Intl.Locale('en-US').weekInfo.weekend.join(',')")?.toString() == "5,6")

        // Verify DST handling in America/New_York: EST (+300) in January, EDT (+240) in July.
        #expect(context.evaluateScript("new Date('2026-01-15T12:00:00Z').getTimezoneOffset()")?.toInt32() == 300)
        #expect(context.evaluateScript("new Date('2026-01-15T12:00:00Z').getHours()")?.toInt32() == 7)
        #expect(context.evaluateScript("new Date('2026-07-04T12:00:00Z').getTimezoneOffset()")?.toInt32() == 240)
        #expect(context.evaluateScript("new Date('2026-07-04T12:00:00Z').getHours()")?.toInt32() == 8)

        #expect(
            context.evaluateScript("new Date(2026, 6, 4, 12, 30, 0).toISOString()")?.toString()
                == "2026-07-04T16:30:00.000Z"
        )
        #expect(context.evaluateScript("new Date(2026, 6, 4, 12, 30, 0) instanceof Date")?.toBool() == true)

        #expect(
            context.evaluateScript("""
                (() => {
                  const d = new Date('2026-07-04T16:00:00.000Z');
                  d.setHours(9, 15, 0, 0);
                  return d.toISOString();
                })()
                """)?.toString() == "2026-07-04T13:15:00.000Z"
        )
        #expect(jsError == nil)
    }

    @Test func injectedScriptOverridesClockAndGeolocation() throws {
        // Fixed timestamp: 2028-02-29T18:30:00Z (Leap Day)
        let leapDay = Date(timeIntervalSince1970: 1_835_461_800)
        let loc = PreviewLocalization(
            timeZone: "Asia/Kolkata",
            geolocation: .coordinates(latitude: 35.6762, longitude: 139.6503),
            dateTime: .fixed(leapDay)
        )
        let script = try #require(loc.userScriptSource())

        let context = try #require(JSContext())
        var jsError: String?
        context.exceptionHandler = { _, exception in
            jsError = exception?.toString()
        }

        context.evaluateScript("""
            function Navigator() {}
            globalThis.Navigator = Navigator;
            globalThis.navigator = new Navigator();
            """)
        context.evaluateScript(script)
        #expect(jsError == nil)

        #expect(context.evaluateScript("Date.now()")?.toDouble() == 1_835_461_800_000)
        #expect(context.evaluateScript("new Date().toISOString()")?.toString() == "2028-02-29T18:30:00.000Z")
        // 18:30Z in Asia/Kolkata (+5:30) is 00:00 on March 1, 2028!
        #expect(context.evaluateScript("new Date().getMonth()")?.toInt32() == 2)
        #expect(context.evaluateScript("new Date().getDate()")?.toInt32() == 1)
        #expect(context.evaluateScript("new Date().getHours()")?.toInt32() == 0)
        #expect(context.evaluateScript("new Date().getTimezoneOffset()")?.toInt32() == -330)

        // Verify synchronous fallback geolocation callback in bare JSContext (no queueMicrotask/setTimeout).
        context.evaluateScript("""
            var geoResult = null;
            navigator.geolocation.getCurrentPosition(function(pos) {
              geoResult = pos.coords.latitude + ',' + pos.coords.longitude;
            });
            """)
        // Drain microtask queue in JSContext by evaluating a harmless expression.
        #expect(context.evaluateScript("geoResult")?.toString() == "35.6762,139.6503")
        #expect(jsError == nil)
    }

    @Test func savedPresetsRoundTripThroughJSON() throws {
        let preset = PreviewLocalization.SavedPreset(
            name: "Swiss Fallback QA",
            localization: PreviewLocalization(
                languages: ["de-CH", "fr-CH", "en-US"],
                timeZone: "Europe/Zurich",
                direction: .ltr,
                hourCycle: .h23,
                calendar: .gregory,
                numberingSystem: .latn,
                firstDayOfWeek: .monday,
                geolocation: .coordinates(latitude: 47.3769, longitude: 8.5417),
                dateTime: .offset(86_400),
                pseudoLocalization: true,
                geoCountry: "CH"
            )
        )
        let data = try JSONEncoder().encode([preset])
        let decoded = try JSONDecoder().decode([PreviewLocalization.SavedPreset].self, from: data)
        #expect(decoded == [preset])
    }
}
