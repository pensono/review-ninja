import ReviewCore
import SwiftUI

struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)) }
    }
}

struct BotStatusIcon: View {
    let status: BotStatus

    var body: some View {
        switch status {
        case .success: Image(systemName: "checkmark").foregroundStyle(Color.diffAdd)
        case .failure: Image(systemName: "xmark").foregroundStyle(Color.diffDel)
        case .warning: Image(systemName: "exclamationmark.triangle").foregroundStyle(Color.warning)
        case .pending: Image(systemName: "circle.dotted").foregroundStyle(Color.warning)
        case .neutral: Image(systemName: "minus").foregroundStyle(.tertiary)
        }
    }
}

extension PullDetail {
    var passingChecks: Int { checks.filter { $0.state == .success }.count }

    /// Red with the failure count if any check failed, a plain amber dot if some are running, else a plain green dot.
    var checksBadge: (tone: BotStatus, count: Int?) {
        let failing = checks.filter { $0.state?.isFailing == true }.count
        if failing > 0 { return (.failure, failing) }
        if checks.contains(where: { $0.state == .pending || $0.state == .expected }) { return (.warning, nil) }
        return (.success, nil)
    }
}

/// The pull request's checks, failing and running ones first since they need attention.
struct ChecksList: View {
    let detail: PullDetail
    var maxHeight: CGFloat = 200

    private var checks: [CheckItem] {
        let rank = { (state: CheckState?) in state?.isFailing == true ? 0 : state == .success ? 2 : 1 }
        return detail.checks.enumerated().sorted { a, b in
            (rank(a.element.state), a.offset) < (rank(b.element.state), b.offset)
        }.map(\.element)
    }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    CheckStateIcon(state: detail.summary.checkState).font(.system(size: 10, weight: .bold))
                    Text("\(detail.passingChecks) of \(detail.checks.count) passing").foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .frame(height: 30)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(checks.enumerated()), id: \.offset) { _, check in
                            row(check)
                        }
                    }
                }
                .frame(maxHeight: maxHeight)
            }
        }
    }

    @ViewBuilder
    private func row(_ check: CheckItem) -> some View {
        let row = HStack(spacing: 8) {
            CheckStateIcon(state: check.state).font(.system(size: 10, weight: .bold)).frame(width: 12)
            Text(check.name).lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 12)
        .frame(height: 26)
        .contentShape(Rectangle())
        if let url = check.url {
            Link(destination: url) { row }.buttonStyle(.plain).handCursor()
        } else {
            row
        }
    }
}

struct BotList: View {
    let bots: [BotSummary]

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(bots.enumerated()), id: \.element.id) { index, bot in
                    if index > 0 { Divider() }
                    row(bot)
                }
            }
        }
    }

    private func row(_ bot: BotSummary) -> some View {
        let identity = HStack(spacing: 6) {
            Avatar(
                actor: Actor(login: bot.name, avatarURL: bot.avatarURL), size: 16, invertsInDark: bot.name == "Codex")
            Text(bot.name).fontWeight(.medium)
            BotStatusIcon(status: bot.status).font(.system(size: 10, weight: .bold))
        }
        .fixedSize()
        // macOS pulls a second word down rather than leave one alone on the last line, which in a narrow column
        // wraps well short of the edge. An invisible word joiner held to the end counts as that word.
        let text = Text(bot.text + "\u{00A0}\u{2060}").foregroundStyle(.secondary).textSelection(.enabled)
        let links = ForEach(bot.links, id: \.url) { link in
            Link(link.label, destination: link.url).lineLimit(1).handCursor()
        }
        let meta = Group {
            Ago(bot.date, phrase: true).foregroundStyle(.tertiary)
            if let url = bot.url {
                Link(destination: url) { Image(systemName: "arrow.up.right.square") }
                    .foregroundStyle(.tertiary)
                    .help("Open the full comment on GitHub")
                    .handCursor()
            }
        }
        // When the row is too narrow for everything on one line, the status and links go under the name,
        // lined up with it.
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    identity
                    text
                }
                .fixedSize()
                Spacer(minLength: 0)
                HStack(spacing: 12) {
                    links
                    meta
                }
                .fixedSize()
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    identity
                    Spacer(minLength: 0)
                    meta
                }
                Group {
                    text.fixedSize(horizontal: false, vertical: true)
                    if !bot.links.isEmpty { FlowRow(spacing: 12, lineSpacing: 4) { links } }
                }
                .padding(.leading, 22)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }
}

