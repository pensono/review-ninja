import Observation
import ReviewCore
import SwiftUI
import os

/// The state of the Open Quickly panel. It lives outside the view so that the
/// arrow and return keys, which the search field would otherwise keep for
/// itself, can be routed to it.
@MainActor
@Observable
final class QuickOpenModel {
    enum Result: Identifiable {
        case file(ChangedFile)
        case pull(PullSummary)
        case session(CursorSession)
        /// A pull request named by URL or `owner/repo#123`, whether or not it is in the inbox.
        case reference(PullRef)

        var id: String {
            switch self {
            case .file(let file): "file:\(file.path)"
            case .pull(let pull): "pull:\(pull.id)"
            case .session(let session): "session:\(session.id)"
            case .reference(let ref): "ref:\(ref)"
            }
        }
    }

    var query = ""
    var selected = 0

    /// Pull requests GitHub found for `foundText`.
    private(set) var found: [PullSummary] = []
    private(set) var foundText = ""
    private(set) var searchError: String?
    /// Every pull request earlier searches found, by id, to match straight away next time.
    private var searched: [String: PullSummary] = [:]
    private var searchTask: Task<Void, Never>?
    /// Return pressed before any pull request matched and GitHub had answered; the first result then is opened.
    private var pendingChoice = false

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespaces) }

    /// Whether GitHub is searched for the query, which it isn't when the query names a pull request outright.
    private var searchable: Bool { !trimmedQuery.isEmpty && PullRef(parsing: trimmedQuery) == nil }

    /// Whether the pull requests shown are for earlier text, while those for the query are on their way.
    var searching: Bool { searchable && foundText != trimmedQuery }

    func results(_ app: AppModel) -> [Result] {
        let query = trimmedQuery
        var out: [Result] = []
        if let ref = PullRef(parsing: query) { out.append(.reference(ref)) }

        var files: [(Result, Int)] = []
        for file in app.pull?.orderedFiles ?? [] {
            if let score = fuzzyScore(query, file.path) { files.append((.file(file), score)) }
        }
        if !query.isEmpty { files.sort { $0.1 > $1.1 } }
        // Pull requests and in-development sessions come before files.
        return out + pulls(app).map { .pull($0) } + sessions(app).map { .session($0) } + files.prefix(60).map(\.0)
    }

    /// Pull requests matching the query: those already at hand straight away, joined by GitHub's once it answers.
    /// Before anything is typed, a few from the inbox, leaving room for the files.
    private func pulls(_ app: AppModel) -> [PullSummary] {
        let inbox = app.shownSectionIDs.flatMap { app.inbox[$0]?.pulls ?? [] }
        let query = trimmedQuery
        guard !query.isEmpty else {
            var seen = Set<String>()
            return Array(inbox.filter { seen.insert($0.id).inserted }.prefix(8))
        }
        let current = openPull(app)?.ref
        let open = openPull(app)?.detail.map { [$0.summary] } ?? []
        let known = open + app.saved.pinnedPulls + app.saved.recentPulls + inbox + Array(searched.values)
        let fresh = searchable && !searching ? found : []
        // GitHub's copies come first, being the freshest.
        let pulls = sortGotoResults(
            fresh + matchKnownPulls(query, pulls: known, current: current), current: current, text: query)
        return Array(pulls.prefix(60))
    }

    private func sessions(_ app: AppModel) -> [CursorSession] {
        let query = trimmedQuery
        guard !query.isEmpty else { return [] }
        let pinned = app.saved.pinned.compactMap(\.cursorSession)
        let recent = app.saved.recent.compactMap(\.cursorSession)
        let inDev = app.inDevelopmentSessions ?? []
        var seen = Set<String>()
        let candidates = (pinned + inDev + recent).filter { seen.insert($0.id).inserted }
        return candidates
            .compactMap { session -> (CursorSession, Int)? in
                let haystack = "\(session.name) \(session.project ?? "") \(session.branch ?? "")"
                guard let score = fuzzyScore(query, haystack) else { return nil }
                return (session, score)
            }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }

    /// The open pull request; a Cursor session is not one GitHub knows.
    private func openPull(_ app: AppModel) -> PullModel? {
        app.pull?.isSession == true ? nil : app.pull
    }

    func move(_ delta: Int, _ app: AppModel) {
        let count = results(app).count
        guard count > 0 else { return }
        selected = (selected + delta + count) % count
    }

    func open(_ result: Result, _ app: AppModel) {
        switch result {
        case .file(let file): app.pull?.select(.file(file.path))
        case .pull(let pull): app.open(pull.ref)
        case .session(let session): app.open(.session(session.id))
        case .reference(let ref): app.open(ref)
        }
        close(app)
    }

    func openSelected(_ app: AppModel) {
        if searching, selected == 0, pulls(app).isEmpty {
            pendingChoice = true
            return
        }
        let results = results(app)
        if results.indices.contains(selected) { open(results[selected], app) }
    }

    /// Searches GitHub for the query once typing pauses, in every repository of the inbox, pinned and recent
    /// pull requests, those in the open pull request's repository first.
    func search(_ app: AppModel) {
        searchTask?.cancel()
        pendingChoice = false
        let text = trimmedQuery
        guard searchable, let client = app.client else {
            found = []
            foundText = text
            searchError = nil
            return
        }
        let current = openPull(app)?.ref
        let inbox = app.shownSectionIDs.flatMap { app.inbox[$0]?.pulls ?? [] }
        let repos = gotoRepos(current: current, pulls: app.saved.pinnedPulls + app.saved.recentPulls + inbox)
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            do {
                let pulls = try await client.gotoPulls(text, repos: repos, current: current)
                guard !Task.isCancelled else { return }
                found = pulls
                for pull in pulls { searched[pull.id] = pull }
                searchError = nil
            } catch {
                guard !Task.isCancelled else { return }
                Logger.network.error("Could not search for pull requests: \(error)")
                found = []
                searchError = error.localizedDescription
            }
            foundText = text
            if pendingChoice {
                pendingChoice = false
                if searchError == nil { openSelected(app) }
            }
        }
    }

    func close(_ app: AppModel) {
        app.showQuickOpen = false
        query = ""
        searchTask?.cancel()
        found = []
        foundText = ""
        searchError = nil
        pendingChoice = false
    }
}

