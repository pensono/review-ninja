import ReviewCore
import SwiftUI

struct PullStateIcon: View {
    let state: PullState
    let isDraft: Bool

    var body: some View {
        // The symbol's own name means nothing to someone who cannot see it.
        switch state {
        case .merged:
            Image(systemName: "arrow.triangle.merge").foregroundStyle(Color.merged).accessibilityLabel("Merged")
        case .closed:
            Image(systemName: "xmark.circle").foregroundStyle(Color.diffDel).accessibilityLabel("Closed")
        case .open:
            Image(systemName: "arrow.triangle.pull")
                .foregroundStyle(isDraft ? Color.secondary : Color.diffAdd)
                .accessibilityLabel(isDraft ? "Draft" : "Open")
        }
    }
}

struct CheckStateIcon: View {
    let state: CheckState?

    var body: some View {
        switch state {
        case .success:
            Image(systemName: "checkmark").foregroundStyle(Color.diffAdd).accessibilityLabel("Checks passed")
        case .failure, .error:
            Image(systemName: "xmark").foregroundStyle(Color.diffDel).accessibilityLabel("Checks failed")
        case .pending, .expected:
            Image(systemName: "circle.dotted").foregroundStyle(Color.warning).accessibilityLabel("Checks running")
        case nil: EmptyView()
        }
    }
}

struct DiffStat: View {
    let additions: Int
    let deletions: Int

    var body: some View {
        HStack(spacing: 5) {
            Text("+\(additions)").foregroundStyle(Color.diffAdd)
            Text("−\(deletions)").foregroundStyle(Color.diffDel)
        }
        .font(.system(size: 11, design: .monospaced))
    }
}

/// Approved or changes requested; nothing while a review is still needed.
private struct ReviewBadge: View {
    let decision: ReviewDecision?

    var body: some View {
        if let (label, color) = style {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(color)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 3))
                .fixedSize()
        }
    }

    private var style: (String, Color)? {
        switch decision {
        case .approved: ("Approved", .diffAdd)
        case .changesRequested: ("Changes requested", .diffDel)
        case .reviewRequired, nil: nil
        }
    }
}

/// Checks that need attention, failing or still running; passing checks stay quiet.
private struct ChecksBadge: View {
    let state: CheckState?

    var body: some View {
        if let (symbol, color, meaning) = style {
            HStack(spacing: 2) {
                Image(systemName: symbol).font(.system(size: 8, weight: .bold))
                Text("Checks")
            }
            .foregroundStyle(color)
            .fixedSize()
            .help(meaning)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(meaning)
        }
    }

    private var style: (String, Color, String)? {
        switch state {
        case .failure, .error: ("xmark", .diffDel, "Checks failed")
        case .pending, .expected: ("circle.dotted", .warning, "Checks running")
        case .success, nil: nil
        }
    }
}

private struct PullRow: View {
    let pull: PullSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                PullStateIcon(state: pull.state, isDraft: pull.isDraft)
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 14)
                Text(pull.title).lineLimit(1)
            }
            HStack(spacing: 5) {
                Text("\(pull.ref.repo) #\(String(pull.ref.number))").lineLimit(1)
                if let author = pull.author {
                    Text("·").accessibilityHidden(true)
                    Text(author.login).lineLimit(1)
                }
                Spacer(minLength: 4)
                ReviewBadge(decision: pull.reviewDecision)
                ChecksBadge(state: pull.checkState)
                Text(timeAgo(pull.updatedAt))
                    .monospacedDigit()
                    // A fixed width keeps the badges of every row in line.
                    .frame(width: 26, alignment: .trailing)
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.leading, 20)
        }
        .padding(.vertical, 2)
        // One element per pull request: an inbox of a hundred is then a hundred
        // stops for VoiceOver, not six hundred.
        .accessibilityElement(children: .combine)
        .help("\(pull.ref.description) — \(pull.title)")
    }
}

private struct SidebarSection: Identifiable {
    var id: String
    var title: String
    /// Nil until first loaded.
    var pulls: [PullSummary]?
    /// Shown beside the title; how many match, when more than `pulls` holds.
    var total: Int?
    var error: String?
    /// High Priority before it has rules.
    var needsSetup = false
    /// Left out while it has nothing to list, unless it is the only section showing.
    var hideEmpty = false
}

/// Rows a section lists until asked for more.
private let sectionRows = 7

/// Pinned and recently opened pull requests, then the inbox: those the viewer's rules call
/// high priority, waiting on the viewer, written by them, or reviewed by them.
struct Sidebar: View {
    @Bindable var app: AppModel
    @State private var expanded: Set<String> = []
    @State private var hoveredHeader: String?
    @Environment(\.openSettings) private var openSettings

