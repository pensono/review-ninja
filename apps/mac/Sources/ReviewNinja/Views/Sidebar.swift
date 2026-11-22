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
                CheckStateIcon(state: pull.checkState).font(.system(size: 9, weight: .bold))
                Text(timeAgo(pull.updatedAt))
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

/// Pinned and recently opened pull requests, then the inbox: those the viewer's rules call
/// high priority, waiting on the viewer, written by them, or reviewed by them.
struct Sidebar: View {
    @Bindable var app: AppModel

    private func filtered(_ all: [PullSummary]) -> [PullSummary] {
        let filter = app.inboxFilter.trimmingCharacters(in: .whitespaces)
        guard !filter.isEmpty else { return all }
        return all.filter { fuzzyScore(filter, "\($0.ref.description) \($0.title) \($0.author?.login ?? "")") != nil }
    }

    private func row(_ pull: PullSummary) -> some View {
        PullRow(pull: pull)
            .tag(pull.ref)
            .contextMenu {
                Button(app.saved.isPinned(pull.id) ? "Unpin" : "Pin") { app.togglePin(pull) }
            }
    }

    var body: some View {
        List(selection: Binding(get: { app.pull?.ref }, set: { app.open($0) })) {
            ForEach([("Pinned", app.saved.pinned), ("Recents", app.saved.shownRecents)], id: \.0) { title, all in
                let pulls = filtered(all)
                // Left out while there is nothing to list.
                if !pulls.isEmpty {
                    Section(title) {
                        ForEach(pulls) { row($0) }
                    }
                }
            }
            ForEach(InboxSectionID.allCases) { id in
                let pulls = filtered(app.inbox[id]?.pulls ?? [])
                let needsSetup = id == .highPriority && app.priorityRules.isEmpty
                Section {
                    ForEach(pulls) { row($0) }
                    if needsSetup {
                        SettingsLink { Text("Choose what counts in Settings") }
                            .buttonStyle(.link)
                            .font(.caption)
                    } else if let error = app.inboxErrors[id] {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                    } else if pulls.isEmpty {
                        Text(app.inbox[id] == nil ? "Loading…" : "Nothing here")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                } header: {
                    HStack {
                        Text(id.title)
                        if !needsSetup, let total = app.inbox[id]?.total {
                            Text(String(total)).foregroundStyle(.tertiary)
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
