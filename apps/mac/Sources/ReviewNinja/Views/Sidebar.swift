import ReviewCore
import SwiftUI

struct PullStateIcon: View {
    let state: PullState
    let isDraft: Bool
    var emphasized = false
    var size: CGFloat = 13

    var body: some View {
        // The glyph alone has no text for VoiceOver, so each state supplies an explicit label.
        switch state {
        case .merged:
            GitIcon(.pullMerged, size: size)
                .foregroundStyle(emphasized ? Color.white : Color.merged)
                .accessibilityLabel("Merged")
        case .closed:
            GitIcon(.pullClosed, size: size)
                .foregroundStyle(emphasized ? Color.white : Color.diffDel)
                .accessibilityLabel("Closed")
        case .open:
            GitIcon(isDraft ? .pullDraft : .pullOpen, size: size)
                .foregroundStyle(emphasized ? Color.white : isDraft ? Color.secondary : Color.diffAdd)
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
struct ReviewBadge: View {
    let decision: ReviewDecision?
    var emphasized = false

    var body: some View {
        if let (label, color) = style {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(emphasized ? Color.white : color)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(
                    emphasized ? Color.white.opacity(0.2) : color.opacity(0.15),
                    in: RoundedRectangle(cornerRadius: 3)
                )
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
struct ChecksBadge: View {
    let state: CheckState?
    var emphasized = false

    var body: some View {
        if let (symbol, color, meaning) = style {
            HStack(spacing: 2) {
                Image(systemName: symbol).font(.system(size: 8, weight: .bold))
                Text("Checks")
            }
            .foregroundStyle(emphasized ? Color.white : color)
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

/// Unresolved review threads that need attention; resolved pull requests stay quiet.
struct CommentsBadge: View {
    let count: Int?
    var emphasized = false

    var body: some View {
        if let count, count > 0 {
            let meaning = "\(count) unresolved \(count == 1 ? "comment" : "comments")"
            HStack(spacing: 2) {
                Image(systemName: "text.bubble").font(.system(size: 9))
                Text(String(count)).monospacedDigit()
            }
            .foregroundStyle(emphasized ? AnyShapeStyle(Color.white) : AnyShapeStyle(.secondary))
            .fixedSize()
            .help(meaning)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(meaning)
        }
    }
}

private struct PullRow: View {
    let pull: PullSummary
    var emphasized = false
    var renaming = false
    var renameDraft: Binding<String> = .constant("")
    var renameFocused: FocusState<Bool>.Binding?
    var onCommitRename: () -> Void = {}
    var onCancelRename: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                PullStateIcon(state: pull.state, isDraft: pull.isDraft, emphasized: emphasized, size: 12.5)
                    .frame(width: 14)
                if renaming, let renameFocused {
                    TextField("Pull request title", text: renameDraft)
                        .textFieldStyle(.plain)
                        .foregroundStyle(Color.primary)
                        .background {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color(nsColor: .textBackgroundColor))
                                .padding(.horizontal, -4)
                                .padding(.vertical, -1.5)
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 4)
                                .strokeBorder(Color.accentColor, lineWidth: 1)
                                .padding(.horizontal, -4)
                                .padding(.vertical, -1.5)
                        }
                        .focused(renameFocused)
                        .onSubmit(onCommitRename)
                        .onExitCommand(perform: onCancelRename)
                        .onAppear {
                            DispatchQueue.main.async { renameFocused.wrappedValue = true }
                        }
                        .onChange(of: renameFocused.wrappedValue) { wasFocused, isFocused in
                            if wasFocused && !isFocused { onCommitRename() }
                        }
                } else {
                    Text(pull.title)
                        .lineLimit(1)
                        .foregroundStyle(emphasized ? Color.white : Color.primary)
                    Spacer(minLength: 0)
                    ReviewBadge(decision: pull.reviewDecision, emphasized: emphasized)
                    ChecksBadge(state: pull.checkState, emphasized: emphasized)
                        .font(.system(size: 11))
                    CommentsBadge(count: pull.openThreadCount, emphasized: emphasized)
                        .font(.system(size: 11))
                }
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
            .foregroundStyle(emphasized ? AnyShapeStyle(Color.white.opacity(0.8)) : AnyShapeStyle(.secondary))
            .padding(.leading, 20)
        }
        // One element per pull request: an inbox of a hundred is then a hundred
        // stops for VoiceOver, not six hundred.
        .accessibilityElement(children: renaming ? .contain : .combine)
        .help("\(pull.ref.description) — \(pull.title)")
    }
}

/// A session pinned in Cursor, read from this Mac's checkout of it.
private struct SessionRow: View {
    let session: CursorSession
    var emphasized = false

    private var place: String {
        if session.isCloud { return "Runs in the cloud" }
        guard session.folder != nil else { return "No folder" }
        return [session.project, session.branch].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: session.isCloud ? "cloud" : "display")
                    .symbolVariant(.none)
                    .symbolRenderingMode(.monochrome)
                    .font(.system(size: 11, weight: .light))
                    .foregroundStyle(emphasized ? AnyShapeStyle(Color.white.opacity(0.85)) : AnyShapeStyle(.secondary))
                    .frame(width: 14)
                    .accessibilityHidden(true)
                Text(session.name)
                    .lineLimit(1)
                    .foregroundStyle(emphasized ? Color.white : Color.primary)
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
            .foregroundStyle(emphasized ? AnyShapeStyle(Color.white.opacity(0.8)) : AnyShapeStyle(.secondary))
            .padding(.leading, 20)
        }
        .accessibilityElement(children: .combine)
        .help(session.folder.map { "\(session.name) — \($0)" } ?? session.name)
    }
}

private struct SidebarRowTransition: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .opacity(phase.isIdentity ? 1 : 0)
            .scaleEffect(phase.isIdentity ? 1 : 0.97, anchor: .top)
            .offset(y: phase == .willAppear ? -4 : 0)
    }
}

/// A pinned row being dragged: the order when it started, the order it would be dropped in, and how far the
/// pointer has moved.
private struct PinDrag: Equatable {
    var id: String
    var start: [String]
    var order: [String]
    var translation: CGFloat
}

/// Non-observable storage for pinned row heights, read only during active pin drag reordering.
@MainActor
private final class PinHeightStore {
    var heights: [String: CGFloat] = [:]
}

private struct SidebarRowKey: Hashable {
    var section: String
    var ref: PullRef
}

private struct SidebarRowContainer: View {
    let item: SidebarItem
    let rowKey: SidebarRowKey
    let selected: Bool
    let emphasized: Bool
    let dragging: Bool
    let suppressHover: Bool
    let renaming: Bool
    let renameDraft: Binding<String>
    let renameFocused: FocusState<Bool>.Binding
    let menuRegistry: NativeContextMenuRegistry
    let onCommitRename: () -> Void
    let onCancelRename: () -> Void
    let onSelect: () -> Void
    let menuItems: @MainActor () -> [NativeMenuItem]