    private var filter: String { app.inboxFilter.trimmingCharacters(in: .whitespaces) }

    private func filtered(_ all: [PullSummary]) -> [PullSummary] {
        guard !filter.isEmpty else { return all }
        return all.filter { fuzzyScore(filter, "\($0.ref.description) \($0.title) \($0.author?.login ?? "")") != nil }
    }

    private var sections: [SidebarSection] {
        [
            SidebarSection(id: "pinned", title: "Pinned", pulls: app.saved.pinned, hideEmpty: true),
            SidebarSection(id: "recents", title: "Recents", pulls: app.saved.shownRecents, hideEmpty: true),
        ]
            + InboxSectionID.allCases.map { id in
                let section = app.inbox[id].map(app.saved.withoutPinned)
                return SidebarSection(
                    id: id.rawValue, title: id.title, pulls: section?.pulls, total: section?.total,
                    error: app.inboxErrors[id], needsSetup: id == .highPriority && app.priorityRules.isEmpty)
            }
    }

    @ViewBuilder
    private func headerMenu(_ section: SidebarSection, alone: Bool) -> some View {
        Button(alone ? "Show All Sections" : "Show Only This Section") {
            app.setSidebarSection(alone ? nil : section.id)
        }
        if let id = InboxSectionID(rawValue: section.id) {
            Divider()
            if !section.needsSetup {
                Button("Refresh") { app.refreshInbox([id]) }
            }
            if id == .highPriority {
                Button("High Priority Settings…") { openSettings() }
            }
        }
    }

    private func row(_ pull: PullSummary) -> some View {
        PullRow(pull: pull)
            .tag(pull.ref)
            .contextMenu {
                Button(app.saved.isPinned(pull.id) ? "Unpin" : "Pin") { app.togglePin(pull) }
            }
    }

    var body: some View {
        let all = sections
        let shownSections = all.first { $0.id == app.sidebarSection }.map { [$0] } ?? all
        List(selection: Binding(get: { app.pull?.ref }, set: { app.open($0) })) {
            ForEach(shownSections) { section in
                let alone = section.id == app.sidebarSection
                let pulls = filtered(section.pulls ?? [])
                let empty = section.hideEmpty && section.pulls?.isEmpty == true
                // While filtering, sections with no matches only add noise.
                let unmatched = !filter.isEmpty && (pulls.isEmpty || section.needsSetup)
                if alone || !(empty || unmatched) {
                    // Filtering already narrows the list, so every match shows.
                    let limited = !alone && filter.isEmpty && pulls.count > sectionRows
                    let isExpanded = expanded.contains(section.id)
                    Section {
                        ForEach(limited && !isExpanded ? Array(pulls.prefix(sectionRows)) : pulls) { row($0) }
                        if limited {
                            Button(isExpanded ? "Show Fewer" : "Show \(pulls.count - sectionRows) More") {
                                if isExpanded { expanded.remove(section.id) } else { expanded.insert(section.id) }
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        if section.needsSetup {
                            SettingsLink { Text("Choose what counts in Settings…") }
                                .buttonStyle(.plain)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if let error = section.error {
                            Text(error).font(.caption).foregroundStyle(.secondary)
                        } else if pulls.isEmpty {
                            Text(section.pulls == nil ? "Loading…" : "Nothing here")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    } header: {
                        HStack {
                            Text(section.title)
                            if !section.needsSetup, let total = section.total {
                                Text(String(total)).foregroundStyle(.tertiary)
                            }
                            Spacer()
                            Button(alone ? "Show All" : "Show Only") {
                                app.setSidebarSection(alone ? nil : section.id)
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .opacity(alone || hoveredHeader == section.id ? 1 : 0)
                            .help(alone ? "Show every section" : "Show only this section, with all it has")
                        }
                        // In line with the end of the rows rather than the edge of the list.
                        .padding(.trailing, 10)
                        .contentShape(Rectangle())
                        .contextMenu { headerMenu(section, alone: alone) }
                        .onHover { inside in
                            if inside {
                                hoveredHeader = section.id
                            } else if hoveredHeader == section.id {
                                hoveredHeader = nil
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $app.inboxFilter, placement: .sidebar, prompt: "Filter")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let viewer = app.viewer {
                HStack(spacing: 8) {
                    Avatar(actor: Actor(login: viewer.login, avatarURL: viewer.avatarURL), size: 18)
                    Text(viewer.login).lineLimit(1)
                    Spacer()
                    if app.inboxLoading { ProgressView().controlSize(.small) }
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(.bar)
                .overlay(alignment: .top) { Divider() }
            }
        }
    }
}
