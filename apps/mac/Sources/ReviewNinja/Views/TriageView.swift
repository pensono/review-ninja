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
        .navigationSubtitle("")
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

/// Inline configuration editor for a single `TriageList`, shared by the Triage page and Settings → Triage.
struct TriageListEditor: View {
    let app: AppModel
    let list: TriageList
    var showNameField: Bool = false
    var onDelete: (() -> Void)? = nil
    let onDone: () -> Void

    private static let modePickerWidth: CGFloat = 90

    @State private var nameDraft: String
    @State private var rawQueryDraft: String
    @State private var doneHovered = false
    @FocusState private var nameFocused: Bool
    @FocusState private var rawQueryFocused: Bool

    init(
        app: AppModel,
        list: TriageList,
        showNameField: Bool = false,
        onDelete: (() -> Void)? = nil,
        onDone: @escaping () -> Void
    ) {
        self.app = app
        self.list = list
        self.showNameField = showNameField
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

    private func commitAll() {
        if showNameField { commitName() }
        commitRawQuery()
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
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.top, topPadding)
            .gridColumnAlignment(.trailing)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if list.useRawQuery {
                VStack(alignment: .leading, spacing: 10) {
                    if showNameField {
                        HStack(spacing: 12) {
                            Text("Name")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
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
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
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

                    GridRow(alignment: .top) {
                        rowLabel("Repositories", topPadding: 4)
                        HStack(alignment: .top, spacing: 8) {
                            Picker(
                                "Repositories filter mode",
                                selection: Binding(
                                    get: { list.reposMode },
                                    set: { mode in app.updateTriageList(list.id) { $0.reposMode = mode } }
                                )
                            ) {
                                ForEach(TriageFilterMode.allCases) { option in
                                    Text(option.label).tag(option)
                                }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .frame(width: Self.modePickerWidth)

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
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .frame(width: Self.modePickerWidth)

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
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .frame(width: Self.modePickerWidth)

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
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }

            Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1)

            HStack(spacing: 14) {
                Button(action: toggleQueryMode) {
                    Text(list.useRawQuery ? "← Use visual filters" : "Use GitHub query…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .handCursor()

                if let onDelete {
                    Button(action: onDelete) {
                        Text("Delete List")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.diffDel)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                }

                Spacer()

                Button {
                    commitAll()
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
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .background(Color.primary.opacity(0.028), in: Rectangle())
        .onChange(of: list.name) { _, next in
            if !nameFocused && nameDraft != next { nameDraft = next }
        }
        .onChange(of: list.rawQuery) { _, next in
            if !rawQueryFocused && rawQueryDraft != next { rawQueryDraft = next }
        }
        .onDisappear(perform: commitAll)
    }
}
