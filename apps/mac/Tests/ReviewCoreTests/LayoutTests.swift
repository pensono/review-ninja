import Testing

@testable import ReviewCore

/// A 30-line file where line 10 is replaced and two lines are added after line 20.
private func sampleDiff() -> FileDiff {
    let base = (1...30).map { "line \($0)" }
    var head = base
    head[9] = "TEN"
    head.insert(contentsOf: ["new a", "new b"], at: 20)
    return buildFileDiff(
        status: "modified", patch: nil, headText: head.joined(separator: "\n"), baseText: base.joined(separator: "\n"))!
}

private func describe(_ item: DisplayItem) -> String {
    switch item {
    case .line(let cell):
        let kind = cell.row.kind == .add ? "add" : cell.row.kind == .del ? "del" : "context"
        return "\(kind):\(cell.row.text)"
    case .pair(let left, let right):
        return "\(left?.row.text ?? "∅") | \(right?.row.text ?? "∅")"
    case .fold(_, let count):
        return "fold(\(count))"
    case .gap(_, let count):
        return "gap(\(count.map(String.init) ?? "nil"))"
    case .thread(let thread, _):
        return "thread:\(thread.id)"
    case .composer:
        return "composer"
    }
}

@Suite struct LayoutTests {
    @Test func showsEveryRowOfTheFileInUnifiedMode() {
        let layout = buildLayout(diff: sampleDiff(), mode: .unified, collapseUnchanged: false)
        // 30 base lines + 1 extra row for the replaced line + 2 added lines.
        #expect(layout.items.count == 33)
        #expect(layout.changeItems.map { describe(layout.items[$0]) } == ["del:line 10", "add:new a"])
    }

    @Test func pairsDeletionsWithAdditionsInSplitMode() {
        let layout = buildLayout(diff: sampleDiff(), mode: .split, collapseUnchanged: false)
        #expect(layout.items.count == 32)
        #expect(describe(layout.items[9]) == "line 10 | TEN")
        #expect(describe(layout.items[20]) == "∅ | new a")
        #expect(describe(layout.items[0]) == "line 1 | line 1")
        #expect(layout.changeItems == [9, 20])
        // Both halves of a pair resolve to the same item.
        #expect(layout.rowToItem[9] == 9)
        #expect(layout.rowToItem[10] == 9)
    }