/// Automations whose popover links open in the Preview tab by default.
private let previewableBots: Set<String> = ["Supabase", "Vercel"]

/// One automation's summary, as its toolbar button shows it.
struct BotDetail: View {
    let bot: BotSummary
    var onOpenInPreview: ((URL) -> Void)? = nil
    @FocusState private var focusedLink: URL?

    var body: some View {
        // Dated items carry their own times, so the comment's time is shown only without them.
        let linksDated = bot.projects.contains { $0.date != nil } || bot.links.contains { $0.date != nil }
        let logo = BrandLogo.bots[bot.name]
        // The status and links line up with the name, past the logo.
        let indent: CGFloat = logo == nil ? 0 : 22
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    if let logo { logo.fill(.primary).frame(width: 14, height: 14) }
                    Text(bot.name).fontWeight(.medium)
                    Spacer(minLength: 8)
                    if !linksDated {
                        Ago(bot.date, phrase: true).foregroundStyle(.tertiary)
                    }
                    if let url = bot.url {
                        Link(destination: url) { Image(systemName: "arrow.up.right.square") }
                            .foregroundStyle(.secondary)
                            .focusEffectDisabled()
                            .help("Open the full comment on GitHub")
                            .handCursor()
                    }
                }
                Text(bot.text)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, indent)
            }
            if !bot.projects.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(bot.projects.enumerated()), id: \.offset) { _, project in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                BotStatusIcon(status: project.status)
                                    .font(.system(size: 10, weight: .bold))
                                    .frame(width: 12)
                                Text(project.name)
                                    .fontWeight(.medium)
                                    .lineLimit(1)
                                Spacer(minLength: 6)
                                if let date = project.date {
                                    Ago(date, phrase: true).foregroundStyle(.tertiary)
                                }
                            }
                            if project.deploymentURL != nil || project.logsURL != nil {
                                HStack(spacing: 14) {
                                    if let url = project.deploymentURL {
                                        linkControl(
                                            label: "Deployment",
                                            url: url,
                                            browserLabel: "Open \(project.name) deployment in Browser"
                                        )
                                    }
                                    if let url = project.logsURL {
                                        linkControl(
                                            label: "Logs",
                                            url: url,
                                            browserLabel: "Open \(project.name) logs in Browser"
                                        )
                                    }
                                }
                                .padding(.leading, 18)
                            }
                        }
                    }
                }
                .padding(.leading, indent)
            } else if !bot.links.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(bot.links, id: \.url) { link in
                        HStack(spacing: 6) {
                            linkControl(
                                label: link.label,
                                url: link.url,
                                browserLabel: "Open \(link.label) in Browser"
                            )
                            Spacer(minLength: 6)
                            if let date = link.date {
                                Ago(date, phrase: true).foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
                .padding(.leading, indent)
            }
        }
        .font(.system(size: 13))
        .frame(width: 340, alignment: .leading)
        .padding(14)
        .task {
            // The popover's window only becomes key after it appears; focus set before then is dropped.
            try? await Task.sleep(for: .milliseconds(50))
            focusedLink = bot.projects.compactMap { $0.deploymentURL ?? $0.logsURL }.first ?? bot.links.first?.url
        }
    }

    @ViewBuilder
    private func linkControl(label: String, url: URL, browserLabel: String) -> some View {
        if let onOpenInPreview {
            HStack(spacing: 5) {
                Button {
                    onOpenInPreview(url)
                } label: {
                    Text(label)
                        .lineLimit(1)
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .focused($focusedLink, equals: url)
                .help("Open in Preview")
                .handCursor()
                Link(destination: url) {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 11))
                }
                .foregroundStyle(.tertiary)
                .focusEffectDisabled()
                .help("Open in Browser")
                .accessibilityLabel(browserLabel)
                .handCursor()
            }
        } else {
            Link(label, destination: url)
                .lineLimit(1)
                .focused($focusedLink, equals: url)
                .handCursor()
        }
    }
}

