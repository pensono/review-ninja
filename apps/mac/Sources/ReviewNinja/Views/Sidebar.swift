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
                Spacer(minLength: 0)
                ReviewBadge(decision: pull.reviewDecision)
                ChecksBadge(state: pull.checkState)
                    .font(.system(size: 11))
            }
            HStack(spacing: 5) {
                Text(pull.ref.repo).lineLimit(1)
                Text("#\(String(pull.ref.number))").fixedSize()
                Spacer(minLength: 8)
                if let author = pull.author {
                    Text(author.login).lineLimit(1)
                }
                Ago(pull.updatedAt)
                    .monospacedDigit()
                    // A fixed width keeps the authors of every row in line.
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

/// A session pinned in Cursor, read from this Mac's checkout of it.
private struct SessionRow: View {
    let session: CursorSession

    private var place: String {
        if session.isCloud { return "Runs in the cloud" }
        guard session.folder != nil else { return "No folder" }
        return [session.project, session.branch].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: session.isCloud ? "cloud" : "display")
                    // A sidebar list would otherwise shade the screen in, outweighing the pull requests' icons.
                    .symbolVariant(.none)
                    .symbolRenderingMode(.monochrome)
                    .font(.system(size: 11, weight: .light))
                    .foregroundStyle(.secondary)
                    .frame(width: 14)
                    .accessibilityHidden(true)
                Text(session.name).lineLimit(1)
            }
            HStack(spacing: 5) {
                Text(place).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                if let updatedAt = session.updatedAt {
                    Ago(updatedAt)
                        .monospacedDigit()
                        .frame(width: 26, alignment: .trailing)
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.leading, 20)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .help(session.folder.map { "\(session.name) — \($0)" } ?? session.name)
    }
}

private enum SidebarItem: Identifiable {
    case pull(PullSummary)
    case session(CursorSession)

    var id: PullRef {
        switch self {
        case .pull(let pull): pull.ref
        case .session(let session): .session(session.id)
        }
    }

    /// What the filter matches against.
    var haystack: String {
        switch self {
        case .pull(let pull): "\(pull.ref.description) \(pull.title) \(pull.author?.login ?? "")"
        case .session(let session): "\(session.name) \(session.project ?? "") \(session.branch ?? "")"
        }
    }
}

private struct SidebarSection: Identifiable {
    var id: String
    var title: String
    /// Nil until first loaded.
    var items: [SidebarItem]?
    var error: String?
    /// One of the viewer's own sections, searched by their rules.
    var custom = false
    /// A custom section before it has rules.
    var needsSetup = false
    /// Left out while it has nothing to list, unless it is the only section showing.
    var hideEmpty = false
}

/// Rows a section lists until asked for more.
private let sectionRows = 7

/// Pinned and recently opened pull requests, the viewer's own sections, and the inbox:
/// those waiting on the viewer, written by them, or reviewed by them. In the order the
/// viewer arranged them.
struct Sidebar: View {
    @Bindable var app: AppModel
    @State private var expanded: Set<String> = []
    @State private var hoveredHeader: String?
    @Environment(\.openSettings) private var openSettings

    private var filter: String { app.inboxFilter.trimmingCharacters(in: .whitespaces) }

    private func filtered(_ all: [SidebarItem]) -> [SidebarItem] {
        guard !filter.isEmpty else { return all }
        return all.filter { fuzzyScore(filter, $0.haystack) != nil }
    }

    private var sections: [SidebarSection] {
        let inbox = { (id: String) in app.inbox[id].map(app.saved.withoutPinned)?.pulls.map(SidebarItem.pull) }
        let all =
            [
                SidebarSection(
                    id: "pinned", title: "Pinned", items: app.saved.pinned.map(SidebarItem.pull), hideEmpty: true),
                SidebarSection(
                    id: "recents", title: "Recents", items: app.saved.shownRecents.map(SidebarItem.pull),
                    hideEmpty: true),
                SidebarSection(
                    id: AppModel.cursorSectionID, title: "Cursor Sessions",
                    items: app.sessions?.map(SidebarItem.session), hideEmpty: true),
            ]
            + app.customSections.map { custom in
                SidebarSection(
                    id: custom.id, title: custom.name, items: inbox(custom.id),
                    error: app.inboxErrors[custom.id], custom: true, needsSetup: custom.rules.isEmpty)
            }
            + InboxSectionID.allCases.map { id in
                SidebarSection(
                    id: id.rawValue, title: id.title, items: inbox(id.rawValue),
                    error: app.inboxErrors[id.rawValue])
            }
        return app.shownSectionIDs.compactMap { id in all.first { $0.id == id } }
    }

    private func editSection(_ id: String) {
        app.settingsTab = .sidebar
        app.editingSectionID = id
        openSettings()
    }

