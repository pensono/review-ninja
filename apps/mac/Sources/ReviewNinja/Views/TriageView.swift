import AppKit
import ReviewCore
import SwiftUI

/// Configurable multi-repo dashboard for scanning open pull requests and pinning ones to follow.
struct TriageView: View {
    let app: AppModel

    @State private var editingListID: String?
    @State private var collapsedLists: Set<String> = []
    @State private var expandedLimits: [String: Int] = [:]
    @State private var suggestedRepos: [String] = []
    @State private var selectedOnboardingRepos: [String] = []
    @State private var hoveredPullKey: String?

    private var subtitle: String {
        let lists = app.triageLists.filter(\.isConfigured)
        guard !lists.isEmpty else { return "Watch pull requests across repositories" }
        var totalIDs = Set<String>()
        var unpinnedIDs = Set<String>()
        for list in lists {
            guard let section = app.triageResults[list.id] else { continue }
            for pull in section.pulls {
                totalIDs.insert(pull.id)
                if !app.saved.isPinned(pull.id) { unpinnedIDs.insert(pull.id) }
            }
        }
        if totalIDs.isEmpty {
            return app.triageLoading ? "Loading…" : "\(lists.count) \(lists.count == 1 ? "list" : "lists")"
        }
        return "\(totalIDs.count) open · \(unpinnedIDs.count) unpinned"
    }

    /// Repos offered for one-click setup: known active repos first, then GitHub's recent repos.
    private var quickRepos: [String] {
        var seen = Set<String>()
        var out: [String] = []
        for repo in app.knownRepos + suggestedRepos {
            let key = repo.lowercased()
            if seen.insert(key).inserted { out.append(repo) }
        }
        return Array(out.prefix(12))
    }