/// An item in a synchronously built AppKit context menu.
enum NativeMenuItem {
    case action(title: String, systemImage: String? = nil, action: @MainActor () -> Void)
    case separator
}

private struct NativeContextMenuOverlay: NSViewRepresentable {
    let build: @MainActor () -> [NativeMenuItem]

    func makeNSView(context: Context) -> NativeContextMenuView {
        NativeContextMenuView(build: build)
    }

    func updateNSView(_ nsView: NativeContextMenuView, context: Context) {
        nsView.build = build
    }
}

@MainActor
private final class MenuActionBox: NSObject {
    let action: @MainActor () -> Void

    init(_ action: @escaping @MainActor () -> Void) {
        self.action = action
    }

    @objc func invoke() {
        action()
    }
}

@MainActor
private func buildNativeMenu(from items: [NativeMenuItem]) -> NSMenu? {
    guard !items.isEmpty else { return nil }
    let menu = NSMenu()
    menu.autoenablesItems = false
    for entry in items {
        switch entry {
        case .separator:
            menu.addItem(.separator())
        case .action(let title, let systemImage, let action):
            let box = MenuActionBox(action)
            let item = NSMenuItem(title: title, action: #selector(MenuActionBox.invoke), keyEquivalent: "")
            item.target = box
            item.representedObject = box
            if let systemImage {
                item.image = NSImage(systemSymbolName: systemImage, accessibilityDescription: nil)
            }
            menu.addItem(item)
        }
    }
    return menu
}

private final class NativeContextMenuView: NSView {
    var build: @MainActor () -> [NativeMenuItem]

    init(build: @escaping @MainActor () -> [NativeMenuItem]) {
        self.build = build
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent else { return nil }
        let isContextClick =
            event.type == .rightMouseDown
            || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        guard isContextClick else { return nil }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), let menu = menu(for: event) {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        buildNativeMenu(from: build())
    }
}

/// Shared non-observable registry backing a single AppKit context-menu host view for a scrollable container,
/// avoiding mounting one `NSViewRepresentable` per row inside a `ScrollView`.
@MainActor
final class NativeContextMenuRegistry {
    let coordinateSpace = UUID()
    private var frames: [AnyHashable: CGRect] = [:]
    private var builders: [AnyHashable: @MainActor () -> [NativeMenuItem]] = [:]

    func setFrame(_ rect: CGRect, for id: AnyHashable) {
        frames[id] = rect
    }

    func setBuilder(_ build: @escaping @MainActor () -> [NativeMenuItem], for id: AnyHashable) {
        builders[id] = build
    }

    func remove(_ id: AnyHashable) {
        frames.removeValue(forKey: id)
        builders.removeValue(forKey: id)
    }

    func builder(at point: CGPoint) -> (@MainActor () -> [NativeMenuItem])? {
        for (id, frame) in frames where frame.contains(point) {
            if let build = builders[id] { return build }
        }
        return nil
    }
}

private struct NativeContextMenuScopeHost: NSViewRepresentable {
    let registry: NativeContextMenuRegistry

    func makeNSView(context: Context) -> NativeContextMenuScopeView {
        NativeContextMenuScopeView(registry: registry)
    }

    func updateNSView(_ nsView: NativeContextMenuScopeView, context: Context) {
        nsView.registry = registry
    }
}

private final class NativeContextMenuScopeView: NSView {
    var registry: NativeContextMenuRegistry

    init(registry: NativeContextMenuRegistry) {
        self.registry = registry
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent else { return nil }
        let isContextClick =
            event.type == .rightMouseDown
            || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        guard isContextClick else { return nil }
        let local = convert(point, from: superview)
        guard bounds.contains(local), registry.builder(at: local) != nil else { return nil }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), let menu = menu(for: event) {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let local = convert(event.locationInWindow, from: nil)
        guard let build = registry.builder(at: local) else { return nil }
        return buildNativeMenu(from: build())
    }
}

private struct ScopedNativeContextMenuModifier<ID: Hashable>: ViewModifier {
    let registry: NativeContextMenuRegistry
    let id: ID
    let build: @MainActor () -> [NativeMenuItem]

    func body(content: Content) -> some View {
        let _ = registry.setBuilder(build, for: AnyHashable(id))
        content
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(registry.coordinateSpace))
            } action: { rect in
                registry.setFrame(rect, for: AnyHashable(id))
            }
            .onDisappear {
                registry.remove(AnyHashable(id))
            }
    }
}

