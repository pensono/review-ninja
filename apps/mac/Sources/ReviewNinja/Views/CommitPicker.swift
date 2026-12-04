import AppKit
import ReviewCore
import SwiftUI

/// Chooses which changes are shown: a preset, pushed commits, local commits not yet pushed, or uncommitted changes
/// (with a staged / unstaged breakdown).
struct CommitPicker: View {
    let model: PullModel
    @State private var open = false
    @State private var anchor: Int?
    @State private var turnAnchor: Int?
    @State private var showAllTurns = false

    private var commits: [PullCommit] { model.pickableCommits }
    private var turns: [CursorTurn] { model.pickableTurns }
    private var localCount: Int { commits.filter(\.isLocalChange).count }
    private var firstLocal: Int { commits.count - localCount }
    private var stagedIndex: Int? { commits.firstIndex { $0.oid == PullCommit.staged } }
    private var unstagedIndex: Int? { commits.firstIndex { $0.oid == PullCommit.unstaged } }
    private var unpushedRange: Range<Int>? {
        guard let start = model.unpushedFrom, start < firstLocal else { return nil }
        return start..<firstLocal
    }
    private var pushedEnd: Int { unpushedRange?.lowerBound ?? firstLocal }
    private var reviewedIndex: Int? {
        guard !model.isSession, let oid = model.detail?.viewerReviewedOid else { return nil }
        return commits[0..<pushedEnd].firstIndex { $0.oid == oid }
    }

