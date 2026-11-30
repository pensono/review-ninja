import ReviewCore
import SwiftUI

/// Every conversation on the pull request's code listed by review pass, and the chosen one in full with its code.
struct CommentsView: View {
    let model: PullModel
    let detail: PullDetail

    var body: some View {
        let changed = Set(detail.files.map(\.path))
        SidePane {
            CommentsList(model: model, detail: detail)
        } main: {
            ScrollView {
                if let thread = model.selectedThread {
                    ThreadReader(
                        model: model, thread: thread, changed: changed.contains(thread.path),
                        headline: detail.commits.first { $0.oid == thread.reviewedOid }?.headline)
                        .id(thread.id)
                } else {
                    Text(emptyText(model.shownCommentsFilter))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 120)
                }
            }
            .background(Color(nsColor: Theme.background))
        }
    }
}

private func emptyText(_ filter: CommentsFilter) -> String {
    switch filter {
    case .open: "Every conversation is resolved."
    case .resolved: "No conversation is resolved yet."
    case .all: "No one has commented on the code yet."
    }
}

/// Where a conversation sits, in as few characters as the list has room for.
private func shortPlace(_ thread: ReviewThread) -> String {
    if thread.isFileLevel { return "File" }
    guard let line = thread.line else { return "Outdated" }
    if let start = thread.startLine, start != line { return "L\(start)–\(line)" }
    return "L\(line)"
}

private struct CommentsList: View {
    let model: PullModel
    let detail: PullDetail
    @State private var hoveredID: String?
    @FocusState private var listFocused: Bool
    @Environment(\.controlActiveState) private var activeState