    @State private var hovered = false

    var body: some View {
        let showHover = hovered && !selected && !dragging && !suppressHover
        Group {
            switch item {
            case .pull(let pull):
                PullRow(
                    pull: pull,
                    emphasized: emphasized,
                    renaming: renaming,
                    renameDraft: renameDraft,
                    renameFocused: renameFocused,
                    onCommitRename: onCommitRename,
                    onCancelRename: onCancelRename)
            case .session(let session):
                SessionRow(session: session, emphasized: emphasized)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if dragging {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
            } else if emphasized {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor)
            } else if selected {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: .unemphasizedSelectedContentBackgroundColor))
            } else if showHover {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture {
            guard !renaming else { return }
            onSelect()
        }
        .onHover { hovered = $0 }
        .scopedNativeContextMenu(in: menuRegistry, id: rowKey, menuItems)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onSelect() }
    }
}

private struct SidebarSectionHeader<MenuContent: View>: View {
    let title: String
    let alone: Bool
    let isTop: Bool
    let refreshing: Bool
    let refreshAsked: Bool
    let onToggleAlone: () -> Void
    @ViewBuilder let menuContent: () -> MenuContent

    @State private var hovered = false

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            if isTop {
                SyncSpinner(
                    active: refreshing, delay: .milliseconds(300),
                    immediate: refreshAsked, size: .mini, keepsSpace: false
                )
                .help("Refreshing")
            }
            Spacer()
            Button(alone ? "Show All" : "Show Only", action: onToggleAlone)
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
                .opacity(alone || hovered ? 1 : 0)
                .help(alone ? "Show every section" : "Show only this section, with all it has")
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 2)
        .contentShape(Rectangle())
        .contextMenu { menuContent() }
        .onHover { hovered = $0 }
    }
}