    var body: some View {
        ScrollView {
            if app.triageLists.isEmpty {
                emptyOnboarding
                    .frame(maxWidth: 660, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.horizontal, 28)
                    .padding(.top, 52)
                    .padding(.bottom, 32)
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Array(app.triageLists.enumerated()), id: \.element.id) { index, list in
                        TriageListCard(
                            app: app,
                            list: list,
                            index: index,
                            totalLists: app.triageLists.count,
                            isEditing: editingListID == list.id,
                            isCollapsed: collapsedLists.contains(list.id),
                            visibleLimit: expandedLimits[list.id] ?? 25,
                            hoveredPullKey: $hoveredPullKey,
                            onToggleCollapse: {
                                withAnimation(.snappy(duration: 0.18)) {
                                    if collapsedLists.remove(list.id) == nil { collapsedLists.insert(list.id) }
                                }
                            },
                            onToggleEdit: {
                                withAnimation(.snappy(duration: 0.2)) {
                                    editingListID = editingListID == list.id ? nil : list.id
                                }
                            },
                            onShowMore: {
                                expandedLimits[list.id] = (expandedLimits[list.id] ?? 25) + 25
                            }
                        )
                    }

                    Button {
                        let list = app.addTriageList(TriageList())
                        withAnimation(.snappy(duration: 0.2)) {
                            editingListID = list.id
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .semibold))
                            Text("New List")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                }
                .frame(maxWidth: 980, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, 28)
                .padding(.vertical, 22)
            }
        }
        .background(Color(nsColor: Theme.background))
        .navigationTitle("Triage")
        .navigationSubtitle(subtitle)
        .toolbar { NavigationHistoryToolbarItems(app: app) }
        .task {
            if suggestedRepos.isEmpty {
                suggestedRepos = await app.suggestions(.repos, for: "", listedRepos: [])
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

private struct TriageListCard: View {
    let app: AppModel
    let list: TriageList
    let index: Int
    let totalLists: Int
    let isEditing: Bool
    let isCollapsed: Bool
    let visibleLimit: Int
    @Binding var hoveredPullKey: String?
    let onToggleCollapse: () -> Void
    let onToggleEdit: () -> Void
    let onShowMore: () -> Void

    @State private var hoveringShowMore = false
    @State private var isRenaming = false
    @State private var renameDraft = ""
    @FocusState private var renameFocused: Bool

    private var section: InboxSection? { app.triageResults[list.id] }
    private var error: String? { app.triageErrors[list.id] }
    private var allPulls: [PullSummary] {
        let pulls = section?.pulls ?? []
        return app.triageHidePinned ? pulls.filter { !app.saved.isPinned($0.id) } : pulls
    }

    private var repoPrefixStyle: RepoPrefixStyle {
        if list.repos.count == 1 { return .none }
        let owners = Set(allPulls.map(\.ref.owner))
        if owners.count > 1 { return .ownerAndRepo }
        let repos = Set(allPulls.map(\.ref.repo))
        if repos.count <= 1 && list.repos.count <= 1 { return .none }
        return .repoOnly
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if isEditing {
                Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1)
                TriageListEditor(app: app, list: list, onDone: onToggleEdit)
            }
            if !isCollapsed {
                Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1)
                content
            }
        }
        .background(Color.panel.opacity(0.7), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.085))
        }
    }

    private var autoDisplayName: String {
        var unnamed = list
        unnamed.name = ""
        return unnamed.displayName
    }

    private func beginRename() {
        renameDraft = list.name
        isRenaming = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(40))
            renameFocused = true
        }
    }

    private func commitRename() {
        guard isRenaming else { return }
        let trimmed = renameDraft.trimmingCharacters(in: .whitespaces)
        isRenaming = false
        renameFocused = false
        if trimmed != list.name {
            app.updateTriageList(list.id) { $0.name = trimmed }
        }
    }

    private func cancelRename() {
        isRenaming = false
        renameFocused = false
    }

    private var header: some View {
        HStack(spacing: 8) {
            if isRenaming {
                HStack(spacing: 7) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                        .frame(width: 11)
                    TextField(autoDisplayName, text: $renameDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .frame(maxWidth: 320)
                        .background(
                            Color(nsColor: Theme.background),
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(Color.accentColor.opacity(0.65))
                        }
                        .focused($renameFocused)
                        .onSubmit(commitRename)
                        .onExitCommand(perform: cancelRename)
                        .onChange(of: renameFocused) { wasFocused, nowFocused in
                            if wasFocused && !nowFocused { commitRename() }
                        }
                }
            } else {
                Button(action: onToggleCollapse) {
                    HStack(spacing: 7) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                            .frame(width: 11)
                        Text(list.displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if section != nil {
                            Text("\(allPulls.count)")
                                .font(.system(size: 12))
                                .monospacedDigit()
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .handCursor()
            }

            Spacer(minLength: 10)

            Menu {
                Button(isEditing ? "Done Configuring" : "Configure…", systemImage: "slider.horizontal.3") {
                    onToggleEdit()
                }
                Button("Rename…", systemImage: "pencil") {
                    beginRename()
                }
                if list.isConfigured {
                    Button("Refresh", systemImage: "arrow.clockwise") {
                        app.refreshTriage([list.id], asked: true)
                    }
                }
                Divider()
                if index > 0 {
                    Button("Move Up", systemImage: "arrow.up") { app.moveTriageList(list.id, by: -1) }
                }
                if index < totalLists - 1 {
                    Button("Move Down", systemImage: "arrow.down") { app.moveTriageList(list.id, by: 1) }
                }
                Button("Duplicate", systemImage: "plus.square.on.square") {
                    var copy = list
                    copy.id = "triage-\(UUID().uuidString)"
                    copy.name = "\(list.displayName) Copy"
                    _ = app.addTriageList(copy)
                }
                Divider()
                Button("Delete List", systemImage: "trash", role: .destructive) {
                    app.removeTriageList(list.id)
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("List options")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.018))
    }

    @ViewBuilder private var content: some View {
        if !list.isConfigured {
            HStack(spacing: 10) {
                Text("Add one or more repositories, an author filter, or a search query to populate this list.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                Spacer()
                if !isEditing {
                    Button("Configure") { onToggleEdit() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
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
            .padding(.horizontal, 16)
            .padding(.vertical, 15)
        } else if section == nil {
            HStack(spacing: 8) {
                SyncSpinner(active: true, immediate: true, size: .mini)
                Text("Loading pull requests…")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 18)
        } else if allPulls.isEmpty {
            Text("No matching open pull requests.")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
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
                        hoveredPullKey: $hoveredPullKey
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
    @Binding var hoveredPullKey: String?

    @State private var pinHovered = false

    private var pinned: Bool { app.saved.isPinned(pull.id) }
    private var hovered: Bool { hoveredPullKey == rowKey }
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
                    PullStateIcon(state: pull.state, isDraft: pull.isDraft)
                        .font(.system(size: 13, weight: .medium))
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

            PullStateIcon(state: pull.state, isDraft: pull.isDraft)
                .font(.system(size: 12.5, weight: .medium))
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
            if inside { hoveredPullKey = rowKey } else if hoveredPullKey == rowKey { hoveredPullKey = nil }
        }
        .nativeContextMenu { contextMenuItems }
        .handCursor()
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

/// Inline configuration editor for a single `TriageList`.
private struct TriageListEditor: View {
    let app: AppModel
    let list: TriageList
    let onDone: () -> Void

    private static let modePickerWidth: CGFloat = 90

    @State private var rawQueryDraft: String
    @State private var doneHovered = false
    @FocusState private var rawQueryFocused: Bool

    init(app: AppModel, list: TriageList, onDone: @escaping () -> Void) {
        self.app = app
        self.list = list
        self.onDone = onDone
        _rawQueryDraft = State(initialValue: list.rawQuery.isEmpty ? list.seedRawQuery : list.rawQuery)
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

    private func toggleQueryMode() {
        if list.useRawQuery {
            commitRawQuery()
            app.updateTriageList(list.id) { item in
                item.useRawQuery = false
            }
        } else {
            let seeded = list.rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? list.seedRawQuery
                : list.rawQuery
            rawQueryDraft = seeded
            app.updateTriageList(list.id) { item in
                item.rawQuery = seeded
                item.useRawQuery = true
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(30))
                rawQueryFocused = true
            }
        }
    }

    private func rowLabel(_ text: String, topPadding: CGFloat = 0) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.top, topPadding)
            .gridColumnAlignment(.trailing)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if list.useRawQuery {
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
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 11) {
                    GridRow(alignment: .top) {
                        rowLabel("Repositories", topPadding: 4)
                        TogglePillPicker(
                            app: app,
                            kind: .repos,
                            placeholder: "Filter or type owner/repo…",
                            values: list.repos
                        ) { next in
                            app.updateTriageList(list.id) { $0.repos = next }
                        }
                    }

                    GridRow(alignment: .center) {
                        rowLabel("Authors")
                        Picker(
                            "Authors",
                            selection: Binding(
                                get: { list.authors },
                                set: { value in app.updateTriageList(list.id) { $0.authors = value } }
                            )
                        ) {
                            ForEach(TriageAuthorFilter.allCases) { option in
                                Text(option.label).tag(option)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }

                    GridRow(alignment: .top) {
                        rowLabel("People", topPadding: 4)
                        HStack(alignment: .top, spacing: 8) {
                            Picker(
                                "People filter mode",
                                selection: Binding(
                                    get: { list.peopleMode },
                                    set: { mode in app.updateTriageList(list.id) { $0.peopleMode = mode } }
                                )
                            ) {
                                ForEach(TriageFilterMode.allCases) { option in
                                    Text(option.label).tag(option)
                                }
                            }
                            .labelsHidden()
                            .frame(width: Self.modePickerWidth)

                            TogglePillPicker(
                                app: app,
                                kind: .people,
                                placeholder: "Filter or type username…",
                                values: list.people,
                                listedRepos: list.repos
                            ) { next in
                                app.updateTriageList(list.id) { $0.people = next }
                            }
                        }
                    }

                    GridRow(alignment: .top) {
                        rowLabel("Labels", topPadding: 4)
                        HStack(alignment: .top, spacing: 8) {
                            Picker(
                                "Labels filter mode",
                                selection: Binding(
                                    get: { list.labelsMode },
                                    set: { mode in app.updateTriageList(list.id) { $0.labelsMode = mode } }
                                )
                            ) {
                                ForEach(TriageFilterMode.allCases) { option in
                                    Text(option.label).tag(option)
                                }
                            }
                            .labelsHidden()
                            .frame(width: Self.modePickerWidth)

                            TogglePillPicker(
                                app: app,
                                kind: .labels,
                                placeholder: "Filter or type label…",
                                values: list.labels,
                                listedRepos: list.repos
                            ) { next in
                                app.updateTriageList(list.id) { $0.labels = next }
                            }
                        }
                    }

                    GridRow(alignment: .center) {
                        rowLabel("Drafts")
                        Picker(
                            "Drafts",
                            selection: Binding(
                                get: { list.drafts },
                                set: { value in app.updateTriageList(list.id) { $0.drafts = value } }
                            )
                        ) {
                            ForEach(TriageDraftFilter.allCases) { option in
                                Text(option.label).tag(option)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }

                    GridRow(alignment: .center) {
                        rowLabel("Sort")
                        Picker(
                            "Sort",
                            selection: Binding(
                                get: { list.sort },
                                set: { value in app.updateTriageList(list.id) { $0.sort = value } }
                            )
                        ) {
                            ForEach(TriageSort.allCases) { option in
                                Text(option.label).tag(option)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }

            Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1)

            HStack(spacing: 10) {
                Button(action: toggleQueryMode) {
                    Text(list.useRawQuery ? "← Use visual filters" : "Use GitHub query…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .handCursor()

                Spacer()

                Button {
                    commitRawQuery()
                    onDone()
                } label: {
                    Text("Done")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .frame(height: 22)
                        .background(
                            Color.accentColor.opacity(doneHovered ? 0.9 : 1),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .shadow(color: Color.black.opacity(0.18), radius: 1, y: 0.5)
                }
                .buttonStyle(.plain)
                .onHover { doneHovered = $0 }
                .handCursor()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
        }
        .background(Color.primary.opacity(0.028), in: Rectangle())
        .onChange(of: list.rawQuery) { _, next in
            if !rawQueryFocused && rawQueryDraft != next { rawQueryDraft = next }
        }
        .onDisappear(perform: commitRawQuery)
    }
}

/// Direct one-click toggle pills for recent workspace repos, people, and labels, with a searchable `+ More…` popover.
private struct TogglePillPicker: View {
    let app: AppModel
    let kind: SuggestionKind
    let placeholder: String
    let values: [String]
    var listedRepos: [String] = []
    let onChange: ([String]) -> Void

    @State private var quickSuggestions: [AppModel.SuggestionItem] = []
    @State private var popoverOpen = false
    @State private var searchText = ""
    @State private var popoverSuggestions: [AppModel.SuggestionItem] = []
    @State private var hoveredValue: String?
    @State private var hoveredPopoverID: String?
    @FocusState private var searchFocused: Bool

    private var selectedKeys: Set<String> {
        Set(values.map { $0.lowercased() })
    }

    private var inlineItems: [(value: String, selected: Bool, item: AppModel.SuggestionItem?)] {
        let byKey = Dictionary(
            quickSuggestions.map { ($0.value.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var result: [(value: String, selected: Bool, item: AppModel.SuggestionItem?)] = values.map { value in
            (value, true, byKey[value.lowercased()])
        }
        let unselectedCap = max(2, min(4, 5 - values.count))
        var added = 0
        for item in quickSuggestions {
            guard added < unselectedCap else { break }
            if !selectedKeys.contains(item.value.lowercased()) {
                result.append((item.value, false, item))
                added += 1
            }
        }
        return result
    }

    private var shareSingleOwner: Bool {
        guard kind == .repos else { return false }
        let owners = Set(inlineItems.compactMap { entry -> String? in
            let parts = entry.value.split(separator: "/", maxSplits: 1)
            return parts.count == 2 ? String(parts[0]).lowercased() : nil
        })
        return owners.count == 1
    }

    private func toggle(_ value: String) {
        if let existingIndex = values.firstIndex(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) {
            var next = values
            next.remove(at: existingIndex)
            onChange(next)
        } else {
            onChange(values + [value])
        }
    }

    private func parse(_ text: String) -> [String] {
        switch kind {
        case .repos: parseRepos(text)
        case .people: parsePeople(text)
        case .labels: parseLabels(text)
        }
    }

    private func commitSearchInput() {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let exact = popoverSuggestions.first(where: { $0.value.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            toggle(exact.value)
            searchText = ""
            return
        }
        let parsed = parse(trimmed)
        if !parsed.isEmpty, kind != .labels || popoverSuggestions.isEmpty {
            var next = values
            for item in parsed where !next.contains(where: { $0.caseInsensitiveCompare(item) == .orderedSame }) {
                next.append(item)
            }
            onChange(next)
            searchText = ""
            return
        }
        if let first = popoverSuggestions.first {
            toggle(first.value)
            searchText = ""
        }
    }

    private func sectionTitle(for group: ReviewerCandidate.Group?) -> String? {
        switch group {
        case .org: "YOUR TEAM"
        case .participant: "REPO PARTICIPANTS"
        case .github: "OTHER GITHUB USERS"
        case nil: nil
        }
    }

    var body: some View {
        let items = inlineItems
        FlowRow(spacing: 6, verticalAlignment: .center) {
            ForEach(items, id: \.value) { entry in
                pillButton(value: entry.value, selected: entry.selected, item: entry.item)
            }

            Button {
                popoverOpen.toggle()
            } label: {
                Text(items.isEmpty ? "+ Add" : "+ More")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(
                        popoverOpen ? Color.primary.opacity(0.06) : Color.clear,
                        in: Capsule()
                    )
                    .overlay {
                        Capsule()
                            .strokeBorder(
                                Color.primary.opacity(popoverOpen ? 0.22 : 0.14),
                                style: StrokeStyle(lineWidth: 1, dash: popoverOpen ? [] : [3, 2.5])
                            )
                    }
            }
            .buttonStyle(.plain)
            .handCursor()
            .popover(isPresented: $popoverOpen, arrowEdge: .bottom) {
                popoverContent
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: listedRepos) {
            if kind == .labels {
                await app.ensureRepoLabels(listedRepos: listedRepos)
            }
            quickSuggestions = await app.suggestionItems(kind, for: "", listedRepos: listedRepos)
        }
    }

    @ViewBuilder
    private func pillButton(value: String, selected: Bool, item: AppModel.SuggestionItem?) -> some View {
        let isHovered = hoveredValue == value
        let labelSwatch: Color? =
            kind == .labels
            ? labelSwatchColor(item?.color ?? app.labelColor(for: value, listedRepos: listedRepos))
            : nil
        let selectedTint: Color = kind == .labels ? (labelSwatch ?? Color.accentColor) : Color.accentColor

        Button {
            toggle(value)
        } label: {
            HStack(spacing: 5) {
                switch kind {
                case .repos:
                    if shareSingleOwner, let short = value.split(separator: "/", maxSplits: 1).last {
                        Text(String(short))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                            .lineLimit(1)
                    } else {
                        RepoLabel(repo: value, accented: selected, highlighted: false, fontSize: 12)
                            .opacity(selected ? 1 : 0.72)
                    }
                case .people:
                    Avatar(
                        actor: Actor(login: value, avatarURL: item?.avatarURL ?? app.avatarURL(for: value)),
                        size: 16
                    )
                    Text(value)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                        .lineLimit(1)
                case .labels:
                    Circle()
                        .fill(labelSwatch ?? (selected ? Color.accentColor : Color.secondary.opacity(0.45)))
                        .frame(width: 7, height: 7)
                    Text(value)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(
                            selected
                                ? (labelSwatch != nil ? Color.primary : Color.accentColor)
                                : Color.secondary
                        )
                        .lineLimit(1)
                }
            }
            .padding(.leading, kind == .people ? 4 : 9)
            .padding(.trailing, 9)
            .frame(height: 24)
            .background(
                selected
                    ? selectedTint.opacity(isHovered ? 0.22 : (labelSwatch != nil ? 0.18 : 0.15))
                    : (isHovered ? Color.primary.opacity(0.055) : Color.clear),
                in: Capsule()
            )
            .overlay {
                Capsule()
                    .strokeBorder(
                        selected
                            ? selectedTint.opacity(labelSwatch != nil ? 0.46 : 0.42)
                            : Color.primary.opacity(isHovered ? 0.18 : 0.12)
                    )
            }
        }
        .buttonStyle(.plain)
        .help(kind == .repos ? value : (selected ? "Remove \(value)" : "Select \(value)"))
        .onHover { inside in
            if inside { hoveredValue = value } else if hoveredValue == value { hoveredValue = nil }
        }
        .handCursor()
    }

    private var popoverContent: some View {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let customCandidates: [String] = {
            guard !trimmed.isEmpty else { return [] }
            let parsed = parse(trimmed)
            return parsed.filter { candidate in
                !popoverSuggestions.contains { $0.value.caseInsensitiveCompare(candidate) == .orderedSame }
            }
        }()
        let showGroups = kind == .people && popoverSuggestions.contains { $0.group != nil }

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                TextField(placeholder, text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused($searchFocused)
                    .onSubmit(commitSearchInput)
                    .onExitCommand { popoverOpen = false }
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .padding(.horizontal, 10)
            .padding(.top, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(customCandidates, id: \.self) { candidate in
                        let rowID = "add:\(candidate)"
                        let isHovered = hoveredPopoverID == rowID
                        Button {
                            toggle(candidate)
                            searchText = ""
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "plus")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Text("Add \"\(candidate)\"")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                isHovered ? Color.primary.opacity(0.08) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { inside in
                            hoveredPopoverID = inside ? rowID : (hoveredPopoverID == rowID ? nil : hoveredPopoverID)
                        }
                        .handCursor()
                    }

                    if popoverSuggestions.isEmpty && customCandidates.isEmpty {
                        Text("No matches")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 10)
                    } else {
                        ForEach(Array(popoverSuggestions.enumerated()), id: \.element.id) { index, suggestion in
                            if showGroups {
                                let prevGroup = index > 0 ? popoverSuggestions[index - 1].group : nil
                                if index == 0 || suggestion.group != prevGroup,
                                   let title = sectionTitle(for: suggestion.group)
                                {
                                    if index > 0 {
                                        Divider().padding(.vertical, 5).padding(.horizontal, 8)
                                    }
                                    Text(title)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                        .padding(.horizontal, 8)
                                        .padding(.top, index == 0 ? 2 : 0)
                                        .padding(.bottom, 2)
                                }
                            }

                            let isSelected = selectedKeys.contains(suggestion.value.lowercased())
                            let rowID = suggestion.id
                            let isHovered = hoveredPopoverID == rowID
                            Button {
                                toggle(suggestion.value)
                            } label: {
                                HStack(spacing: 8) {
                                    switch kind {
                                    case .repos:
                                        RepoLabel(repo: suggestion.value, fontSize: 12.5)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer(minLength: 0)
                                    case .people:
                                        PersonCandidateRow(
                                            login: suggestion.value,
                                            name: suggestion.name,
                                            avatarURL: suggestion.avatarURL ?? app.avatarURL(for: suggestion.value),
                                            showAtPrefix: false,
                                            avatarSize: 20
                                        )
                                    case .labels:
                                        let swatch = labelSwatchColor(suggestion.color)
                                        Circle()
                                            .fill(swatch ?? Color.secondary.opacity(0.45))
                                            .frame(width: 8, height: 8)
                                        Text(suggestion.value)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Spacer(minLength: 0)
                                    }

                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    isHovered
                                        ? Color.primary.opacity(0.08)
                                        : (isSelected ? Color.primary.opacity(0.045) : Color.clear),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onHover { inside in
                                hoveredPopoverID = inside ? rowID : (hoveredPopoverID == rowID ? nil : hoveredPopoverID)
                            }
                            .handCursor()
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 320, height: 340)
        .onAppear {
            searchText = ""
            hoveredPopoverID = nil
            if popoverSuggestions.isEmpty {
                popoverSuggestions = quickSuggestions
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(30))
                searchFocused = true
            }
        }
        .task(id: "\(searchText)|\(listedRepos.joined(separator: ","))") {
            if !searchText.isEmpty {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
            }
            let found = await app.suggestionItems(kind, for: searchText, listedRepos: listedRepos)
            if !Task.isCancelled {
                popoverSuggestions = found
            }
        }
    }
}