/// Jump to a pull request, by its number or part of its title, or to a file in this one.
struct QuickOpen: View {
    let app: AppModel
    @Bindable var model: QuickOpenModel
    @FocusState private var focused: Bool

    var body: some View {
        let results = model.results(app)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if model.searching {
                    ProgressView().controlSize(.small).frame(width: 16)
                } else {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).frame(width: 16)
                }
                TextField("Search pull requests by number or title, or files", text: $model.query)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit { model.openSelected(app) }
            }
            .font(.system(size: 15))
            .padding(.horizontal, 14)
            .frame(height: 46)
            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, result in
                            row(result, selected: index == model.selected)
                                .contentShape(Rectangle())
                                .onTapGesture { model.open(result, app) }
                        }
                        if results.isEmpty {
                            Text(emptyText).foregroundStyle(.tertiary).padding(20)
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 360)
                .onChange(of: model.selected) { _, selected in
                    if results.indices.contains(selected) { proxy.scrollTo(results[selected].id) }
                }
            }
        }
        .frame(width: 600)
        .floatingGlass(cornerRadius: 16, shadowRadius: 30)
        .onAppear { focused = true }
        // A new query gives a new list; start again from its best match.
        .onChange(of: model.query) {
            model.selected = 0
            model.search(app)
        }
    }

    private var emptyText: String {
        if model.searching { return "Searching…" }
        return model.searchError ?? "No matches"
    }

    @ViewBuilder
    private func row(_ result: QuickOpenModel.Result, selected: Bool) -> some View {
        HStack(spacing: 8) {
            switch result {
            case .file(let file):
                StatusBadge(status: file.status).frame(width: 16)
                Text((file.path as NSString).lastPathComponent)
                Text((file.path as NSString).deletingLastPathComponent)
                    .foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.75)) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .truncationMode(.head)
            case .pull(let pull):
                PullStateIcon(state: pull.state, isDraft: pull.isDraft, emphasized: selected, size: 12.5).frame(width: 16)
                Text(pull.title).lineLimit(1)
                Ago(pull.updatedAt) { Text("\(pull.ref.description) · \($0)") }
                    .foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.75)) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .layoutPriority(1)
            case .session(let session):
                Image(systemName: session.isCloud ? "cloud" : "display")
                    .font(.system(size: 11))
                    .frame(width: 16)
                Text(session.name).lineLimit(1)
                let whereText = [session.project, session.branch].compactMap { $0 }.joined(separator: " · ")
                if !whereText.isEmpty {
                    Text(whereText)
                        .foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.75)) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                        .layoutPriority(1)
                }
            case .reference(let ref):
                Image(systemName: "arrow.right.circle").frame(width: 16)
                Text("Open \(ref.description)")
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 13))
        .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(selected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 10))
    }
}
