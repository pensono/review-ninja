import AppKit
import ReviewCore
import SwiftUI

/// Configurable multi-repo dashboard for scanning open pull requests and pinning ones to follow.
struct TriageView: View {
    let app: AppModel

    @State private var editingListID: String?
    @State private var expandedLimits: [String: Int] = [:]
    @State private var suggestedRepos: [String] = []
    @State private var selectedOnboardingRepos: [String] = []
    @State private var tabTransition = PullTabTransition()
    @State private var detailWidth: CGFloat = 0
    @State private var tabBarWidth: CGFloat = 0

    /// Repos offered for one-click setup: known active repos first, then GitHub's recent repos.
    private var quickRepos: [String] {
        var seen = Set<String>()
        var out: [String] = []
        for repo in app.knownRepos + suggestedRepos where !isOrgScope(repo) {
            let key = repo.lowercased()
            if seen.insert(key).inserted { out.append(repo) }
        }
        return Array(out.prefix(12))
    }

    private var compactTabs: Bool {
        guard detailWidth > 0, app.triageLists.count > 1 else { return false }
        let width = tabBarWidth > 0 ? tabBarWidth : CGFloat(app.triageLists.count) * 104
        return width > detailWidth - 280
    }

    private func list(for id: String) -> TriageList? {
        app.triageLists.first { $0.id == id }
    }

    var body: some View {
        Group {
            if app.triageLists.isEmpty {
                ScrollView {
                    emptyOnboarding
                        .frame(maxWidth: 660, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.horizontal, 28)
                        .padding(.top, 52)
                        .padding(.bottom, 32)
                }
            } else if let activeID = app.activeTriageListID {
                let tabIDs = app.triageLists.map(\.id)
                LiquidTabPager(
                    tabs: tabIDs,
                    selection: activeID,
                    enabled: tabIDs.count > 1,
                    transition: tabTransition,
                    onSelect: { app.selectTriageList($0) }
                ) { id in
                    if let list = list(for: id) {
                        let isEditing = editingListID == list.id
                        let section = app.triageResults[list.id]
                        let error = app.triageErrors[list.id]
                        let titleMatchedPulls = list.filterPulls(section?.pulls ?? [])
                        let visiblePulls =
                            app.triageHidePinned
                            ? titleMatchedPulls.filter { !app.saved.isPinned($0.id) }
                            : titleMatchedPulls
                        let isCanvasEmpty =
                            !isEditing
                            && (!list.isConfigured || (error == nil && section != nil && visiblePulls.isEmpty))

                        GeometryReader { geo in
                            ScrollView {
                                Group {
                                    if isCanvasEmpty {
                                        TriageEmptyState(
                                            list: list,
                                            hiddenPinnedCount: list.isConfigured
                                                ? max(0, titleMatchedPulls.count - visiblePulls.count)
                                                : 0,
                                            isEditing: false,
                                            onConfigure: {
                                                withAnimation(.snappy(duration: 0.2)) {
                                                    editingListID = list.id
                                                }
                                            }
                                        )
                                        .padding(.bottom, 36)
                                        .frame(
                                            maxWidth: .infinity,
                                            minHeight: max(260, geo.size.height - 44),
                                            alignment: .center
                                        )
                                    } else {
                                        TriageListCard(
                                            app: app,
                                            list: list,
                                            isEditing: isEditing,
                                            visibleLimit: expandedLimits[list.id] ?? 25,
                                            onToggleEdit: {
                                                withAnimation(.snappy(duration: 0.2)) {
                                                    editingListID = editingListID == list.id ? nil : list.id
                                                }
                                            },
                                            onShowMore: {
                                                expandedLimits[list.id] = (expandedLimits[list.id] ?? 25) + 25
                                            }
                                        )
                                        .frame(maxWidth: 980, alignment: .leading)
                                        .frame(maxWidth: .infinity, alignment: .center)
                                    }
                                }
                                .padding(.horizontal, 28)
                                .padding(.vertical, 22)
                            }
                        }
                    }
                }
            }
        }
        .measureWidth { detailWidth = $0 }
        .background(Color(nsColor: Theme.background))
        .navigationTitle("Triage")
        .navigationSubtitle("")
        .toolbar { triageToolbar }
        .onChange(of: app.triageLists.map(\.tabTitle).sorted()) { _, _ in
            tabBarWidth = 0
        }
        .task {
            if suggestedRepos.isEmpty {
                suggestedRepos = await app.suggestions(.repos, for: "", listedRepos: [])
            }
        }
    }