private struct TriageSidebarRow: View {
    let selected: Bool
    let emphasized: Bool
    let onSelect: () -> Void

    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: selected ? "tray.fill" : "tray")
                .font(.system(size: 13.5, weight: .regular))
                .foregroundStyle(emphasized ? Color.white : Color.secondary)
                .frame(width: 16, alignment: .center)
            Text("Triage")
                .font(.system(size: 13, weight: selected ? .medium : .regular))
                .foregroundStyle(emphasized ? Color.white : Color.primary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if emphasized {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor)
            } else if selected {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: .unemphasizedSelectedContentBackgroundColor))
            } else if hovered {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture(perform: onSelect)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onSelect() }
    }
}

private enum SidebarItem: Identifiable {
    case pull(PullSummary)
    case session(CursorSession)

    init(_ saved: SavedItem) {
        switch saved {
        case .pull(let pull): self = .pull(pull)
        case .session(let session): self = .session(session)
        }
    }

    var id: PullRef {
        switch self {
        case .pull(let pull): pull.ref
        case .session(let session): .session(session.id)
        }
    }

    var savedID: String {
        switch self {
        case .pull(let pull): pull.id
        case .session(let session): session.savedID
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
/// Additional rows revealed each time "Show More" is pressed.
private let sectionPageSize = 20

/// Pinned and recently opened pull requests, the viewer's own sections, and the inbox:
/// those waiting on the viewer, written by them, or reviewed by them. In the order the
/// viewer arranged them.
struct Sidebar: View {
    @Bindable var app: AppModel
    @State private var visibleLimits: [String: Int] = [:]
    #if DEBUG
    @State private var hoveringReload = false
    #endif
    @State private var pinDrag: PinDrag?
    @State private var pinHeights = PinHeightStore()
    @State private var contextMenuRegistry = NativeContextMenuRegistry()
    @State private var renamingRow: SidebarRowKey?
    @State private var renamingPull: PullSummary?
    @State private var renameDraft = ""
    @FocusState private var sidebarFocused: Bool
    @FocusState private var renameFieldFocused: Bool
    @Environment(\.openSettings) private var openSettings
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let pinnedSpace = "sidebar-pinned"
    private static let rowSpacing: CGFloat = 2
    private static let reorderAnimation = Animation.snappy(duration: 0.2)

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
                    id: "pinned", title: "Pinned", items: app.saved.pinned.map(SidebarItem.init), hideEmpty: true),
                SidebarSection(
                    id: "recents", title: "Recents", items: app.saved.shownRecents.map(SidebarItem.init),
                    hideEmpty: true),
                SidebarSection(
                    id: AppModel.cursorSectionID, title: "In Development",
                    items: app.inDevelopmentSessions?.map(SidebarItem.session), hideEmpty: true),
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

    private func openSidebarSettings() {
        app.settingsTab = .sidebar
        app.editingSectionID = nil
        openSettings()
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
        if (InboxSectionID(rawValue: section.id) != nil || section.custom) && !section.needsSetup {
            Divider()
            Button("Refresh") { app.refreshInbox([section.id], asked: true) }
        }
        let up = moveSection(app.sectionIDs, section.id, by: -1, shown: listed)
        let down = moveSection(app.sectionIDs, section.id, by: 1, shown: listed)
        Divider()
        if let up { Button("Move Up") { app.setSectionOrder(up) } }
        if let down { Button("Move Down") { app.setSectionOrder(down) } }
        Button("Hide Section") { app.setSectionHidden(section.id, true) }
        Divider()
        Button("Settings") { openSidebarSettings() }
    }

    private func beginRename(_ pull: PullSummary, row key: SidebarRowKey) {
        renamingPull = pull
        renameDraft = pull.title
        renamingRow = key
    }

    private func commitRename() {
        guard let pull = renamingPull else {
            renamingRow = nil
            return
        }
        let next = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        renamingRow = nil
        renamingPull = nil
        guard !next.isEmpty, next != pull.title else { return }
        Task { await app.rename(pull, to: next) }
    }

    private func cancelRename() {
        renamingRow = nil
        renamingPull = nil
    }

    private func sidebarRow(_ item: SidebarItem, in section: String, dragging: Bool = false) -> some View {
        let key = SidebarRowKey(section: section, ref: item.id)
        let isRenaming = renamingRow == key
        let selected = !app.showingTriage && app.pull?.ref == item.id
        let emphasized = selected && sidebarFocused && activeState != .inactive && !dragging
        return SidebarRowContainer(
            item: item,
            rowKey: key,
            selected: selected,
            emphasized: emphasized,
            dragging: dragging,
            suppressHover: pinDrag != nil,
            renaming: isRenaming,
            renameDraft: $renameDraft,
            renameFocused: $renameFieldFocused,
            menuRegistry: contextMenuRegistry,
            onCommitRename: commitRename,
            onCancelRename: cancelRename,
            onSelect: {
                sidebarFocused = true
                app.open(item.id)
            },
            menuItems: { rowMenuItems(item, row: key) }
        )
    }

    private func rowMenuItems(_ item: SidebarItem, row key: SidebarRowKey) -> [NativeMenuItem] {
        var items: [NativeMenuItem] = []
        switch item {
        case .pull(let pull):
            let pinned = app.saved.isPinned(pull.id)
            items.append(
                .action(title: pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin") {
                    app.togglePin(pull)
                }
            )
            if let folder = app.session(for: pull)?.folder {
                items.append(
                    .action(title: "Show in Finder", systemImage: "folder") {
                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder)
                    }
                )
            }
            let changes = pull.stateChanges
            let canRename = pull.viewerCanUpdate == true
            if canRename || changes.draft != nil || changes.closed != nil {
                items.append(.separator)
                if canRename {
                    items.append(
                        .action(title: "Rename Pull Request", systemImage: "pencil") {
                            beginRename(pull, row: key)
                        }
                    )
                }
                if let draft = changes.draft {
                    items.append(
                        .action(
                            title: draft ? "Convert to Draft" : "Mark Ready for Review",
                            systemImage: draft ? "doc.text" : "checkmark.circle"
                        ) {
                            app.setDraft(pull, draft)
                        }
                    )
                }
                if let closed = changes.closed {
                    items.append(
                        .action(
                            title: closed ? "Close Pull Request" : "Reopen Pull Request",
                            systemImage: closed ? "xmark.circle" : "arrow.uturn.backward.circle"
                        ) {
                            app.setClosed(pull, closed)
                        }
                    )
                }
            }
        case .session(let session):
            let pinned = app.saved.isSessionPinned(session.id)
            items.append(
                .action(title: pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin") {
                    app.togglePin(session)
                }
            )
            if let folder = session.folder {
                items.append(.separator)
                items.append(
                    .action(title: "Show in Finder", systemImage: "folder") {
                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder)
                    }
                )
            }
        }
        return items
    }