private struct HandCursor: ViewModifier {
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                guard inside != hovering else { return }
                hovering = inside
                if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
            // A view that goes away under the pointer gets no hover exit, which would leave the hand showing.
            .onDisappear {
                if hovering { NSCursor.pop() }
                hovering = false
            }
    }
}

extension View {
    /// Shows the pointing hand over the view, as over a link in a web page.
    func handCursor() -> some View {
        modifier(HandCursor())
    }

    /// Presents a native AppKit context menu built synchronously on right-click / Control-click, avoiding
    /// SwiftUI's lazy `NSMenuItem.image` population that causes misaligned menu text on macOS 26.
    func nativeContextMenu(_ build: @escaping @MainActor () -> [NativeMenuItem]) -> some View {
        overlay {
            NativeContextMenuOverlay(build: build)
        }
    }

    /// Attaches a single AppKit context-menu host to a scrollable container so descendant rows can register
    /// synchronous menus without mounting an `NSViewRepresentable` on every row.
    func nativeContextMenuScope(_ registry: NativeContextMenuRegistry) -> some View {
        coordinateSpace(name: registry.coordinateSpace)
            .overlay {
                NativeContextMenuScopeHost(registry: registry)
            }
    }

    /// Registers a row's synchronous AppKit context menu with an ancestor `nativeContextMenuScope`.
    func scopedNativeContextMenu<ID: Hashable>(
        in registry: NativeContextMenuRegistry,
        id: ID,
        _ build: @escaping @MainActor () -> [NativeMenuItem]
    ) -> some View {
        modifier(ScopedNativeContextMenuModifier(registry: registry, id: id, build: build))
    }

    /// Marks the view's corner with a colored dot, holding a count when there is one. The corner is that of a box
    /// of one height, so dots line up across icons of different heights.
    func cornerBadge(_ tone: BotStatus?, count: Int? = nil) -> some View {
        frame(height: 16).overlay(alignment: .topTrailing) {
            if let tone {
                let color = tone == .failure ? Color.diffDel : tone == .warning ? Color.warning : Color.diffAdd
                if let count {
                    Text(String(count))
                        .font(.system(size: 9, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 3)
                        .frame(minWidth: 14, minHeight: 14)
                        .background(color, in: Capsule())
                        .fixedSize()
                        .offset(x: 8, y: -6)
                } else {
                    Circle().fill(color).frame(width: 7, height: 7).offset(x: 3, y: -2)
                }
            }
        }
    }
}

/// A toolbar button whose details open in a popover, so the diff stays in view.
private struct StatusItem<Face: View, Details: View>: View {
    let model: PullModel
    let id: String
    let label: String
    let help: String
    @ViewBuilder var face: Face
    @ViewBuilder var details: Details

    var body: some View {
        Button {
            model.statusOpen = model.statusOpen == id ? nil : id
        } label: {
            HStack(spacing: 4) { face }.padding(.horizontal, 2)
        }
        .accessibilityLabel(label)
        .help(help)
        .popover(
            isPresented: Binding(
                get: { model.statusOpen == id },
                set: { if !$0, model.statusOpen == id { model.statusOpen = nil } }
            ),
            arrowEdge: .bottom
        ) { details }
    }
}

/// Toolbar buttons for the checks, the reviews, and each other automation, with their details a click away.
struct StatusItems: View {
    let app: AppModel
    let model: PullModel
    let detail: PullDetail