    @ToolbarContentBuilder private var triageToolbar: some ToolbarContent {
        NavigationHistoryToolbarItems(app: app)
        if !app.triageLists.isEmpty, let activeID = app.activeTriageListID {
            let tabIDs = app.triageLists.map(\.id)
            if compactTabs {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Picker(
                            "List",
                            selection: Binding(
                                get: { activeID },
                                set: { app.selectTriageList($0) }
                            )
                        ) {
                            ForEach(app.triageLists) { list in
                                Text(list.displayName).tag(list.id)
                            }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Text(list(for: activeID)?.tabTitle ?? "Lists")
                    }
                    .help("Switch triage list")
                }
            } else {
                let tabsView = LiquidTabBar(
                    tabs: tabIDs,
                    selection: activeID,
                    disabled: false,
                    transition: tabTransition,
                    title: { id in list(for: id)?.tabTitle ?? "" },
                    tooltip: { id in
                        let name = list(for: id)?.displayName ?? ""
                        return tabIDs.count > 1 ? "\(name) — ⌘-drag to reorder" : name
                    },
                    onSelect: { app.selectTriageList($0) },
                    onReorder: { app.setTriageListOrder($0) }
                )
                .measureWidth { tabBarWidth = $0 }

                if #available(macOS 26, *) {
                    ToolbarItem(placement: .principal) { tabsView }
                        .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .principal) { tabsView }
                }
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    let list = app.addTriageList(TriageList())
                    withAnimation(.snappy(duration: 0.2)) {
                        editingListID = list.id
                    }
                } label: {
                    Label("New List", systemImage: "plus")
                }
                .help("New List")
            }

            if let activeIndex = app.triageLists.firstIndex(where: { $0.id == activeID }) {
                let activeList = app.triageLists[activeIndex]
                let isEditingActive = editingListID == activeList.id
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button(
                            isEditingActive ? "Done Configuring" : "Configure…",
                            systemImage: "slider.horizontal.3"
                        ) {
                            withAnimation(.snappy(duration: 0.2)) {
                                editingListID = isEditingActive ? nil : activeList.id
                            }
                        }
                        if activeList.isConfigured {
                            Button("Refresh", systemImage: "arrow.clockwise") {
                                app.refreshTriage([activeList.id], asked: true)
                            }
                        }
                        Divider()
                        if activeIndex > 0 {
                            Button("Move Left", systemImage: "arrow.left") {
                                app.moveTriageList(activeList.id, by: -1)
                            }
                        }
                        if activeIndex < app.triageLists.count - 1 {
                            Button("Move Right", systemImage: "arrow.right") {
                                app.moveTriageList(activeList.id, by: 1)
                            }
                        }
                        Button("Duplicate", systemImage: "plus.square.on.square") {
                            var copy = activeList
                            copy.id = "triage-\(UUID().uuidString)"
                            copy.name = "\(activeList.displayName) Copy"
                            _ = app.addTriageList(copy)
                        }
                        Divider()
                        Button("Delete List", systemImage: "trash", role: .destructive) {
                            app.removeTriageList(activeList.id)
                        }
                    } label: {
                        Label("List Options", systemImage: "ellipsis")
                    }
                    .menuIndicator(.hidden)
                    .help("List options")
                }
            }
        }
    }

    private func toggleOnboardingRepo(_ repo: String) {
        if let idx = selectedOnboardingRepos.firstIndex(of: repo) {
            selectedOnboardingRepos.remove(at: idx)
        } else {
            selectedOnboardingRepos.append(repo)
        }
    }

    private var emptyOnboarding: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "tray.full")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 40, height: 40)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Stay on top of your repositories")
                        .font(.system(size: 16, weight: .semibold))
                    Text(
                        "Combine open pull requests from the repos you follow into lightweight lists. Scan periodically and pin anything you want to keep in your sidebar."
                    )
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(2)
                }
            }

            if !quickRepos.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("PICK REPOSITORIES TO WATCH TOGETHER")
                        .font(.system(size: 10.5, weight: .semibold))
                        .tracking(0.4)
                        .foregroundStyle(.tertiary)

                    FlowRow(spacing: 7) {
                        ForEach(quickRepos, id: \.self) { repo in
                            let selected = selectedOnboardingRepos.contains(repo)
                            Button {
                                withAnimation(.snappy(duration: 0.14)) {
                                    toggleOnboardingRepo(repo)
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: selected ? "checkmark" : "plus")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.75))
                                    RepoLabel(repo: repo, accented: selected)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5.5)
                                .background(
                                    selected ? Color.accentColor.opacity(0.13) : Color(nsColor: Theme.background),
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                )
                                .overlay {
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(
                                            selected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.09)
                                        )
                                }
                            }
                            .buttonStyle(.plain)
                            .handCursor()
                        }
                    }

                    if !selectedOnboardingRepos.isEmpty {
                        HStack(spacing: 10) {
                            Button {
                                let picked = selectedOnboardingRepos
                                selectedOnboardingRepos = []
                                _ = app.addTriageList(.forRepos(picked))
                            } label: {
                                Text(
                                    "Watch \(selectedOnboardingRepos.count) \(selectedOnboardingRepos.count == 1 ? "Repository" : "Repositories")"
                                )
                                .font(.system(size: 12.5, weight: .medium))
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.regular)

                            Button("Clear") {
                                withAnimation(.snappy(duration: 0.14)) { selectedOnboardingRepos = [] }
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .handCursor()
                        }
                        .padding(.top, 2)
                    }
                }
            }

            Divider().opacity(0.6)

            VStack(alignment: .leading, spacing: 9) {
                Text("OR START WITH A PRESET")
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.4)
                    .foregroundStyle(.tertiary)

                HStack(spacing: 8) {
                    if !quickRepos.isEmpty {
                        Button {
                            let seed = Array(quickRepos.prefix(3))
                            _ = app.addTriageList(TriageList(name: "Active repos", repos: seed))
                        } label: {
                            Label("Recent Repos", systemImage: "sparkles")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                    }

                    Button {
                        _ = app.addTriageList(.reviewRequested())
                    } label: {
                        Label("Needs Your Review", systemImage: "text.bubble")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(.bordered)

                    Button {
                        let list = app.addTriageList(TriageList())
                        withAnimation(.snappy(duration: 0.2)) {
                            editingListID = list.id
                        }
                    } label: {
                        Label("Custom List…", systemImage: "slider.horizontal.3")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.panel.opacity(0.75), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08))
        }
    }
}

