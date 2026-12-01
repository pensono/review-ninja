import AppKit
import ReviewCore
import SwiftUI

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha)
    }

    /// A color that follows the light or dark appearance it is drawn in.
    static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
        dynamic(light: NSColor(hex: light), dark: NSColor(hex: dark))
    }

    static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        }
    }
}

/// Colors and measurements of the diff view.
enum Theme {
    static let codeFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    static let numberFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)

    static let lineHeight: CGFloat = 20
    /// Height of the bars that stand in for folded or unknown lines.
    static let bandHeight: CGFloat = 28
    static let numberWidth: CGFloat = 46
    static let markWidth: CGFloat = 20
    static let codePadding: CGFloat = 6
    static let tabColumns = 4
    /// Space kept above a line that navigation scrolls to, so it has context.
    static let scrollPadding: CGFloat = 60

    static let charWidth: CGFloat = ("0" as NSString).size(withAttributes: [.font: codeFont]).width

    /// Width of everything left of the code: the line numbers and the +/- column.
    static func gutterWidth(_ mode: ViewMode) -> CGFloat {
        (mode == .split ? numberWidth : numberWidth * 2) + markWidth
    }

    static let background = NSColor.textBackgroundColor
    static let panel = NSColor.dynamic(light: 0xF6F6F7, dark: 0x232325)
    static let separator = NSColor.separatorColor
    /// A divider being dragged: Tailwind's blue-500, matching the web app.
    static let dragging = NSColor(hex: 0x3B82F6)

    static let addBackground = NSColor.dynamic(light: 0xE6FFEC, dark: 0x16291E)
    static let addGutter = NSColor.dynamic(light: 0xCCFFD8, dark: 0x1D3D2A)
    static let addEmphasis = NSColor.dynamic(light: 0xABF2BC, dark: 0x2A6A3C)
    static let addText = NSColor.dynamic(light: 0x1A7F37, dark: 0x3FB950)

    static let delBackground = NSColor.dynamic(light: 0xFFEBE9, dark: 0x30191B)
    static let delGutter = NSColor.dynamic(light: 0xFFD7D5, dark: 0x4A2023)
    static let delEmphasis = NSColor.dynamic(light: 0xFFB8B3, dark: 0x7D2A2F)
    static let delText = NSColor.dynamic(light: 0xCF222E, dark: 0xF85149)

    /// The half of a split row with no line on it.
    static let emptyBackground = NSColor.dynamic(light: 0xF3F3F4, dark: 0x202022)
    static let selectedBackground = NSColor.dynamic(light: 0xFFF5C2, dark: 0x40371A)
    static let selectedGutter = NSColor.dynamic(light: 0xFFE98A, dark: 0x5E4F1C)
    static let findMatch = NSColor.dynamic(
        light: NSColor(hex: 0xEA5C00, alpha: 0.2), dark: NSColor(hex: 0xEA5C00, alpha: 0.33))
    static let sameText = NSColor.dynamic(
        light: NSColor(hex: 0xADD6FF, alpha: 0.5), dark: NSColor(hex: 0xADD6FF, alpha: 0.15))
    static let findCurrent = NSColor.dynamic(light: NSColor(hex: 0xFFC400, alpha: 0.55), dark: NSColor(hex: 0x515C6A))
    static let findCurrentBorder = NSColor.dynamic(
        light: NSColor(hex: 0xD68C00), dark: NSColor(hex: 0xFFAA00, alpha: 0.8))
    static let lineNumber = NSColor.tertiaryLabelColor
    static let warning = NSColor.dynamic(light: 0x9A6700, dark: 0xD29922)
    static let merged = NSColor.dynamic(light: 0x8250DF, dark: 0xA371F7)
    /// Apple's system green, darkened by a fifth: the merge button.
    static let merge = NSColor.dynamic(light: 0x2A9F47, dark: 0x26A746)
    static let draft = NSColor.dynamic(light: 0x6E7781, dark: 0x636366)
}

extension Color {
    static let diffAdd = Color(nsColor: Theme.addText)
    static let diffDel = Color(nsColor: Theme.delText)
    static let panel = Color(nsColor: Theme.panel)
    static let warning = Color(nsColor: Theme.warning)
    static let merged = Color(nsColor: Theme.merged)
    static let merge = Color(nsColor: Theme.merge)
    static let draft = Color(nsColor: Theme.draft)
}