    @Test func foldsUnchangedRunsKeepingContextAroundChanges() {
        let layout = buildLayout(diff: sampleDiff(), mode: .unified, collapseUnchanged: true)
        #expect(
            layout.items.map(describe) == [
                "fold(6)", "context:line 7", "context:line 8", "context:line 9", "del:line 10", "add:TEN",
                "context:line 11", "context:line 12", "context:line 13", "fold(4)", "context:line 18",
                "context:line 19", "context:line 20", "add:new a", "add:new b", "context:line 21", "context:line 22",
                "context:line 23", "fold(7)",
            ])
    }

    @Test func expandsAFoldCompletely() throws {
        let collapsed = buildLayout(diff: sampleDiff(), mode: .unified, collapseUnchanged: true)
        guard case .fold(let id, _) = collapsed.items[0] else {
            Issue.record("expected a fold")
            return
        }
        let layout = buildLayout(diff: sampleDiff(), mode: .unified, collapseUnchanged: true, expandedFolds: [id])
        #expect(
            layout.items.prefix(7).map(describe) == [
                "context:line 1", "context:line 2", "context:line 3", "context:line 4", "context:line 5",
                "context:line 6", "context:line 7",
            ])
        let folds = layout.items.filter { if case .fold = $0 { true } else { false } }
        #expect(folds.count == 2)
    }

    @Test func leavesShortUnchangedRunsUnfolded() throws {
        let diff = try #require(
            buildFileDiff(
                status: "modified", patch: nil,
                headText: ["A", "2", "3", "4", "5", "6", "7", "8", "9", "J"].joined(separator: "\n"),
                baseText: ["1", "2", "3", "4", "5", "6", "7", "8", "9", "10"].joined(separator: "\n")))
        // Lines 2-9 minus three lines of context on each side leaves 2: too few to fold.
        let layout = buildLayout(diff: diff, mode: .unified, collapseUnchanged: true)
        #expect(!layout.items.contains { if case .fold = $0 { true } else { false } })
    }

    @Test func placesThreadsAfterTheirLineAndKeepsThatLineOutOfFolds() throws {
        let threads = [
            ReviewThread(id: "right", path: "file.ts", line: 28, side: .right),
            ReviewThread(id: "left", path: "file.ts", line: 10, side: .left),
            ReviewThread(id: "outdated", path: "file.ts", line: nil, isOutdated: true),
            ReviewThread(id: "file", path: "file.ts", line: nil, isFileLevel: true),
        ]
        let layout = buildLayout(diff: sampleDiff(), mode: .unified, collapseUnchanged: true, threads: threads)
        let described = layout.items.map(describe)

        let del = try #require(described.firstIndex(of: "del:line 10"))
        #expect(Array(described[del...(del + 2)]) == ["del:line 10", "thread:left", "add:TEN"])
        // New line 28 is base line 26.
        let anchor = try #require(described.firstIndex(of: "context:line 26"))
        #expect(
            Array(described[anchor...]) == [
                "context:line 26", "thread:right", "context:line 27", "context:line 28", "context:line 29",
                // A single leftover line is too short a run to fold.
                "context:line 30",
            ])
        #expect(layout.unanchored.map(\.id) == ["outdated", "file"])
        // Threads without a line lead the list, ahead of any code.
        #expect(Array(described.prefix(2)) == ["thread:outdated", "thread:file"])
    }

    @Test func marksCollapsedThreadsOnTheirLineAndKeepsItOutOfFolds() {
        let threads = [
            ReviewThread(id: "resolved", path: "file.ts", line: 28, side: .right, isResolved: true),
            ReviewThread(id: "open", path: "file.ts", line: 10, side: .left),
        ]
        let layout = buildLayout(
            diff: sampleDiff(), mode: .unified, collapseUnchanged: true, threads: threads,
            collapsedThreads: ["resolved"])
        let described = layout.items.map(describe)
        #expect(!described.contains("thread:resolved"))
        #expect(described.contains("thread:open"))
        // New line 28 is base line 26.
        #expect(described.contains("context:line 26"))
        let row = layout.collapsedThreads.keys.first
        #expect(layout.collapsedThreads.values.flatMap { $0 }.map(\.id) == ["resolved"])
        #expect(row.map { sampleDiff().rows[$0].newLine } == 28)
    }

    @Test func putsAWholeFileComposerFirst() {
        let layout = buildLayout(diff: sampleDiff(), mode: .unified, collapseUnchanged: false, composer: .file)
        #expect(describe(layout.items[0]) == "composer")
        #expect(describe(layout.items[layout.changeItems[0]]) == "del:line 10")
    }

    @Test func placesTheComposerUnderTheLastLineOfItsRange() {
        let layout = buildLayout(
            diff: sampleDiff(), mode: .unified, collapseUnchanged: false,
            composer: .line(ComposerAnchor(rowIndex: 10, startRowIndex: 9, side: .right)))
        #expect(describe(layout.items[10]) == "add:TEN")
        #expect(describe(layout.items[11]) == "composer")
    }

    @Test func marksUnknownStretchesWhenOnlyHunksAreAvailable() throws {
        let diff = try #require(
            buildFileDiff(
                status: "modified", patch: "@@ -10,7 +10,7 @@\n a\n b\n c\n-d\n+D\n e\n f\n g", headText: nil,
                baseText: nil))
        let layout = buildLayout(diff: diff, mode: .unified, collapseUnchanged: false)
        #expect(describe(layout.items[0]) == "gap(9)")
        #expect(describe(layout.items[layout.items.count - 1]) == "gap(nil)")
    }
}

@Suite struct FileTreeTests {
    private func file(_ path: String) -> ChangedFile {
        ChangedFile(path: path, status: "modified")
    }

    @Test func putsDirectoriesFirstAndCollapsesSingleChildChains() {
        let tree = buildTree([
            file("README.md"), file("src/lib/diff/model.ts"), file("src/lib/diff/layout.ts"), file("src/app/page.tsx"),
            file("docs/guide/intro.md"),
        ])
        #expect(tree.map(\.name) == ["docs/guide", "src", "README.md"])
        let src = tree[1]
        #expect(src.children?.map(\.name) == ["app", "lib/diff"])
        #expect(src.children?[1].children?.map(\.name) == ["layout.ts", "model.ts"])
        #expect(src.children?[1].id == "src/lib/diff")
    }