private enum RepoPrefixStyle {
    case none
    case repoOnly
    case ownerAndRepo
}

private struct TriageEmptyState: View {
    let list: TriageList
    let hiddenPinnedCount: Int
    let isEditing: Bool
    let onConfigure: () -> Void

    private var iconName: String {
        if !list.isConfigured { return "slider.horizontal.3" }
        if hiddenPinnedCount > 0 { return "pin.slash" }
        return "tray"
    }

    private var title: String {
        if !list.isConfigured { return "No Filters Configured" }
        if hiddenPinnedCount > 0 { return "All Matching Pull Requests Are Pinned" }
        return "No Matching Pull Requests"
    }

    private var subtitle: String {
        if !list.isConfigured {
            return "Add repositories, an author filter, or a GitHub query to populate this list."
        }
        if hiddenPinnedCount > 0 {
            let noun = hiddenPinnedCount == 1 ? "pull request is" : "pull requests are"
            return "\(hiddenPinnedCount) matching \(noun) hidden because pinned pull requests are hidden in Settings."
        }
        if isEditing {
            return "Adjust the filters above to broaden this list."
        }
        return "No open pull requests match this list’s current filters."
    }

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: iconName)
                .font(.system(size: isEditing ? 26 : 36, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.tertiary)
                .padding(.bottom, 2)

            VStack(spacing: 4) {
                Text(title)
                    .font(.system(size: isEditing ? 13.5 : 16, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
            }

            if !isEditing {
                Button(action: onConfigure) {
                    Label("Configure", systemImage: "slider.horizontal.3")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .padding(.top, 6)
                .handCursor()
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct TriageListCard: View {
    let app: AppModel
    let list: TriageList
    let isEditing: Bool
    let visibleLimit: Int
    let onToggleEdit: () -> Void
    let onShowMore: () -> Void

    @State private var hoveringShowMore = false
    @State private var contextMenuRegistry = NativeContextMenuRegistry()

    private var section: InboxSection? { app.triageResults[list.id] }
    private var error: String? { app.triageErrors[list.id] }
    private var titleMatchedPulls: [PullSummary] {
        list.filterPulls(section?.pulls ?? [])
    }
    private var allPulls: [PullSummary] {
        let pulls = titleMatchedPulls
        return app.triageHidePinned ? pulls.filter { !app.saved.isPinned($0.id) } : pulls
    }
    private var hiddenPinnedCount: Int {
        max(0, titleMatchedPulls.count - allPulls.count)
    }

    private var repoPrefixStyle: RepoPrefixStyle {
        let singleConcreteRepo = list.reposMode == .include && list.repos.count == 1 && !isOrgScope(list.repos[0])
        if singleConcreteRepo { return .none }
        let owners = Set(allPulls.map(\.ref.owner))
        if owners.count > 1 { return .ownerAndRepo }
        let repos = Set(allPulls.map(\.ref.repo))
        if repos.count <= 1 && list.reposMode == .include && list.repos.allSatisfy({ !isOrgScope($0) })
            && list.repos.count <= 1
        {
            return .none
        }
        return .repoOnly
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isEditing {
                TriageListEditor(app: app, list: list, showNameField: true, bordered: false, onDone: onToggleEdit)
                Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.panel.opacity(0.7), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.085))
        }
    }

    @ViewBuilder private var content: some View {
        if !list.isConfigured {
            TriageEmptyState(
                list: list,
                hiddenPinnedCount: 0,
                isEditing: isEditing,
                onConfigure: onToggleEdit
            )
            .padding(.horizontal, 20)
            .padding(.vertical, 32)
        } else if let error {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.warning)
                Text(error)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Retry") { app.refreshTriage([list.id], asked: true) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 15)
        } else if section == nil {
            HStack(spacing: 8) {
                SyncSpinner(active: true, immediate: true, size: .mini)
                Text("Loading pull requests…")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 18)
        } else if allPulls.isEmpty {
            TriageEmptyState(
                list: list,
                hiddenPinnedCount: hiddenPinnedCount,
                isEditing: isEditing,
                onConfigure: onToggleEdit
            )
            .padding(.horizontal, 20)
            .padding(.vertical, 32)
        } else {
            let shown = Array(allPulls.prefix(visibleLimit))
            let remaining = max(0, allPulls.count - shown.count)
            VStack(spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { idx, pull in
                    if idx > 0 {
                        Rectangle()
                            .fill(Color.primary.opacity(0.06))
                            .frame(height: 1)
                            .padding(.leading, 44)
                    }
                    TriagePullRow(
                        app: app,
                        pull: pull,
                        rowKey: "\(list.id):\(pull.id)",
                        sort: list.sort,
                        prefixStyle: repoPrefixStyle,
                        rowStyle: app.triageRowStyle,
                        menuRegistry: contextMenuRegistry
                    )
                }
                if remaining > 0 {
                    Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 1)
                    Button(action: onShowMore) {
                        HStack(spacing: 5) {
                            Text("Show \(remaining) more")
                                .font(.system(size: 12, weight: .medium))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .foregroundStyle(hoveringShowMore ? .primary : .secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(hoveringShowMore ? Color.primary.opacity(0.03) : Color.clear)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hoveringShowMore = $0 }
                    .handCursor()
                }
            }
            .nativeContextMenuScope(contextMenuRegistry)
        }
    }
}

private struct TriagePullRow: View {
    let app: AppModel
    let pull: PullSummary
    let rowKey: String
    let sort: TriageSort
    let prefixStyle: RepoPrefixStyle
    let rowStyle: TriageRowStyle
    let menuRegistry: NativeContextMenuRegistry

    @State private var hovered = false
    @State private var pinHovered = false

    private var pinned: Bool { app.saved.isPinned(pull.id) }
    private var timestamp: Date { sort == .created ? pull.createdAt : pull.updatedAt }
    private var hasBadges: Bool {
        pull.reviewDecision != nil || pull.checkState != nil || (pull.openThreadCount ?? 0) > 0
    }

    private var pinButton: some View {
        Button {
            app.togglePin(pull)
        } label: {
            Image(systemName: pinned ? "pin.fill" : "pin")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(
                    pinned
                        ? Color.accentColor
                        : (pinHovered ? Color.primary : Color.secondary.opacity(0.75))
                )
                .frame(width: 24, height: 24)
                .background(
                    pinHovered
                        ? (pinned ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.07))
                        : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(pinned || hovered || pinHovered ? 1 : 0)
        .onHover { pinHovered = $0 }
        .help(pinned ? "Unpin from sidebar" : "Pin to sidebar")
        .handCursor()
    }

    private var draftBadge: some View {
        Text("Draft")
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .overlay {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.14))
            }
            .fixedSize()
    }

    @ViewBuilder
    private var comfortableRow: some View {
        HStack(alignment: .top, spacing: 10) {
            pinButton
                .padding(.top, -3)

            VStack(alignment: .leading, spacing: 3.5) {
                HStack(spacing: 6) {
                    PullStateIcon(state: pull.state, isDraft: pull.isDraft, size: 13)
                    Text(pull.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if pull.isDraft {
                        draftBadge
                    }
                }

                HStack(spacing: 5) {
                    switch prefixStyle {
                    case .none:
                        Text("#\(String(pull.ref.number))")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    case .repoOnly:
                        Text(pull.ref.repo)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text("#\(String(pull.ref.number))")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    case .ownerAndRepo:
                        Text("\(pull.ref.owner)/\(pull.ref.repo)")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text("#\(String(pull.ref.number))")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }

                    if let author = pull.author {
                        Text("·").foregroundStyle(.quaternary)
                        Avatar(actor: author, size: 13)
                        Text(author.login)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    if let labels = pull.labels, !labels.isEmpty {
                        HStack(spacing: 4) {
                            ForEach(labels.prefix(4), id: \.name) { label in
                                LabelPill(name: label.name, colorHex: label.color)
                            }
                            if labels.count > 4 {
                                Text("+\(labels.count - 4)")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .padding(.leading, 3)
                    }
                }
                .font(.system(size: 11.5))
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 4) {
                Ago(timestamp, phrase: true)
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                if hasBadges {
                    HStack(spacing: 8) {
                        ReviewBadge(decision: pull.reviewDecision)
                        ChecksBadge(state: pull.checkState)
                            .font(.system(size: 11))
                        CommentsBadge(count: pull.openThreadCount)
                            .font(.system(size: 11))
                    }
                }
            }
            .fixedSize()
        }
        .padding(.leading, 10)
        .padding(.trailing, 18)
        .padding(.vertical, 9)
    }

    @ViewBuilder
    private var compactRow: some View {
        HStack(spacing: 8) {
            pinButton

            PullStateIcon(state: pull.state, isDraft: pull.isDraft, size: 12.5)
                .frame(width: 15, alignment: .center)

            Text("#\(String(pull.ref.number))")
                .font(.system(size: 11, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
                .frame(minWidth: 40, alignment: .leading)

            HStack(spacing: 6) {
                Text(pull.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if pull.isDraft {
                    draftBadge
                }
                if let labels = pull.labels, !labels.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(labels.prefix(4), id: \.name) { label in
                            Circle()
                                .fill(labelSwatchColor(label.color) ?? Color.secondary.opacity(0.45))
                                .frame(width: 7, height: 7)
                                .help(label.name)
                        }
                    }
                    .padding(.leading, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                if hasBadges {
                    ReviewBadge(decision: pull.reviewDecision)
                    ChecksBadge(state: pull.checkState)
                        .font(.system(size: 11))
                    CommentsBadge(count: pull.openThreadCount)
                        .font(.system(size: 11))
                }
                if prefixStyle != .none {
                    Text(prefixStyle == .ownerAndRepo ? "\(pull.ref.owner)/\(pull.ref.repo)" : pull.ref.repo)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .frame(maxWidth: 130, alignment: .trailing)
                }
                if let author = pull.author {
                    Avatar(actor: author, size: 15)
                        .help(author.login)
                }
                Ago(timestamp, phrase: false)
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .frame(minWidth: 28, alignment: .trailing)
            }
            .fixedSize()
        }
        .padding(.leading, 10)
        .padding(.trailing, 18)
        .padding(.vertical, 5)
    }

    var body: some View {
        Group {
            switch rowStyle {
            case .comfortable: comfortableRow
            case .compact: compactRow
            }
        }
        .background(hovered ? Color.primary.opacity(0.04) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture { app.open(pull.ref) }
        .onHover { inside in
            guard inside != hovered else { return }
            hovered = inside
            if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
        .onDisappear {
            if hovered { NSCursor.pop() }
            hovered = false
        }
        .scopedNativeContextMenu(in: menuRegistry, id: rowKey) { contextMenuItems }
    }

    private var contextMenuItems: [NativeMenuItem] {
        var items: [NativeMenuItem] = [
            .action(title: "Open Pull Request", systemImage: "arrow.right.circle") {
                app.open(pull.ref)
            },
            .action(title: pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin") {
                app.togglePin(pull)
            },
        ]
        if let url = pull.url {
            items.append(.separator)
            items.append(
                .action(title: "Open on GitHub", systemImage: "arrow.up.right.square") {
                    NSWorkspace.shared.open(url)
                })
            items.append(
                .action(title: "Copy GitHub Link", systemImage: "link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    app.showToast("Copied GitHub link", kind: .success)
                })
        }
        let changes = pull.stateChanges
        if changes.draft != nil || changes.closed != nil {
            items.append(.separator)
            if let draft = changes.draft {
                items.append(
                    .action(
                        title: draft ? "Convert to Draft" : "Mark Ready for Review",
                        systemImage: draft ? "doc.text" : "checkmark.circle"
                    ) {
                        app.setDraft(pull, draft)
                    })
            }
            if let closed = changes.closed {
                items.append(
                    .action(
                        title: closed ? "Close Pull Request" : "Reopen Pull Request",
                        systemImage: closed ? "xmark.circle" : "arrow.uturn.backward.circle"
                    ) {
                        app.setClosed(pull, closed)
                    })
            }
        }
        return items
    }
}

/// Inline configuration editor for a single `TriageList`, shared by the Triage page and Settings → Triage.
struct TriageListEditor: View {
    let app: AppModel
    let list: TriageList
    var showNameField: Bool = false
    var bordered: Bool = true
    var onDelete: (() -> Void)? = nil
    let onDone: () -> Void

    private static let modePickerWidth: CGFloat = 82
    private static let stackModeThreshold: CGFloat = 560

    @State private var nameDraft: String
    @State private var rawQueryDraft: String
    @State private var titleDraft = ""
    @State private var editorWidth: CGFloat = 0
    @FocusState private var nameFocused: Bool
    @FocusState private var rawQueryFocused: Bool
    @FocusState private var titleFocused: Bool

    private var stackModePicker: Bool {
        editorWidth > 0 ? editorWidth < Self.stackModeThreshold : bordered
    }

    init(
        app: AppModel,
        list: TriageList,
        showNameField: Bool = false,
        bordered: Bool = true,
        onDelete: (() -> Void)? = nil,
        onDone: @escaping () -> Void
    ) {
        self.app = app
        self.list = list
        self.showNameField = showNameField
        self.bordered = bordered
        self.onDelete = onDelete
        self.onDone = onDone
        _nameDraft = State(initialValue: list.name)
        _rawQueryDraft = State(initialValue: list.rawQuery.isEmpty ? list.seedRawQuery : list.rawQuery)
    }

    private func commitName() {
        let trimmed = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != list.name {
            app.updateTriageList(list.id) { item in
                item.name = trimmed
            }
        }
    }

    private func commitRawQuery() {
        guard list.useRawQuery else { return }
        let trimmed = rawQueryDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != list.rawQuery {
            app.updateTriageList(list.id) { item in
                item.rawQuery = trimmed
            }
        }
    }

    private func commitTitleDraft() {
        let trimmed = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        titleDraft = ""
        guard !trimmed.isEmpty else { return }
        guard !list.titleFilters.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            return
        }
        app.updateTriageList(list.id) { item in
            item.titleFilters.append(trimmed)
        }
    }

    private func removeTitleFilter(_ term: String) {
        app.updateTriageList(list.id) { item in
            item.titleFilters.removeAll { $0 == term }
        }
    }

    private func commitAll() {
        if showNameField { commitName() }
        commitRawQuery()
        if !list.useRawQuery { commitTitleDraft() }
    }

    private func toggleQueryMode() {
        if list.useRawQuery {
            let trimmed = rawQueryDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            app.updateTriageList(list.id) { item in
                item = item.applyingRawQuery(trimmed)
            }
        } else {
            let pendingTitle = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            titleDraft = ""
            var seeded = ""
            app.updateTriageList(list.id) { item in
                if !pendingTitle.isEmpty,
                    !item.titleFilters.contains(where: { $0.caseInsensitiveCompare(pendingTitle) == .orderedSame })
                {
                    item.titleFilters.append(pendingTitle)
                }
                seeded = item.seedRawQuery
                item.rawQuery = seeded
                item.useRawQuery = true
            }
            rawQueryDraft = seeded
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(30))
                rawQueryFocused = true
            }
        }
    }

    private func rowLabel(_ text: String, topPadding: CGFloat = 0) -> some View {
        FilterEditorCard<EmptyView, EmptyView>.rowLabel(text, topPadding: topPadding)
    }

    private func modePicker(
        _ title: String,
        selection: Binding<TriageFilterMode>
    ) -> some View {
        Picker(title, selection: selection) {
            ForEach(TriageFilterMode.allCases) { option in
                Text(option.label).tag(option)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .controlSize(.small)
        .frame(width: Self.modePickerWidth)
    }

    @ViewBuilder
    private func filterControl<Content: View>(
        modeTitle: String,
        mode: Binding<TriageFilterMode>,
        @ViewBuilder picker: () -> Content
    ) -> some View {
        if stackModePicker {
            VStack(alignment: .leading, spacing: 6) {
                modePicker(modeTitle, selection: mode)
                picker()
            }
        } else {
            HStack(alignment: .top, spacing: 8) {
                modePicker(modeTitle, selection: mode)
                    .padding(.top, 2)
                picker()
            }
        }
    }

    var body: some View {
        FilterEditorCard(
            bordered: bordered,
            deleteTitle: onDelete == nil ? nil : "Delete List",
            onDelete: onDelete,
            onDone: {
                commitAll()
                onDone()
            },
            leadingFooter: {
                Button(action: toggleQueryMode) {
                    Text(list.useRawQuery ? "← Use visual filters" : "Use GitHub query…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .handCursor()
            }
        ) {
            if list.useRawQuery {
                VStack(alignment: .leading, spacing: 10) {
                    if showNameField {
                        HStack(spacing: 12) {
                            rowLabel("Name")
                            TextField("Name", text: $nameDraft, prompt: Text(list.displayName))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12.5))
                                .focused($nameFocused)
                                .onSubmit(commitName)
                                .onChange(of: nameFocused) { wasFocused, nowFocused in
                                    if wasFocused && !nowFocused { commitName() }
                                }
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        TextField(
                            "",
                            text: $rawQueryDraft,
                            prompt: Text("is:pr is:open archived:false repo:owner/repo sort:updated-desc"),
                            axis: .vertical
                        )
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        .lineLimit(2...5)
                        .focused($rawQueryFocused)
                        .onSubmit(commitRawQuery)
                        .onChange(of: rawQueryFocused) { wasFocused, nowFocused in
                            if wasFocused && !nowFocused { commitRawQuery() }
                        }

                        Text("Edit is:pr, is:open, sort:, or any GitHub qualifier directly.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.tertiary)
                    }
                }
            } else {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 11) {
                    if showNameField {
                        GridRow(alignment: .center) {
                            rowLabel("Name")
                            TextField("Name", text: $nameDraft, prompt: Text(list.displayName))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12.5))
                                .focused($nameFocused)
                                .onSubmit(commitName)
                                .onChange(of: nameFocused) { wasFocused, nowFocused in
                                    if wasFocused && !nowFocused { commitName() }
                                }
                        }
                    }

                    let activeListedRepos = list.reposMode == .include ? list.repos : []
                    let filterLabelTopPadding: CGFloat = stackModePicker ? 2 : 4

                    GridRow(alignment: .top) {
                        rowLabel("Repositories", topPadding: filterLabelTopPadding)
                        filterControl(
                            modeTitle: "Repositories filter mode",
                            mode: Binding(
                                get: { list.reposMode },
                                set: { mode in app.updateTriageList(list.id) { $0.reposMode = mode } }
                            )
                        ) {
                            TogglePillPicker(
                                app: app,
                                kind: .repos,
                                placeholder: "Filter or type owner/repo…",
                                values: list.repos
                            ) { next in
                                app.updateTriageList(list.id) { $0.repos = next }
                            }
                        }
                    }

                    GridRow(alignment: .center) {
                        rowLabel("Authors")
                        CompactSegmentedPicker(
                            options: TriageAuthorFilter.allCases,
                            selection: list.authors,
                            label: \.label
                        ) { value in
                            app.updateTriageList(list.id) { $0.authors = value }
                        }
                    }

                    GridRow(alignment: .top) {
                        rowLabel("People", topPadding: filterLabelTopPadding)
                        filterControl(
                            modeTitle: "People filter mode",
                            mode: Binding(
                                get: { list.peopleMode },
                                set: { mode in app.updateTriageList(list.id) { $0.peopleMode = mode } }
                            )
                        ) {
                            TogglePillPicker(
                                app: app,
                                kind: .people,
                                placeholder: "Filter or type username…",
                                values: list.people,
                                listedRepos: activeListedRepos
                            ) { next in
                                app.updateTriageList(list.id) { $0.people = next }
                            }
                        }
                    }

                    GridRow(alignment: .top) {
                        rowLabel("Labels", topPadding: filterLabelTopPadding)
                        filterControl(
                            modeTitle: "Labels filter mode",
                            mode: Binding(
                                get: { list.labelsMode },
                                set: { mode in app.updateTriageList(list.id) { $0.labelsMode = mode } }
                            )
                        ) {
                            TogglePillPicker(
                                app: app,
                                kind: .labels,
                                placeholder: "Filter or type label…",
                                values: list.labels,
                                listedRepos: activeListedRepos
                            ) { next in
                                app.updateTriageList(list.id) { $0.labels = next }
                            }
                        }
                    }

                    GridRow(alignment: .top) {
                        rowLabel("Title", topPadding: filterLabelTopPadding)
                        filterControl(
                            modeTitle: "Title filter mode",
                            mode: Binding(
                                get: { list.titleFiltersMode },
                                set: { mode in app.updateTriageList(list.id) { $0.titleFiltersMode = mode } }
                            )
                        ) {
                            VStack(alignment: .leading, spacing: 6) {
                                TextField(
                                    "Title substrings",
                                    text: $titleDraft,
                                    prompt: Text("Type substring, press Return…")
                                )
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12))
                                .focused($titleFocused)
                                .onSubmit(commitTitleDraft)
                                .onChange(of: titleFocused) { wasFocused, nowFocused in
                                    if wasFocused && !nowFocused { commitTitleDraft() }
                                }

                                if !list.titleFilters.isEmpty {
                                    FlowRow(spacing: 6, verticalAlignment: .center) {
                                        ForEach(list.titleFilters, id: \.self) { term in
                                            HStack(spacing: 4) {
                                                Text(term)
                                                    .font(.system(size: 12, weight: .medium))
                                                    .foregroundStyle(Color.accentColor)
                                                    .lineLimit(1)
                                                Button {
                                                    removeTitleFilter(term)
                                                } label: {
                                                    Image(systemName: "xmark")
                                                        .font(.system(size: 8.5, weight: .bold))
                                                        .foregroundStyle(Color.accentColor.opacity(0.75))
                                                }
                                                .buttonStyle(.plain)
                                                .help("Remove \(term)")
                                                .handCursor()
                                            }
                                            .padding(.leading, 9)
                                            .padding(.trailing, 7)
                                            .frame(height: 24)
                                            .background(Color.accentColor.opacity(0.15), in: Capsule())
                                            .overlay {
                                                Capsule().strokeBorder(Color.accentColor.opacity(0.42))
                                            }
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    GridRow(alignment: .center) {
                        rowLabel("Drafts")
                        CompactSegmentedPicker(
                            options: TriageDraftFilter.allCases,
                            selection: list.drafts,
                            label: \.label
                        ) { value in
                            app.updateTriageList(list.id) { $0.drafts = value }
                        }
                    }

                    GridRow(alignment: .center) {
                        rowLabel("Sort")
                        CompactSegmentedPicker(
                            options: TriageSort.allCases,
                            selection: list.sort,
                            label: \.label
                        ) { value in
                            app.updateTriageList(list.id) { $0.sort = value }
                        }
                    }
                }
            }
        }
        .measureWidth { editorWidth = $0 }
        .onChange(of: list.name) { _, next in
            if !nameFocused && nameDraft != next { nameDraft = next }
        }
        .onChange(of: list.rawQuery) { _, next in
            if !rawQueryFocused && rawQueryDraft != next { rawQueryDraft = next }
        }
        .onDisappear(perform: commitAll)
    }
}
