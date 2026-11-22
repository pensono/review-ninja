import Observation
import ReviewCore
import SwiftUI

/// The state of the Open Quickly panel. It lives outside the view so that the
/// arrow and return keys, which the search field would otherwise keep for
/// itself, can be routed to it.
@MainActor
@Observable
final class QuickOpenModel {
    enum Result: Identifiable {
        case file(ChangedFile)
        case pull(PullSummary)
        /// A pull request named by URL or `owner/repo#123`, whether or not it is in the inbox.
        case reference(PullRef)

        var id: String {
            switch self {
            case .file(let file): "file:\(file.path)"
            case .pull(let pull): "pull:\(pull.id)"
            case .reference(let ref): "ref:\(ref)"
            }
        }
    }

    var query = ""
    var selected = 0

    func results(_ app: AppModel) -> [Result] {
        let query = query.trimmingCharacters(in: .whitespaces)
        var out: [Result] = []
        if let ref = PullRef(parsing: query) { out.append(.reference(ref)) }

        var scored: [(Result, Int)] = []
        for file in app.pull?.orderedFiles ?? [] {
            // Files of the open pull request come first when scores tie.
            if let score = fuzzyScore(query, file.path) { scored.append((.file(file), score + 1)) }
        }
        var seen = Set<String>()
        for section in InboxSectionID.allCases {
            for pull in app.inbox[section]?.pulls ?? [] where seen.insert(pull.id).inserted {
                if let score = fuzzyScore(query, "\(pull.ref.description) \(pull.title)") {
                    scored.append((.pull(pull), score))
                }
            }
        }
        if !query.isEmpty { scored.sort { $0.1 > $1.1 } }
        out += scored.prefix(60).map(\.0)
        return out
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
        case .reference(let ref): app.open(ref)
        }
        close(app)
    }

    func openSelected(_ app: AppModel) {
        let results = results(app)
        if results.indices.contains(selected) { open(results[selected], app) }
    }

    func close(_ app: AppModel) {
        app.showQuickOpen = false
        query = ""
    }
}

/// Jump to a file in this pull request or to another pull request, by typing part of its name.
struct QuickOpen: View {
    let app: AppModel
    @Bindable var model: QuickOpenModel
    @FocusState private var focused: Bool

    var body: some View {
        let results = model.results(app)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search files and pull requests, or paste a pull request URL", text: $model.query)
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
                                .id(index)
                                .contentShape(Rectangle())
                                .onTapGesture { model.open(result, app) }
                        }
                        if results.isEmpty {
                            Text("No matches").foregroundStyle(.tertiary).padding(20)
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 360)
                .onChange(of: model.selected) { _, selected in proxy.scrollTo(selected) }
            }
        }
        .frame(width: 600)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(nsColor: .separatorColor)) }
        .shadow(color: .black.opacity(0.3), radius: 30, y: 12)
        .onAppear { focused = true }
        // A new query gives a new list; start again from its best match.
        .onChange(of: model.query) { model.selected = 0 }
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
                PullStateIcon(state: pull.state, isDraft: pull.isDraft).font(.system(size: 11)).frame(width: 16)
                Text(pull.title).lineLimit(1)
                Text(pull.ref.description)
                    .foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.75)) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .layoutPriority(1)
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
        .background(selected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 6))
    }
}