    @ViewBuilder
    private func headerMenu(_ section: SidebarSection, alone: Bool, listed: Set<String>) -> some View {
        Button(alone ? "Show All Sections" : "Show Only This Section") {
            app.setSidebarSection(alone ? nil : section.id)
        }
        if section.id == AppModel.cursorSectionID {
            Divider()
            Button("Refresh") { app.refreshSessions() }
        }
        if InboxSectionID(rawValue: section.id) != nil || section.custom {
            Divider()
            if !section.needsSetup {
                Button("Refresh") { app.refreshInbox([section.id], asked: true) }
            }
            if section.custom {
                Button("Edit Section…") { editSection(section.id) }
            }
        }
        let up = moveSection(app.sectionIDs, section.id, by: -1, shown: listed)
        let down = moveSection(app.sectionIDs, section.id, by: 1, shown: listed)
        Divider()
        if let up { Button("Move Up") { app.setSectionOrder(up) } }
        if let down { Button("Move Down") { app.setSectionOrder(down) } }
        Button("Hide Section") { app.setSectionHidden(section.id, true) }
    }

    @ViewBuilder
    private func row(_ item: SidebarItem) -> some View {
        switch item {
        case .pull(let pull):
            PullRow(pull: pull)
                .tag(pull.ref)
                .contextMenu {
                    let pinned = app.saved.isPinned(pull.id)
                    Button(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin") { app.togglePin(pull) }
                    if PullStateButtons.available(pull) {
                        Divider()
                        PullStateButtons(app: app, pull: pull)
                    }
                }
        case .session(let session):
            SessionRow(session: session)
                .tag(item.id)
                .contextMenu {
                    if let folder = session.folder {
                        Button("Show in Finder", systemImage: "folder") {
                            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder)
                        }
                    }
                }
        }
    }

    private func shows(_ section: SidebarSection) -> Bool {
        if section.id == app.sidebarSection { return true }
        let empty = section.hideEmpty && section.items?.isEmpty == true
        // While filtering, sections with no matches only add noise.
        let unmatched = !filter.isEmpty && (filtered(section.items ?? []).isEmpty || section.needsSetup)
        return !(empty || unmatched)
    }

    var body: some View {
        let all = sections
        let shownSections = all.first { $0.id == app.sidebarSection }.map { [$0] } ?? all
        // Sections left out while empty are not a step when moving another past them.
        let listed = Set(all.filter { !($0.hideEmpty && $0.items?.isEmpty == true) }.map(\.id))
        let top = shownSections.first(where: shows)?.id
        List(selection: Binding(get: { app.pull?.ref }, set: { app.open($0) })) {
            ForEach(shownSections) { section in
                let alone = section.id == app.sidebarSection
                let items = filtered(section.items ?? [])
                if shows(section) {
                    // Filtering already narrows the list, so every match shows.
                    let limited = !alone && filter.isEmpty && items.count > sectionRows
                    let isExpanded = expanded.contains(section.id)
                    Section {
                        ForEach(limited && !isExpanded ? Array(items.prefix(sectionRows)) : items) { row($0) }
                        if limited {
                            Button(isExpanded ? "Show Fewer" : "Show \(items.count - sectionRows) More") {
                                if isExpanded { expanded.remove(section.id) } else { expanded.insert(section.id) }
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        if section.needsSetup {
                            Button("Choose what counts in Settings…") { editSection(section.id) }
                                .buttonStyle(.plain)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if let error = section.error {
                            Text(error).font(.caption).foregroundStyle(.secondary)
                        } else if items.isEmpty {
                            Text(section.items == nil ? "Loading…" : "Nothing here")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    } header: {
                        HStack {
                            Text(section.title)
                            if section.id == top {
                                SyncSpinner(
                                    active: app.inboxLoading || app.savedLoading, delay: .milliseconds(300),
                                    immediate: app.sidebarRefreshAsked, size: .mini, keepsSpace: false
                                )
                                .help("Refreshing")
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
                        .contextMenu { headerMenu(section, alone: alone, listed: listed) }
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
        // Cursor can't tell anyone when a session is pinned, so look now and then.
        .task {
            while !Task.isCancelled {
                app.refreshSessions()
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard NSApp.occlusionState.contains(.visible) else { continue }
                await app.checkInbox()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await app.checkInbox(staleAfter: .seconds(60)) }
        }
        .bottomBar {
            if let viewer = app.viewer {
                HStack(spacing: 8) {
                    Avatar(actor: Actor(login: viewer.login, avatarURL: viewer.avatarURL), size: 18)
                    Text(viewer.login).lineLimit(1)
                    Spacer()
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .frame(height: 34)
            }
        }
    }
}