    private func threadButton(_ thread: ReviewThread, selected: Bool) -> some View {
        let emphasized = selected && listFocused && activeState != .inactive
        let hovered = hoveredID == thread.id && !selected
        return ThreadRow(thread: thread, emphasized: emphasized)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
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
            .onTapGesture {
                listFocused = true
                model.selectedThreadID = thread.id
            }
            .onHover { inside in
                if inside {
                    hoveredID = thread.id
                } else if hoveredID == thread.id {
                    hoveredID = nil
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction {
                listFocused = true
                model.selectedThreadID = thread.id
            }
    }

    var body: some View {
        let passes = model.listedPasses
        let headlines = Dictionary(
            detail.commits.map { ($0.oid, $0.headline) }, uniquingKeysWith: { first, _ in first })
        let selected = model.selectedThread?.id
        ScrollViewReader { proxy in
            // ScrollView rather than List: on macOS, List(.sidebar) can cache a single-line row height on mount or
            // scrollTo and clip multi-line rows.
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if passes.isEmpty {
                        Text(emptyText(model.shownCommentsFilter))
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                    }
                    ForEach(passes) { listed in
                        VStack(alignment: .leading, spacing: 2) {
                            PassHeader(pass: listed.pass, headline: listed.pass.oid.flatMap { headlines[$0] })
                                .padding(.horizontal, 8)
                                .padding(.bottom, 2)
                            ForEach(listed.threads) { thread in
                                threadButton(thread, selected: thread.id == selected)
                                    .id(thread.id)
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 4)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .focusable()
            .focusEffectDisabled()
            .focused($listFocused)
            .onKeyPress(.upArrow) {
                guard !passes.isEmpty else { return .ignored }
                model.selectAdjacentThread(-1)
                return .handled
            }
            .onKeyPress(.downArrow) {
                guard !passes.isEmpty else { return .ignored }
                model.selectAdjacentThread(1)
                return .handled
            }
            .topBar {
                let filter = Binding(get: { model.shownCommentsFilter }, set: { model.setCommentsFilter($0) })
                Picker("Show", selection: filter) {
                    ForEach(CommentsFilter.allCases, id: \.self) { filter in
                        Text("\(filter.label) \(detail.threads.filter(filter.shows).count)").tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(8)
            }
            .onAppear {
                if let selected { proxy.scrollTo(selected) }
            }
            .onChange(of: selected) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
        .background(Color.panel)
    }
}

/// Who reviewed which commit.
private struct PassHeader: View {
    let pass: ReviewPass
    let headline: String?

    var body: some View {
        let login = pass.reviewer?.login ?? "ghost"
        HStack(spacing: 6) {
            Avatar(actor: pass.reviewer, size: 14, invertsInDark: login == codexLogin)
            Text(login).lineLimit(1)
            Text(pass.oid.map { String($0.prefix(7)) } ?? "?").monospaced().foregroundStyle(.tertiary).fixedSize()
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.secondary)
        .help(headline ?? "")
    }
}

private struct ThreadRow: View {
    let thread: ReviewThread
    var emphasized = false

    var body: some View {
        let first = thread.comments.first
        let name = thread.path.split(separator: "/").last.map(String.init) ?? thread.path
        let titleStyle: AnyShapeStyle =
            emphasized ? AnyShapeStyle(Color.white) : AnyShapeStyle(thread.isResolved ? .secondary : .primary)
        let bodyStyle: AnyShapeStyle =
            emphasized
            ? AnyShapeStyle(Color.white.opacity(0.8))
            : AnyShapeStyle(thread.isResolved ? .tertiary : .secondary)
        let metaStyle: AnyShapeStyle =
            emphasized ? AnyShapeStyle(Color.white.opacity(0.75)) : AnyShapeStyle(.tertiary)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Text(name)
                    .fontWeight(.medium)
                    .foregroundStyle(titleStyle)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(shortPlace(thread))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(metaStyle)
                    .fixedSize()
                if first?.isPending == true {
                    if emphasized {
                        Text("Pending")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 4))
                    } else {
                        Badge(text: "Pending", color: .warning)
                    }
                }
                Spacer(minLength: 4)
                if thread.isResolved {
                    let style = emphasized ? AnyShapeStyle(Color.white.opacity(0.85)) : AnyShapeStyle(Color.diffAdd)
                    Text("Resolved").font(.system(size: 11, weight: .medium)).foregroundStyle(style).fixedSize()
                } else if thread.comments.count > 1 {
                    Label(String(thread.comments.count), systemImage: "text.bubble")
                        .labelStyle(.titleAndIcon)
                        .font(.system(size: 11))
                        .foregroundStyle(metaStyle)
                        .fixedSize()
                }
                if let last = thread.comments.last {
                    Ago(last.createdAt).font(.system(size: 11)).foregroundStyle(metaStyle).fixedSize()
                }
            }
            if let first {
                Text(Markdown.excerpt(first.body))
                    .foregroundStyle(bodyStyle)
                    .lineLimit(1)
            }
        }
        .font(.system(size: 12))
        .help(thread.path)
    }
}

private struct ThreadReader: View {
    let model: PullModel
    let thread: ReviewThread
    let changed: Bool
    /// Of the commit reviewed, if it is among those listed.
    let headline: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if changed {
                    Button {
                        if model.showsCommits, model.file(at: thread.path) == nil { model.showCommits(nil) }
                        model.select(.file(thread.path))
                    } label: {
                        Text(thread.path).lineLimit(1).truncationMode(.middle)
                    }
                    .buttonStyle(.link)
                    .foregroundStyle(.primary)
                    .help("Open in Changes")
                } else {
                    Text(thread.path).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if changed {
                    Button {
                        model.openThread(path: thread.path, id: thread.id)
                    } label: {
                        Label("Show in File", systemImage: "arrow.up.right")
                    }
                    .controlSize(.small)
                }
            }
            .font(.system(size: 12, weight: .medium, design: .monospaced))

            HStack(spacing: 8) {
                if thread.isResolved {
                    Badge(text: "Resolved", color: Color.diffAdd)
                } else {
                    Badge(text: "Open", color: .accentColor)
                }
                if thread.isFileLevel {
                    Text("Whole file")
                } else if thread.line != nil {
                    Text(threadPlace(thread))
                }
                if thread.isOutdated { Badge(text: "Outdated") }
                Text("·").foregroundStyle(.tertiary)
                let sha = Text(thread.reviewedOid.map { String($0.prefix(7)) } ?? "an unknown commit").monospaced()
                Text("From \(thread.comments.first?.author?.login ?? "ghost")’s review of \(sha)")
                    .lineLimit(1)
                    .help(headline ?? "")
                if !changed { Text("The pull request no longer changes this file.").foregroundStyle(.tertiary) }
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)

            if !thread.excerpt.isEmpty {
                ExcerptView(lines: thread.excerpt)
            }
            ThreadCard(thread: thread, model: model, alwaysExpanded: true)
        }
        .frame(maxWidth: 880, alignment: .leading)
        .padding(.horizontal, 32)
        .padding(.top, 24)
        .padding(.bottom, 240)
        .frame(maxWidth: .infinity)
    }
}

/// The lines a conversation was left on, marked at the edge, after a few lines leading up to them.
private struct ExcerptView: View {
    let lines: [ExcerptLine]

    var body: some View {
        // The rows' colors span the box behind the code, which scrolls sideways on its own.
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    row(line)
                }
            }
            .padding(.vertical, 4)
        }
        .background {
            VStack(spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    background(line.kind)
                        .frame(height: 20)
                        .overlay(alignment: .leading) {
                            if line.commented { Color.accentColor.frame(width: 2) }
                        }
                }
            }
            .padding(.vertical, 4)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .font(.system(size: 12, design: .monospaced))
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)) }
        .textSelection(.enabled)
    }

    private func row(_ line: ExcerptLine) -> some View {
        HStack(spacing: 0) {
            Text(line.number.map(String.init) ?? "")
                .foregroundStyle(.tertiary)
                .frame(width: 46, alignment: .trailing)
                .padding(.trailing, 10)
            Text(mark(line.kind))
                .foregroundStyle(.tertiary)
                .frame(width: 14, alignment: .leading)
            Text(line.text)
                .foregroundStyle(line.commented ? .primary : .secondary)
                .fixedSize()
                .padding(.trailing, 16)
        }
        .frame(height: 20)
    }

    private func mark(_ kind: ExcerptLine.Kind) -> String {
        switch kind {
        case .add: "+"
        case .del: "-"
        case .context: " "
        }
    }

    private func background(_ kind: ExcerptLine.Kind) -> Color {
        switch kind {
        case .add: Color(nsColor: Theme.addBackground)
        case .del: Color(nsColor: Theme.delBackground)
        case .context: .clear
        }
    }
}