    private var summaryChecksTone: BotStatus? {
        switch detail.summary.checkState {
        case .success: .success
        case .failure, .error: .failure
        case .pending, .expected: .warning
        case nil: nil
        }
    }

    private var summaryChecksHelp: String {
        switch detail.summary.checkState {
        case .success: "Checks passing"
        case .failure, .error: "Checks failed"
        case .pending, .expected: "Checks running"
        case nil: "Checks"
        }
    }

    var body: some View {
        HStack(spacing: 2) {
            if detail.isPartial {
                if let tone = summaryChecksTone {
                    Image(systemName: "flask")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .cornerBadge(tone, count: nil)
                        .frame(width: 26, height: 22)
                        .help(summaryChecksHelp)
                }
            } else {
                if let stack = detail.stack {
                    StatusItem(
                        model: model,
                        id: PullModel.stackStatus,
                        label: "Stack: pull request \(stack.position) of \(stack.size)",
                        help: "Stack (\(stack.position) of \(stack.size))"
                    ) {
                        Image(systemName: "square.stack.3d.up")
                            .font(.system(size: 13))
                            .foregroundStyle(.primary)
                    } details: {
                        StackPopover(app: app, detail: detail, stack: stack) {
                            model.statusOpen = nil
                        }
                    }
                }
                if !detail.checks.isEmpty {
                    StatusItem(
                        model: model,
                        id: PullModel.checksStatus,
                        label: "Checks: \(detail.passingChecks) of \(detail.checks.count) passing",
                        help: "Checks (I)"
                    ) {
                        Image(systemName: "flask")
                            .font(.system(size: 13))
                            .foregroundStyle(.primary)
                            .cornerBadge(detail.checksBadge.tone, count: detail.checksBadge.count)
                            // Leaves room for the badge, which hangs past the icon's edge.
                            .padding(.trailing, detail.checksBadge.count == nil ? 0 : 6)
                    } details: {
                        ChecksPopover(checks: detail.checks)
                    }
                }
                StatusItem(model: model, id: PullModel.reviewsStatus, label: "Reviews", help: "Reviews") {
                    let featured = detail.featured(rules: app.reviewReadyRules)
                    ReviewFaces(featured: featured).cornerBadge(featured.tone)
                } details: {
                    ReviewsPopover(model: model, detail: detail, rules: app.reviewReadyRules)
                }
                ForEach(detail.bots.filter { !reviewingBots.contains($0.name) }, id: \.name) { bot in
                    StatusItem(model: model, id: bot.name, label: "\(bot.name): \(bot.text)", help: bot.name) {
                        Group {
                            if let logo = BrandLogo.bots[bot.name] {
                                logo.fill(.primary).frame(width: 14, height: 14)
                            } else {
                                Text(bot.name)
                            }
                        }
                        .cornerBadge(bot.status == .failure || bot.status == .warning ? bot.status : nil)
                    } details: {
                        BotDetail(
                            bot: bot,
                            onOpenInPreview: previewableBots.contains(bot.name) ? { model.openInPreview($0) } : nil)
                    }
                }
            }
        }
    }
}

struct StatusPopoverContent: View {
    let app: AppModel
    let model: PullModel
    let detail: PullDetail
    let statusID: String

    var body: some View {
        if statusID == PullModel.stackStatus, let stack = detail.stack {
            StackPopover(app: app, detail: detail, stack: stack) {
                model.statusOpen = nil
            }
        } else if statusID == PullModel.checksStatus {
            ChecksPopover(checks: detail.checks)
        } else if statusID == PullModel.reviewsStatus {
            ReviewsPopover(model: model, detail: detail, rules: app.reviewReadyRules)
        } else if let bot = detail.bots.first(where: { $0.name == statusID }) {
            BotDetail(
                bot: bot,
                onOpenInPreview: previewableBots.contains(bot.name) ? { model.openInPreview($0) } : nil)
        }
    }
}

/// Emoji reaction pills with an optional picker popover to add or toggle reactions.
struct ReactionsBar: View {
    let reactions: [ReactionGroup]
    var canReact: Bool = false
    var showAddButton: Bool = true
    var compact: Bool = false
    var onToggle: ((ReactionContent, Bool) -> Void)? = nil