    var body: some View {
        let range = model.pickedRange
        let turnRange = model.pickedTurnRange
        let preset = model.preset
        Button { open.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: turnRange != nil ? "sparkles" : "smallcircle.filled.circle")
                    .foregroundStyle(.tertiary)
                    .frame(width: 14)
                Text(buttonLabel(range: range, turnRange: turnRange, preset: preset))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if let summary = summary(range, turnRange: turnRange) {
                    Text(summary)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .fixedSize()
                }
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9)).foregroundStyle(.tertiary)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                preset == .all ? Color.primary.opacity(0.05) : Color.accentColor.opacity(0.12),
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Choose which changes to show")
        .popover(isPresented: $open, arrowEdge: .bottom) { list(range, turnRange: turnRange, preset: preset) }
        .onChange(of: open) { _, isOpen in
            if isOpen {
                showAllTurns = model.pickedTurnRange.map { $0.from < model.unpushedTurnsFrom } ?? false
            }
        }
    }

    private func buttonLabel(range: CommitRange?, turnRange: TurnRange?, preset: ChangePreset?) -> String {
        if let turnRange { return turnRangeLabel(turns, turnRange) }
        if model.isUncommittedSelected { return "Uncommitted" }
        if let preset { return model.label(for: preset) }
        guard let range else { return ChangePreset.all.label }
        if range.count == 1, range.from == stagedIndex { return "Staged" }
        if range.count == 1, range.from == unstagedIndex { return "Unstaged" }
        if let unpushed = unpushedRange, range.from == unpushed.lowerBound, range.to == unpushed.upperBound - 1,
            unpushed.count > 1
        {
            return "Not yet pushed (\(unpushed.count))"
        }
        return rangeLabel(commits, range)
    }

    /// How many of the commits or turns are picked, leaving out what is staged and what is not.
    private func summary(_ range: CommitRange?, turnRange: TurnRange?) -> String? {
        if let turnRange, !turns.isEmpty {
            return "\(turnRange.count) of \(turns.count)"
        }
        guard let range else { return nil }
        let picked = commits[range.from...range.to].filter { !$0.isLocalChange }.count
        return picked > 0 ? "\(picked) of \(model.pickableTotal - localCount)" : nil
    }

    private func list(_ range: CommitRange?, turnRange: TurnRange?, preset: ChangePreset?) -> some View {
        let hasPushed = pushedEnd > 0
        let hasUnpushed = unpushedRange != nil
        let hasUncommitted = stagedIndex != nil && unstagedIndex != nil
        return VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.presets, id: \.self) { option in
                        let reason = model.unavailability(of: option)
                        row(selected: preset == option) {
                            guard reason == nil else { return }
                            anchor = nil
                            turnAnchor = nil
                            model.choosePreset(option)
                            open = false
                        } content: {
                            Text(model.label(for: option))
                                .fontWeight(.medium)
                                .foregroundStyle(reason == nil ? .primary : .tertiary)
                                .fixedSize()
                            Text(model.help(for: option))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .help(model.help(for: option))
                    }

                    if hasPushed {
                        Divider().padding(.horizontal, 8).padding(.vertical, 4)
                        if hasUnpushed || hasUncommitted || !turns.isEmpty {
                            sectionHeader(model.isSession ? "Pushed" : "In pull request", count: pushedEnd)
                        }
                        if firstLocal < model.pickableTotal - localCount {
                            caption("Only the latest \(firstLocal) commits can be chosen.")
                        }
                        let reviewed = reviewedIndex
                        ForEach(0..<pushedEnd, id: \.self) { index in
                            commitRow(index: index, commit: commits[index], range: range, reviewedIndex: reviewed)
                            if index == reviewed {
                                lastReviewedMarker(hasNewer: index + 1 < pushedEnd)
                            }
                        }
                    }

                    if let unpushed = unpushedRange {
                        Divider().padding(.horizontal, 8).padding(.vertical, 4)
                        sectionHeader(
                            "Not yet pushed",
                            count: unpushed.count,
                            actionTitle: unpushed.count > 1 ? "Select all" : nil,
                            action: {
                                anchor = unpushed.lowerBound
                                turnAnchor = nil
                                model.pickRange(CommitRange(from: unpushed.lowerBound, to: unpushed.upperBound - 1))
                                open = false
                            }
                        )
                        ForEach(unpushed, id: \.self) { index in
                            commitRow(index: index, commit: commits[index], range: range)
                        }
                    }

                    let unpushedTurnsStart = model.unpushedTurnsFrom
                    let earlierTurnsCount = unpushedTurnsStart
                    let unpushedTurnsCount = turns.count - unpushedTurnsStart

                    if hasUncommitted || unpushedTurnsCount > 0 {
                        Divider().padding(.horizontal, 8).padding(.vertical, 4)
                        sectionHeader("Local session")
                        if let stagedIdx = stagedIndex, let unstagedIdx = unstagedIndex {
                            uncommittedSection(range: range, stagedIndex: stagedIdx, unstagedIndex: unstagedIdx)
                        }
                        if unpushedTurnsCount > 0 {
                            unpushedTurnsSection(
                                start: unpushedTurnsStart,
                                turnRange: turnRange,
                                hasUncommitted: hasUncommitted
                            )
                        }
                    }

                    if earlierTurnsCount > 0 {
                        Divider().padding(.horizontal, 8).padding(.vertical, 4)
                        earlierTurnsToggleRow(count: earlierTurnsCount)
                        if showAllTurns {
                            ForEach(0..<earlierTurnsCount, id: \.self) { index in
                                turnRow(index: index, turn: turns[index], range: turnRange, splitAt: unpushedTurnsStart)
                            }
                        }
                    }

                    if let note = model.pendingNote {
                        Divider().padding(.horizontal, 8).padding(.vertical, 4)
                        caption(note).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.leading, 8)
                .padding(.trailing, 6)
                .padding(.bottom, 2)
            }
            .padding(.top, 8)
            .padding(.bottom, 4)
            .padding(.trailing, 4)
            .frame(maxHeight: 440)
            if !commits.isEmpty || !turns.isEmpty {
                Divider()
                Text("Click to view changes. Shift-click another row to select a range.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
            }
        }
        .font(.system(size: 13))
        .frame(width: 468)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func unpushedTurnsSection(start: Int, turnRange: TurnRange?, hasUncommitted: Bool) -> some View {
        let count = turns.count - start
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "sparkles")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                Text("Cursor turns")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Text("\(count)")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.07), in: Capsule())
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 8)
            .padding(.top, hasUncommitted ? 6 : 2)
            .padding(.bottom, 3)

            ForEach(start..<turns.count, id: \.self) { index in
                turnRow(index: index, turn: turns[index], range: turnRange, splitAt: start)
            }
        }
    }

    private func earlierTurnsToggleRow(count: Int) -> some View {
        row(selected: false) {
            showAllTurns.toggle()
        } content: {
            Text(showAllTurns ? "Hide Cursor Turns" : "Show Cursor Turns")
                .fontWeight(.medium)
            Spacer(minLength: 8)
            Text("\(count) \(count == 1 ? "turn" : "turns")")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    @ViewBuilder
    private func turnRow(index: Int, turn: CursorTurn, range: TurnRange?, splitAt: Int) -> some View {
        let selected = range.map { index >= $0.from && index <= $0.to } ?? false
        let splitAbove = splitAt > 0 && index == splitAt
        let splitBelow = splitAt > 0 && index == splitAt - 1
        row(
            selected: selected,
            top: index == range?.from || splitAbove,
            bottom: index == range?.to || splitBelow
        ) {
            pickTurn(index, extend: NSEvent.modifierFlags.contains(.shift))
        } content: {
            Text("#\(turn.number)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .fixedSize()
            Text(turn.headline)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            countBadge(turn.changedFiles, emptyLabel: "0 files")
            if turn.date > .distantPast {
                Ago(turn.date, phrase: true)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .fixedSize()
            }
        }
        .help(turn.headline)
    }

    @ViewBuilder
    private func commitRow(
        index: Int, commit: PullCommit, range: CommitRange?, reviewedIndex: Int? = nil
    ) -> some View {
        let selected = range.map { index >= $0.from && index <= $0.to } ?? false
        let splitAbove = reviewedIndex.map { index == $0 + 1 } ?? false
        let splitBelow = reviewedIndex == index
        row(
            selected: selected,
            top: index == range?.from || splitAbove,
            bottom: index == range?.to || splitBelow
        ) {
            pick(index, extend: NSEvent.modifierFlags.contains(.shift))
        } content: {
            Text(commit.shortOid)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .fixedSize()
            Avatar(actor: commit.author, size: 14)
            Text(commit.headline)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Ago(commit.date, phrase: true)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .fixedSize()
        }
    }

    @ViewBuilder
    private func lastReviewedMarker(hasNewer: Bool) -> some View {
        let content = HStack(spacing: 6) {
            Rectangle().fill(Color.accentColor.opacity(0.3)).frame(height: 1)
            HStack(spacing: 3) {
                Text("Last reviewed")
                if let reviewedAt = model.detail?.viewerReviewedAt {
                    Ago(reviewedAt, phrase: true)
                }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Color.accentColor)
            .fixedSize()
            Rectangle().fill(Color.accentColor.opacity(0.3)).frame(height: 1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)

        if hasNewer {
            Button {
                anchor = nil
                turnAnchor = nil
                model.choosePreset(.sinceReview)
                open = false
            } label: {
                content.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .help("Show commits since your last review")
        } else {
            content
        }
    }

    @ViewBuilder
    private func uncommittedSection(range: CommitRange?, stagedIndex: Int, unstagedIndex: Int) -> some View {
        let counts = model.uncommittedCounts
        let allUncommitted = model.isUncommittedSelected
        let stagedSelected = !allUncommitted && (range.map { stagedIndex >= $0.from && stagedIndex <= $0.to } ?? false)
        let unstagedSelected = !allUncommitted && (range.map { unstagedIndex >= $0.from && unstagedIndex <= $0.to } ?? false)
        let showBreakdown = (counts?.total ?? 1) > 0 || stagedSelected || unstagedSelected

        row(selected: allUncommitted) {
            let shift = NSEvent.modifierFlags.contains(.shift)
            turnAnchor = nil
            if shift, let anchor {
                model.pickRange(CommitRange(from: anchor, to: unstagedIndex))
            } else {
                anchor = stagedIndex
                model.chooseUncommitted()
                open = false
            }
        } content: {
            Text("Uncommitted").fontWeight(.medium)
            Spacer(minLength: 8)
            if let counts {
                countBadge(counts.total, emptyLabel: "Clean")
            }
        }

        if showBreakdown {
            VStack(alignment: .leading, spacing: 0) {
                row(
                    selected: stagedSelected,
                    top: stagedIndex == range?.from || !unstagedSelected,
                    bottom: stagedIndex == range?.to || !unstagedSelected
                ) {
                    pick(stagedIndex, extend: NSEvent.modifierFlags.contains(.shift))
                } content: {
                    Text("Staged").lineLimit(1)
                    Spacer(minLength: 8)
                    if let counts {
                        countBadge(counts.staged, emptyLabel: "None")
                    }
                }

                row(
                    selected: unstagedSelected,
                    top: unstagedIndex == range?.from || !stagedSelected,
                    bottom: unstagedIndex == range?.to || !stagedSelected
                ) {
                    pick(unstagedIndex, extend: NSEvent.modifierFlags.contains(.shift))
                } content: {
                    Text("Unstaged").lineLimit(1)
                    Spacer(minLength: 8)
                    if let counts {
                        countBadge(counts.unstaged, emptyLabel: "None")
                    }
                }
            }
            .padding(.leading, 14)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(Color.primary.opacity(0.1))
                    .frame(width: 1)
                    .padding(.leading, 8)
                    .padding(.vertical, 4)
            }
        }
    }

    private func sectionHeader(
        _ title: String, count: Int? = nil, actionTitle: String? = nil, action: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            if let count {
                Text("\(count)")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.07), in: Capsule())
            }
            Spacer(minLength: 8)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 3)
        .padding(.bottom, 4)
    }

    private func countBadge(_ count: Int, emptyLabel: String) -> some View {
        Text(count == 0 ? emptyLabel : "\(count) \(count == 1 ? "file" : "files")")
            .font(.system(size: 11))
            .foregroundStyle(count == 0 ? .tertiary : .secondary)
            .monospacedDigit()
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
    }

    /// A run of selected rows reads as one block, rounded only at its ends.
    private func row(
        selected: Bool, top: Bool = true, bottom: Bool = true, action: @escaping () -> Void,
        @ViewBuilder content: () -> some View
    ) -> some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: top ? 6 : 0, bottomLeadingRadius: bottom ? 6 : 0, bottomTrailingRadius: bottom ? 6 : 0,
            topTrailingRadius: top ? 6 : 0)
        return Button(action: action) {
            HStack(spacing: 8, content: content)
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(selected ? Color.accentColor.opacity(0.15) : .clear, in: shape)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func pick(_ index: Int, extend: Bool) {
        turnAnchor = nil
        if extend, let anchor {
            model.pickRange(CommitRange(from: anchor, to: index))
        } else {
            anchor = index
            model.pickRange(CommitRange(from: index, to: index))
        }
    }

    private func pickTurn(_ index: Int, extend: Bool) {
        anchor = nil
        if extend, let turnAnchor {
            model.pickTurnRange(TurnRange(from: turnAnchor, to: index))
        } else {
            turnAnchor = index
            model.pickTurnRange(TurnRange(from: index, to: index))
        }
    }
}