    @Test func listsFilesInDisplayOrder() {
        let tree = buildTree([file("b.ts"), file("a/z.ts"), file("a/b/c.ts"), file("a10.ts"), file("a2.ts")])
        #expect(filesInTreeOrder(tree).map(\.path) == ["a/b/c.ts", "a/z.ts", "a2.ts", "a10.ts", "b.ts"])
    }

    @Test func fuzzyMatchingPrefersFileNamesAndWordStarts() throws {
        #expect(fuzzyScore("xyz", "src/lib/model.ts") == nil)
        let name = try #require(fuzzyScore("model", "src/lib/model.ts"))
        let scattered = try #require(fuzzyScore("model", "modules/other/delta.ts"))
        #expect(name > scattered)
        #expect(fuzzyScore("", "anything") == 0)
    }

    @Test func mergesUnchangedEntriesWithoutDuplicatingChangedFilesOrCollapsedDirs() {
        let base = buildTree([
            file("src/lib/diff/model.ts"),
            file("src/app/page.tsx"),
        ])
        let merged = withUnchanged(base, entriesByDir: [
            "src": [
                DirectoryEntry(name: "app", path: "src/app", kind: .dir),
                DirectoryEntry(name: "lib", path: "src/lib", kind: .dir),
                DirectoryEntry(name: "utils", path: "src/utils", kind: .dir),
                DirectoryEntry(name: "index.ts", path: "src/index.ts", kind: .file),
            ],
            "src/utils": [
                DirectoryEntry(name: "format.ts", path: "src/utils/format.ts", kind: .file),
            ],
        ])
        let src = merged[0]
        // `lib` is already represented by collapsed `lib/diff`, so it must not be duplicated.
        #expect(src.children?.map(\.name) == ["app", "lib/diff", "utils", "index.ts"])
        #expect(src.children?[0].isUnchanged == false)
        #expect(src.children?[1].isUnchanged == false)
        #expect(src.children?[2].isUnchanged == true)
        #expect(src.children?[2].children?.map(\.path) == ["src/utils/format.ts"])
        #expect(src.children?[3].file?.status == "unchanged")
    }

    @Test func flattensVisibleRowsWithDepthAndSkipsCollapsedSubtrees() {
        let tree = buildTree([
            file(".agents/plugins/marketplace.json"),
            file("plugins/regbase/.codex-plugin/plugin.json"),
            file("plugins/regbase/assets/logo.svg"),
            file("plugins/regbase/cli/.mcp.json"),
            file("plugins/regbase/cli/scripts/build.ts"),
        ])

        let expanded = flattenTree(tree, collapsed: [])
        #expect(
            expanded.map { "\($0.depth):\($0.node.name)" } == [
                "0:.agents/plugins",
                "1:marketplace.json",
                "0:plugins/regbase",
                "1:.codex-plugin",
                "2:plugin.json",
                "1:assets",
                "2:logo.svg",
                "1:cli",
                "2:scripts",
                "3:build.ts",
                "2:.mcp.json",
            ]
        )

        let collapsed = flattenTree(tree, collapsed: ["plugins/regbase/cli"])
        #expect(
            collapsed.map { "\($0.depth):\($0.node.name):\($0.isExpanded)" } == [
                "0:.agents/plugins:true",
                "1:marketplace.json:false",
                "0:plugins/regbase:true",
                "1:.codex-plugin:true",
                "2:plugin.json:false",
                "1:assets:true",
                "2:logo.svg:false",
                "1:cli:false",
            ]
        )
    }
}

@Suite struct PullRefTests {
    @Test func parsesURLsAndShorthand() {
        #expect(
            PullRef(parsing: "https://github.com/vercel/next.js/pull/123/files")
                == PullRef(owner: "vercel", repo: "next.js", number: 123))
        #expect(PullRef(parsing: " acme/web-app#42 ") == PullRef(owner: "acme", repo: "web-app", number: 42))
        #expect(PullRef(parsing: "not a pull request") == nil)
        #expect(PullRef(parsing: "https://github.com/acme/web/issues/3") == nil)
    }
}