extension View {
    /// Liquid Glass behind something floating over the window; before macOS 26, a material with an edge and a shadow.
    @ViewBuilder
    func floatingGlass(cornerRadius: CGFloat, shadowRadius: CGFloat) -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        } else {
            background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
                .overlay { RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(Color(nsColor: .separatorColor)) }
                .shadow(color: .black.opacity(0.2), radius: shadowRadius, y: shadowRadius / 3)
        }
    }

    /// A bar along the top of a scroll view. On macOS 26 the content fades out beneath it, as under the toolbar.
    @ViewBuilder
    func topBar(@ViewBuilder _ content: () -> some View) -> some View {
        if #available(macOS 26, *) {
            safeAreaBar(edge: .top, spacing: 0, content: content)
        } else {
            safeAreaInset(edge: .top, spacing: 0) {
                content().background(.bar).overlay(alignment: .bottom) { Divider() }
            }
        }
    }

    /// A bar along the bottom of a scroll view. On macOS 26 the content fades out beneath it, as under the toolbar.
    @ViewBuilder
    func bottomBar(@ViewBuilder _ content: () -> some View) -> some View {
        if #available(macOS 26, *) {
            safeAreaBar(edge: .bottom, spacing: 0, content: content)
        } else {
            safeAreaInset(edge: .bottom, spacing: 0) {
                content().background(.bar).overlay(alignment: .top) { Divider() }
            }
        }
    }
}

/// "3h", "2d": how long ago something happened, as briefly as possible.
func timeAgo(_ date: Date, now: Date = .now) -> String {
    let seconds = max(0, now.timeIntervalSince(date))
    switch seconds {
    case ..<60: return "now"
    case ..<3600: return "\(Int(seconds / 60))m"
    case ..<86_400: return "\(Int(seconds / 3600))h"
    case ..<(86_400 * 30): return "\(Int(seconds / 86_400))d"
    case ..<(86_400 * 365): return "\(Int(seconds / (86_400 * 30)))mo"
    default: return "\(Int(seconds / (86_400 * 365)))y"
    }
}

func timeAgoPhrase(_ date: Date) -> String {
    let short = timeAgo(date)
    return short == "now" ? "just now" : "\(short) ago"
}

/// When `timeAgo(date)` next reads differently, after `now`.
func nextTimeAgoChange(_ date: Date, after now: Date) -> Date {
    let seconds = max(0, now.timeIntervalSince(date))
    let (size, limit): (TimeInterval, TimeInterval) =
        switch seconds {
        case ..<60: (60, 60)
        case ..<3600: (60, 3600)
        case ..<86_400: (3600, 86_400)
        case ..<(86_400 * 30): (86_400, 86_400 * 30)
        case ..<(86_400 * 365): (86_400 * 30, 86_400 * 365)
        default: (86_400 * 365, .infinity)
        }
    return date.addingTimeInterval(min(((seconds / size).rounded(.down) + 1) * size, limit))
}

/// The moments a relative time changes, so a `TimelineView` redraws it then and only then.
private struct TimeAgoSchedule: TimelineSchedule {
    let date: Date

    func entries(from start: Date, mode: Mode) -> UnfoldFirstSequence<Date> {
        sequence(first: start) { nextTimeAgoChange(date, after: $0) }
    }
}

/// How long ago `date` was, as `timeAgo` or `timeAgoPhrase` puts it, drawn again whenever the text changes.
struct Ago<Content: View>: View {
    let date: Date
    let phrase: Bool
    let content: (String) -> Content

    init(_ date: Date, phrase: Bool = false, @ViewBuilder content: @escaping (String) -> Content) {
        self.date = date
        self.phrase = phrase
        self.content = content
    }

    var body: some View {
        TimelineView(TimeAgoSchedule(date: date)) { _ in
            content(phrase ? timeAgoPhrase(date) : timeAgo(date))
        }
    }
}

extension Ago where Content == Text {
    init(_ date: Date, phrase: Bool = false) {
        self.init(date, phrase: phrase) { Text($0) }
    }
}