    private func pinTop(of id: String, in order: [String]) -> CGFloat {
        order.prefix { $0 != id }.reduce(0) { $0 + (pinHeights.heights[$1] ?? 0) + Self.rowSpacing }
    }

    /// How far the dragged pin sits from its place in the order so far, keeping it under the pointer and within
    /// the pinned section.
    private func pinOffset(of drag: PinDrag) -> CGFloat {
        let count = drag.start.count
        let total =
            drag.start.reduce(0) { $0 + (pinHeights.heights[$1] ?? 0) }
            + CGFloat(max(0, count - 1)) * Self.rowSpacing
        let height = pinHeights.heights[drag.id] ?? 0
        let wanted = pinTop(of: drag.id, in: drag.start) + drag.translation
        let clamped = min(max(wanted, 0), max(0, total - height))
        return clamped - pinTop(of: drag.id, in: drag.order)
    }

    private func pinDragGesture(_ id: String, ids: [String]) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.pinnedSpace))
            .onChanged { value in
                guard renamingRow == nil, ids.count > 1 else { return }
                var current = pinDrag ?? PinDrag(id: id, start: ids, order: ids, translation: 0)
                current.translation = value.translation.height
                let height = pinHeights.heights[id] ?? 0
                let center = pinTop(of: id, in: current.start) + current.translation + height / 2
                let stepHeights = pinHeights.heights.mapValues { Double($0 + Self.rowSpacing) }
                let order = dragOrder(current.start, moving: id, center: center, heights: stepHeights)
                if order == current.order {
                    pinDrag = current
                } else {
                    current.order = order
                    withAnimation(reduceMotion ? nil : Self.reorderAnimation) { pinDrag = current }
                }
            }
            .onEnded { _ in
                guard let current = pinDrag else { return }
                if current.order != current.start { app.reorderPins(current.order) }
                withAnimation(reduceMotion ? nil : Self.reorderAnimation) { pinDrag = nil }
            }
    }

    /// Pinned rows laid out in one coordinate space so a dragged pin can float over the others as they slide aside.
    private func pinnedRows(_ items: [SidebarItem]) -> some View {
        let byID = Dictionary(items.map { ($0.savedID, $0) }, uniquingKeysWith: { $1 })
        let ids = items.map(\.savedID)
        let order: [String] =
            if let drag = pinDrag {
                drag.order.filter { byID[$0] != nil } + ids.filter { !drag.order.contains($0) }
            } else {
                ids
            }
        return VStack(alignment: .leading, spacing: Self.rowSpacing) {
            ForEach(order, id: \.self) { id in
                if let item = byID[id] {
                    let dragging = pinDrag?.id == id
                    sidebarRow(item, in: "pinned", dragging: dragging)
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.size.height
                        } action: { height in
                            pinHeights.heights[id] = height
                        }
                        .offset(y: pinDrag.map { dragging ? pinOffset(of: $0) : 0 } ?? 0)
                        .zIndex(dragging ? 1 : 0)
                        .gesture(pinDragGesture(id, ids: ids))
                        .transition(SidebarRowTransition())
                }
            }
        }
        .coordinateSpace(name: Self.pinnedSpace)
    }

    private func shows(_ section: SidebarSection) -> Bool {
        if section.id == app.sidebarSection { return true }
        let empty = section.hideEmpty && section.items?.isEmpty == true
        // While filtering, sections with no matches only add noise.
        let unmatched = !filter.isEmpty && (filtered(section.items ?? []).isEmpty || section.needsSetup)
        return !(empty || unmatched)
    }

    private func displayedItems(of section: SidebarSection) -> (items: [SidebarItem], limited: Bool, total: Int) {
        let alone = section.id == app.sidebarSection
        let items = filtered(section.items ?? [])
        // Filtering already narrows the list, so every match shows.
        let limited = !alone && filter.isEmpty && items.count > sectionRows
        let limit = visibleLimits[section.id] ?? sectionRows
        let shown = limited && limit < items.count ? Array(items.prefix(limit)) : items
        return (shown, limited, items.count)
    }

    private func sectionView(
        _ section: SidebarSection, alone: Bool, listed: Set<String>, isTop: Bool
    ) -> some View {
        let (shownItems, limited, total) = displayedItems(of: section)
        let remaining = max(0, total - shownItems.count)
        let isExpanded = shownItems.count > sectionRows
        return LazyVStack(alignment: .leading, spacing: Self.rowSpacing) {
            SidebarSectionHeader(
                title: section.title,
                alone: alone,
                isTop: isTop,
                refreshing: app.inboxLoading || app.savedLoading,
                refreshAsked: app.sidebarRefreshAsked,
                onToggleAlone: { app.setSidebarSection(alone ? nil : section.id) },
                menuContent: { headerMenu(section, alone: alone, listed: listed) }
            )

            if section.id == "pinned", filter.isEmpty {
                pinnedRows(shownItems)
            } else {
                ForEach(shownItems) { item in
                    sidebarRow(item, in: section.id)
                        .transition(SidebarRowTransition())
                }
            }

            if limited {
                HStack(spacing: 10) {
                    if remaining > 0 {
                        let nextBatch = min(sectionPageSize, remaining)
                        Button("Show \(remaining) More") {
                            withAnimation(reduceMotion ? nil : AppModel.sidebarAnimation) {
                                visibleLimits[section.id] = shownItems.count + nextBatch
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    if isExpanded {
                        Button("Show Fewer") {
                            withAnimation(reduceMotion ? nil : AppModel.sidebarAnimation) {
                                visibleLimits[section.id] = nil
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.top, 4)
            }
            if section.needsSetup {
                Button("Choose what counts in Settings…") { editSection(section.id) }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
            } else if let error = section.error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
            } else if total == 0 {
                Text(section.items == nil ? "Loading…" : "Nothing here")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
            }
        }
    }

    private func moveSelection(by delta: Int, in shownSections: [SidebarSection]) -> KeyPress.Result {
        let refs = shownSections.filter(shows).flatMap { displayedItems(of: $0).items.map(\.id) }
        guard !refs.isEmpty else { return .ignored }
        if let current = app.pull?.ref, let index = refs.firstIndex(of: current) {
            let next = min(max(index + delta, 0), refs.count - 1)
            if next != index { app.open(refs[next]) }
        } else {
            app.open(delta > 0 ? refs.first : refs.last)
        }
        return .handled
    }

    #if DEBUG
    @ViewBuilder
    private var reloadChangesToolbarItem: some View {
        switch DevReload.shared.buildStatus {
        case .idle:
            EmptyView()
        case .building:
            Button {} label: {
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Building Changes")
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                }
                .padding(.horizontal, 4)
            }
            .disabled(true)
            .help("Building updated debug app…")
        case .ready:
            Button {
                DevReload.shared.reloadNow(app: app)
            } label: {
                Text("Reload Changes")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule()
                            .fill(Color.blue.opacity(hoveringReload ? 0.85 : 1.0))
                    )
            }
            .buttonStyle(.plain)
            .onHover { hoveringReload = $0 }
            .help("Relaunch with the new debug build (⌘⇧R)")
        }
    }
    #endif

    private var triageRow: some View {
        let selected = app.showingTriage
        let emphasized = selected && sidebarFocused && activeState != .inactive
        return TriageSidebarRow(selected: selected, emphasized: emphasized) {
            sidebarFocused = true
            app.openTriage()
        }
    }

    var body: some View {
        let all = sections
        let shownSections = all.first { $0.id == app.sidebarSection }.map { [$0] } ?? all
        // Sections left out while empty are not a step when moving another past them.
        let listed = Set(all.filter { !($0.hideEmpty && $0.items?.isEmpty == true) }.map(\.id))
        let top = shownSections.first(where: shows)?.id
        // ScrollView rather than List: on macOS, List ignores SwiftUI row animations and jumps rows in and out.
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                triageRow
                ForEach(shownSections) { section in
                    if shows(section) {
                        sectionView(
                            section, alone: section.id == app.sidebarSection, listed: listed, isTop: section.id == top
                        )
                        .transition(.opacity)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.horizontal, 10)
            .padding(.top, 4)
            .padding(.bottom, 10)
            .nativeContextMenuScope(contextMenuRegistry)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Settings") { openSidebarSettings() }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($sidebarFocused)
        .onKeyPress(.upArrow) { moveSelection(by: -1, in: shownSections) }
        .onKeyPress(.downArrow) { moveSelection(by: 1, in: shownSections) }
        .onChange(of: filter) { if !filter.isEmpty { pinDrag = nil } }
        .onChange(of: activeState) { if activeState == .inactive { pinDrag = nil } }
        #if DEBUG
        .toolbar {
            if DevReload.shared.buildStatus != .idle {
                if #available(macOS 26, *), DevReload.shared.buildStatus == .ready {
                    ToolbarItem {
                        reloadChangesToolbarItem
                    }
                    .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem {
                        reloadChangesToolbarItem
                    }
                }
            }
        }
        #endif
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