@Suite struct FloatingLayoutTests {
    @Test func keepsCodeContiguousWhenFloatingCommentsEnabled() {
        let threads = [
            ReviewThread(id: "open", path: "file.ts", line: 28, startLine: 26, side: .right),
            ReviewThread(id: "resolved", path: "file.ts", line: 10, side: .left, isResolved: true),
            ReviewThread(id: "outdated", path: "file.ts", line: nil, isOutdated: true),
            ReviewThread(id: "file-collapsed", path: "file.ts", line: nil, isFileLevel: true, isResolved: true),
        ]
        let layout = buildLayout(
            diff: sampleDiff(), mode: .unified, collapseUnchanged: true, threads: threads,
            collapsedThreads: ["resolved", "file-collapsed"],
            composer: .line(ComposerAnchor(rowIndex: 10, startRowIndex: 9, side: .right)),
            floatingComments: true)
        let described = layout.items.map(describe)

        // Expanded anchored threads and the composer do not split code lines.
        #expect(!described.contains("thread:open"))
        #expect(!described.contains("thread:outdated"))
        #expect(!described.contains("composer"))
        // Collapsed unanchored threads remain at the top so they can be reopened.
        #expect(described.first == "thread:file-collapsed")
        // Open anchored thread keeps its line unfolded and recorded in openRowThreads & floatingThreads.
        #expect(described.contains("context:line 26"))
        #expect(layout.openRowThreads.values.flatMap { $0 }.map(\.id) == ["open"])
        #expect(layout.collapsedThreads.values.flatMap { $0 }.map(\.id) == ["resolved"])
        #expect(layout.floatingThreads.map(\.thread.id) == ["open", "outdated"])
        #expect(layout.floatingThreads[0].rowIndex != nil)
        #expect(layout.floatingThreads[0].startRowIndex != nil)
        #expect(layout.floatingThreads[1].rowIndex == nil)
        #expect(layout.floatingComposer == .line(ComposerAnchor(rowIndex: 10, startRowIndex: 9, side: .right)))
    }

    @Test func avoidsVerticalOverlapAndComputesConnectors() {
        let placements = layoutFloatingWindows(
            inputs: [
                FloatingWindowInput(id: "a", anchorY: 100, side: .right, height: 140),
                FloatingWindowInput(id: "b", anchorY: 120, side: .right, height: 120),
            ],
            viewportWidth: 1000, mode: .unified, splitX: 500, gutterWidth: 116)
        #expect(placements.count == 2)
        #expect(placements[0].y == 87)
        #expect(placements[1].y >= placements[0].maxY + 12)
        #expect(placements[0].connector != nil)
        #expect(placements[1].connector?.anchor.y == 120)
        #expect(placements[1].connector?.target.y == placements[1].y + 13)
    }

    @Test func placesSplitViewCommentsAcrossTheDividerOnOppositePane() {
        let placements = layoutFloatingWindows(
            inputs: [
                FloatingWindowInput(id: "left", anchorY: 100, side: .left, height: 120),
                FloatingWindowInput(id: "right", anchorY: 100, side: .right, height: 120),
            ],
            viewportWidth: 1200, mode: .split, splitX: 600, gutterWidth: 68)
        let leftSide = placements.first { $0.id == "left" }!
        let rightSide = placements.first { $0.id == "right" }!

        #expect(leftSide.y == 87)
        #expect(rightSide.y == 87)
        // Add-side (.right) comment sits just left of the divider on the remove side.
        #expect(rightSide.x + rightSide.width == 600 - 14)
        #expect(rightSide.connector?.anchor.x == 602)
        #expect(rightSide.connector?.target.x == rightSide.x + rightSide.width)
        // Remove-side (.left) comment sits just right of the divider on the add side.
        #expect(leftSide.x == 600 + 14)
        #expect(leftSide.connector?.anchor.x == 598)
        #expect(leftSide.connector?.target.x == leftSide.x)
    }

    @Test func respectsDraggedOffsetsAndClampsToViewport() {
        let placements = layoutFloatingWindows(
            inputs: [
                FloatingWindowInput(
                    id: "a", anchorY: 200, side: .right, height: 120,
                    dragOffset: FloatingPoint(x: -300, y: 40)),
            ],
            viewportWidth: 1000, mode: .unified, splitX: 500, gutterWidth: 116)
        let first = placements[0]
        #expect(first.isDragged)
        #expect(first.x == first.defaultX - 300)
        #expect(first.y == first.defaultY + 40)
    }
}