    var body: some View {
        FlowRow(spacing: compact ? 4 : 6) {
            ForEach(reactions) { group in
                ReactionPill(group: group, canReact: canReact && onToggle != nil, compact: compact) {
                    onToggle?(group.content, !group.viewerHasReacted)
                }
            }
            if canReact, showAddButton, let onToggle {
                AddReactionButton(reactions: reactions, compact: compact, onToggle: onToggle)
            }
        }
    }
}

private struct ReactionPill: View {
    let group: ReactionGroup
    let canReact: Bool
    let compact: Bool
    let action: () -> Void
    @State private var hovering = false
    @State private var anchorView: NSView?
    @State private var tooltipTask: Task<Void, Never>?

    var body: some View {
        let content = HStack(spacing: compact ? 3 : 4) {
            Text(group.content.emoji)
                .font(.system(size: compact ? 11 : 12))
            Text(String(group.count))
                .font(.system(size: compact ? 10.5 : 11.5, weight: group.viewerHasReacted ? .semibold : .medium))
                .monospacedDigit()
                .foregroundStyle(group.viewerHasReacted ? Color.accentColor : Color.secondary)
        }
        .padding(.horizontal, compact ? 6 : 8)
        .frame(height: compact ? 20 : 24)
        .background {
            Capsule().fill(
                group.viewerHasReacted
                    ? Color.accentColor.opacity(hovering && canReact ? 0.18 : 0.12)
                    : (hovering && canReact ? Color.primary.opacity(0.06) : Color.clear))
        }
        .overlay {
            Capsule().strokeBorder(
                group.viewerHasReacted
                    ? Color.accentColor.opacity(0.45)
                    : Color(nsColor: .separatorColor))
        }
        .background(ReactionTooltipAnchor { anchorView = $0 })
        .contentShape(Capsule())

        Group {
            if canReact {
                Button {
                    dismissTooltip()
                    action()
                } label: {
                    content
                }
                .buttonStyle(.plain)
                .handCursor()
            } else {
                content
            }
        }
        .accessibilityLabel("\(group.content.label): \(group.reactorsTooltip)")
        .onHover { inside in
            hovering = inside
            if inside {
                scheduleTooltip()
            } else {
                dismissTooltip()
            }
        }
        .onChange(of: group) { _, updated in
            if hovering {
                showTooltip(for: updated)
            }
        }
        .onDisappear { dismissTooltip() }
    }

    private func scheduleTooltip() {
        tooltipTask?.cancel()
        let snapshot = group
        tooltipTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled, hovering else { return }
            showTooltip(for: snapshot)
        }
    }

    private func showTooltip(for group: ReactionGroup) {
        guard let anchorView, let window = anchorView.window else { return }
        let windowRect = anchorView.convert(anchorView.bounds, to: nil)
        let screenRect = window.convertToScreen(windowRect)
        ReactionTooltipPanel.shared.show(group: group, anchorScreenRect: screenRect, in: window)
    }

    private func dismissTooltip() {
        tooltipTask?.cancel()
        tooltipTask = nil
        ReactionTooltipPanel.shared.hide()
    }
}

private struct ReactionTooltipAnchor: NSViewRepresentable {
    var onAttach: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { onAttach(view) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { onAttach(nsView) }
    }
}

/// Non-activating floating tooltip showing who reacted when hovering a reaction pill.
@MainActor
private final class ReactionTooltipPanel {
    static let shared = ReactionTooltipPanel()

    private var panel: NSPanel?
    private weak var parentWindow: NSWindow?

    private init() {}

    func show(group: ReactionGroup, anchorScreenRect: NSRect, in parent: NSWindow) {
        hide()

        let remaining = max(0, group.count - group.users.count)
        let bubble = VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Text(group.content.emoji)
                    .font(.system(size: 12))
                Text(group.users.isEmpty ? "\(group.content.label) (\(group.count))" : group.content.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            if !group.users.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(group.users, id: \.self) { login in
                        Text(login)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.primary)
                    }
                    if remaining > 0 {
                        Text("and \(remaining) more")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .fixedSize()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
        )

        let content = NSHostingView(rootView: bubble)
        content.sizingOptions = .intrinsicContentSize
        content.layoutSubtreeIfNeeded()
        let fitting = content.fittingSize
        let size = NSSize(width: ceil(fitting.width), height: ceil(fitting.height))
        content.frame = NSRect(origin: .zero, size: size)
        let screenFrame = parent.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero

        var originX = anchorScreenRect.minX
        if screenFrame != .zero {
            originX = min(max(originX, screenFrame.minX + 4), screenFrame.maxX - size.width - 4)
        }
        let gap: CGFloat = 4
        var originY = anchorScreenRect.minY - size.height - gap
        if screenFrame != .zero, originY < screenFrame.minY + 4 {
            originY = min(screenFrame.maxY - size.height - 4, anchorScreenRect.maxY + gap)
        }

        let panel = NSPanel(
            contentRect: NSRect(origin: NSPoint(x: originX, y: originY), size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.collectionBehavior = [.transient, .ignoresCycle]
        panel.contentView = content
        parent.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)

        self.panel = panel
        self.parentWindow = parent
    }

    func hide() {
        if let panel {
            parentWindow?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        panel = nil
        parentWindow = nil
    }
}

struct CommentActionButton: View {
    let symbol: String
    let label: String
    var active = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    var body: some View {
        let highlighted = enabled && (hovering || active)
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(highlighted ? .primary : .secondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .handCursor()
        .accessibilityLabel(label)
        .help(label)
    }
}

/// Small smiley button that opens the 8-emoji GitHub reaction picker popover.
struct AddReactionButton: View {
    let reactions: [ReactionGroup]
    var compact: Bool = false
    var borderless: Bool = false
    var visible: Bool = true
    let onToggle: (ReactionContent, Bool) -> Void
    @State private var picking = false
    @State private var hovering = false

    @ViewBuilder private var trigger: some View {
        if borderless {
            CommentActionButton(symbol: "face.smiling", label: "Add reaction", active: picking) {
                picking.toggle()
            }
        } else {
            Button {
                picking.toggle()
            } label: {
                let buttonSize: CGFloat = compact ? 20 : 24
                let iconSize: CGFloat = compact ? 12 : 14
                Image(systemName: "face.smiling")
                    .resizable()
                    .scaledToFit()
                    .frame(width: iconSize, height: iconSize)
                    .foregroundStyle(hovering || picking ? .primary : .secondary)
                    .frame(width: buttonSize, height: buttonSize)
                    .background {
                        Circle().fill(hovering || picking ? Color.primary.opacity(0.06) : Color.clear)
                    }
                    .overlay {
                        Circle().strokeBorder(Color(nsColor: .separatorColor))
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .handCursor()
            .help("Add reaction")
        }
    }

    var body: some View {
        trigger
            .opacity(visible || picking ? 1 : 0)
            .popover(isPresented: $picking, arrowEdge: .bottom) {
                ReactionPickerPopover(reactions: reactions) { content, reacted in
                    picking = false
                    onToggle(content, reacted)
                }
            }
    }
}

private struct ReactionPickerPopover: View {
    let reactions: [ReactionGroup]
    let onSelect: (ReactionContent, Bool) -> Void
    @State private var hovered: ReactionContent?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(ReactionContent.allCases) { kind in
                let reacted = reactions.contains { $0.content == kind && $0.viewerHasReacted }
                Button {
                    onSelect(kind, !reacted)
                } label: {
                    Text(kind.emoji)
                        .font(.system(size: 15))
                        .frame(width: 28, height: 28)
                        .background {
                            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(
                                reacted
                                    ? Color.accentColor.opacity(0.16)
                                    : (hovered == kind ? Color.primary.opacity(0.08) : Color.clear))
                        }
                        .overlay {
                            if reacted {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(Color.accentColor.opacity(0.45))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { hovered = kind } else if hovered == kind { hovered = nil }
                }
                .handCursor()
                .help(kind.label)
            }
        }
        .padding(6)
    }
}
