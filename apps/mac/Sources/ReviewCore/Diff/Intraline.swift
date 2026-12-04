/// Lines longer than this are not compared: the cost outweighs the benefit.
private let maxLineLength = 2000
/// Hunks with more lines than this on either side are treated as broad rewrites.
private let maxHunkLines = 80
/// Total token cap per side for hunk-level intraline diffing.
private let maxHunkTokens = 6000
/// When more than this share of a line's non-whitespace characters changed,
/// highlighting almost the entire line adds noise rather than clarity.
private let maxChangedRatio = 0.7
/// Maximum occurrence count for a token to serve as a Histogram diff anchor.
private let maxHistogramFrequency = 16
/// Recursion depth guard before falling back to Myers on a sub-slice.
private let maxAnchorDepth = 64

/// Half-open ranges of UTF-16 code units within a line. UTF-16 is used because
/// that is how AppKit addresses text.
public typealias TextRange = Range<Int>

private func isSpace(_ unit: UInt16) -> Bool {
    unit == 0x20 || unit == 0x09 || unit == 0x0B || unit == 0x0C || unit == 0xA0
}

private func isWord(_ unit: UInt16) -> Bool {
    switch unit {
    case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x5F: return true
    // Everything outside ASCII counts as part of a word, which also keeps
    // surrogate pairs together.
    default: return unit > 0x7F && unit != 0xA0
    }
}

private struct HunkToken {
    let row: Int
    let start: Int
    let end: Int
    let isWord: Bool
    let text: [UInt16]
}

/// Tokenizes a block of lines into non-whitespace tokens (words and single punctuation
/// characters), tracking each token's originating row and UTF-16 range.
private func tokenizeHunk(_ lines: [[UInt16]]) -> [HunkToken]? {
    var out: [HunkToken] = []
    for (row, units) in lines.enumerated() {
        if units.count > maxLineLength { continue }
        var i = 0
        while i < units.count {
            if isSpace(units[i]) {
                i += 1
                continue
            }
            var end = i + 1
            let word = isWord(units[i])
            if word {
                while end < units.count, isWord(units[end]) { end += 1 }
            }
            out.append(HunkToken(row: row, start: i, end: end, isWord: word, text: Array(units[i..<end])))
            if out.count > maxHunkTokens { return nil }
            i = end
        }
    }
    return out
}

/// Tokenizes a single line including whitespace runs (used only for pure-whitespace
/// single-line edits where all non-whitespace tokens already matched).
private func tokenizeWithSpace(_ units: ArraySlice<UInt16>) -> [ArraySlice<UInt16>] {
    var out: [ArraySlice<UInt16>] = []
    var i = units.startIndex
    while i < units.endIndex {
        var end = i + 1
        if isWord(units[i]) {
            while end < units.endIndex, isWord(units[end]) { end += 1 }
        } else if isSpace(units[i]) {
            while end < units.endIndex, isSpace(units[end]) { end += 1 }
        }
        out.append(units[i..<end])
        i = end
    }
    return out
}

/// Appends a range, merging it into the previous one when they touch or are
/// separated only by whitespace within `units`.
private func pushMergingWhitespace(_ ranges: inout [TextRange], _ start: Int, _ end: Int, in units: [UInt16]) {
    if let last = ranges.last {
        var onlySpace = last.upperBound <= start
        if onlySpace {
            for pos in last.upperBound..<start {
                if !isSpace(units[pos]) {
                    onlySpace = false
                    break
                }
            }
        }
        if onlySpace {
            ranges[ranges.count - 1] = last.lowerBound..<end
            return
        }
    }
    ranges.append(start..<end)
}

/// Patience + Histogram diff over interned token IDs, falling back to Myers
/// when no low-frequency anchor exists.
private func patienceHistogramDiff(_ old: [[UInt16]], _ new: [[UInt16]]) -> [Edit] {
    var ids: [[UInt16]: Int32] = [:]
    func intern(_ values: [[UInt16]]) -> [Int32] {
        values.map { value in
            if let id = ids[value] { return id }
            let id = Int32(ids.count)
            ids[value] = id
            return id
        }
    }
    let a = intern(old)
    let b = intern(new)

    var edits: [Edit] = []
    func appendEdit(_ edit: Edit) {
        switch (edits.last, edit) {
        case (.equal(let prev), .equal(let count)):
            edits[edits.count - 1] = .equal(prev + count)
        case (.change(let d1, let i1), .change(let d2, let i2)):
            edits[edits.count - 1] = .change(deleted: d1 + d2, inserted: i1 + i2)
        default:
            edits.append(edit)
        }
    }

    func diffSlice(_ aStart: Int, _ aEnd: Int, _ bStart: Int, _ bEnd: Int, depth: Int) {
        var a0 = aStart
        var b0 = bStart
        var a1 = aEnd
        var b1 = bEnd

        // Trim common prefix and suffix.
        var prefix = 0
        while a0 < a1, b0 < b1, a[a0] == b[b0] {
            a0 += 1
            b0 += 1
            prefix += 1
        }
        var suffix = 0
        while a1 > a0, b1 > b0, a[a1 - 1] == b[b1 - 1] {
            a1 -= 1
            b1 -= 1
            suffix += 1
        }

        if prefix > 0 { appendEdit(.equal(prefix)) }

        let lenA = a1 - a0
        let lenB = b1 - b0
        if lenA == 0 || lenB == 0 {
            if lenA + lenB > 0 {
                appendEdit(.change(deleted: lenA, inserted: lenB))
            }
            if suffix > 0 { appendEdit(.equal(suffix)) }
            return
        }

        if depth < maxAnchorDepth {
            // 1. Patience: anchor on tokens occurring exactly once in both slices.
            var countA: [Int32: Int] = [:]
            var posA: [Int32: Int] = [:]
            for i in a0..<a1 {
                let id = a[i]
                let c = (countA[id] ?? 0) + 1
                countA[id] = c
                if c == 1 { posA[id] = i }
            }
            var countB: [Int32: Int] = [:]
            var posB: [Int32: Int] = [:]
            for j in b0..<b1 {
                let id = b[j]
                let c = (countB[id] ?? 0) + 1
                countB[id] = c
                if c == 1 { posB[id] = j }
            }

            var uniquePairs: [(a: Int, b: Int)] = []
            for i in a0..<a1 {
                let id = a[i]
                if countA[id] == 1, countB[id] == 1, let j = posB[id] {
                    uniquePairs.append((i, j))
                }
            }

            if !uniquePairs.isEmpty {
                let anchors = longestIncreasingByB(uniquePairs)
                var curA = a0
                var curB = b0
                for anchor in anchors {
                    diffSlice(curA, anchor.a, curB, anchor.b, depth: depth + 1)
                    appendEdit(.equal(1))
                    curA = anchor.a + 1
                    curB = anchor.b + 1
                }
                diffSlice(curA, a1, curB, b1, depth: depth + 1)
                if suffix > 0 { appendEdit(.equal(suffix)) }
                return
            }

            // 2. Histogram: anchor on the longest contiguous run containing a low-frequency common token.
            var bestRunA = 0
            var bestRunB = 0
            var bestRunLen = 0
            var bestFreq = Int.max

            var positionsInB: [Int32: [Int]] = [:]
            for j in b0..<b1 {
                let id = b[j]
                guard let cA = countA[id], cA <= maxHistogramFrequency,
                    let cB = countB[id], cB <= maxHistogramFrequency
                else { continue }
                positionsInB[id, default: []].append(j)
            }

            if !positionsInB.isEmpty {
                var i = a0
                while i < a1 {
                    let id = a[i]
                    guard let bList = positionsInB[id] else {
                        i += 1
                        continue
                    }
                    let freq = (countA[id] ?? 0) + (countB[id] ?? 0)
                    var nextI = i + 1
                    for j in bList {
                        var leftA = i
                        var leftB = j
                        while leftA > a0, leftB > b0, a[leftA - 1] == b[leftB - 1] {
                            leftA -= 1
                            leftB -= 1
                        }
                        var rightA = i + 1
                        var rightB = j + 1
                        while rightA < a1, rightB < b1, a[rightA] == b[rightB] {
                            rightA += 1
                            rightB += 1
                        }
                        if rightA > nextI { nextI = rightA }
                        let runLen = rightA - leftA
                        if runLen > bestRunLen || (runLen == bestRunLen && freq < bestFreq) {
                            bestRunLen = runLen
                            bestRunA = leftA
                            bestRunB = leftB
                            bestFreq = freq
                        }
                    }
                    i = nextI
                }

                if bestRunLen > 0 {
                    diffSlice(a0, bestRunA, b0, bestRunB, depth: depth + 1)
                    appendEdit(.equal(bestRunLen))
                    diffSlice(bestRunA + bestRunLen, a1, bestRunB + bestRunLen, b1, depth: depth + 1)
                    if suffix > 0 { appendEdit(.equal(suffix)) }
                    return
                }
            }
        }

        // 3. Fallback: Myers shortest edit script.
        if let myers = diff(Array(a[a0..<a1]), Array(b[b0..<b1])) {
            for edit in myers { appendEdit(edit) }
        } else {
            appendEdit(.change(deleted: lenA, inserted: lenB))
        }
        if suffix > 0 { appendEdit(.equal(suffix)) }
    }

    diffSlice(0, a.count, 0, b.count, depth: 0)
    return edits
}

/// Computes the longest increasing subsequence of pairs ordered by `.a` with strictly increasing `.b`.
private func longestIncreasingByB(_ pairs: [(a: Int, b: Int)]) -> [(a: Int, b: Int)] {
    let n = pairs.count
    var tails: [Int] = []  // indices into `pairs`
    var prev = [Int](repeating: -1, count: n)
    tails.reserveCapacity(n)

    for i in 0..<n {
        let target = pairs[i].b
        var lo = 0
        var hi = tails.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if pairs[tails[mid]].b < target {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        if lo > 0 { prev[i] = tails[lo - 1] }
        if lo == tails.count {
            tails.append(i)
        } else {
            tails[lo] = i
        }
    }

    var result: [(a: Int, b: Int)] = []
    var idx = tails.last ?? -1
    while idx >= 0 {
        result.append(pairs[idx])
        idx = prev[idx]
    }
    return result.reversed()
}

/// Converts per-token matched flags into cleaned per-line highlight ranges,
/// suppressing noisy lines that are completely rewritten or share only stray punctuation.
private func buildLineRanges(
    lines: [[UInt16]],
    tokens: [HunkToken],
    matched: [Bool]
) -> [[TextRange]] {
    var result = Array(repeating: [TextRange](), count: lines.count)
    var tokenIndex = 0
    for row in 0..<lines.count {
        let rowStart = tokenIndex
        while tokenIndex < tokens.count, tokens[tokenIndex].row == row {
            tokenIndex += 1
        }
        let rowEnd = tokenIndex
        if rowStart == rowEnd { continue }

        var matchedCount = 0
        var unmatchedCount = 0
        var bodyChars = 0
        var changedChars = 0
        var matchedWordChars = 0

        for idx in rowStart..<rowEnd {
            let tok = tokens[idx]
            let len = tok.end - tok.start
            bodyChars += len
            if matched[idx] {
                matchedCount += 1
                if tok.isWord { matchedWordChars += len }
            } else {
                unmatchedCount += 1
                changedChars += len
            }
        }

        // Skip lines that are completely unchanged or completely added/deleted.
        if unmatchedCount == 0 || matchedCount == 0 { continue }
        // Skip lines whose only matches are stray punctuation (e.g. a lone `;` or `)`).
        if matchedWordChars == 0 && changedChars > 2 { continue }
        // Skip lines that are mostly rewritten.
        if bodyChars > 0 && Double(changedChars) / Double(bodyChars) > maxChangedRatio { continue }

        var ranges: [TextRange] = []
        let units = lines[row]
        for idx in rowStart..<rowEnd where !matched[idx] {
            let tok = tokens[idx]
            pushMergingWhitespace(&ranges, tok.start, tok.end, in: units)
        }
        result[row] = ranges
    }
    return result
}

/// Single-line whitespace-inclusive diff used only when all non-whitespace tokens matched.
private func singleLineWhitespaceRanges(_ old: [UInt16], _ new: [UInt16]) -> (old: [TextRange], new: [TextRange])? {
    let oldIndent = old.prefix(while: isSpace).count
    let newIndent = new.prefix(while: isSpace).count
    var oldRanges: [TextRange] = []
    var newRanges: [TextRange] = []
    if old[..<oldIndent] != new[..<newIndent] {
        if oldIndent > 0 { oldRanges.append(0..<oldIndent) }
        if newIndent > 0 { newRanges.append(0..<newIndent) }
    }
    if old[oldIndent...] == new[newIndent...] {
        return (oldRanges.isEmpty && newRanges.isEmpty) ? nil : (oldRanges, newRanges)
    }

    let oldTokens = tokenizeWithSpace(old[oldIndent...])
    let newTokens = tokenizeWithSpace(new[newIndent...])
    guard let edits = diff(oldTokens.map(Array.init), newTokens.map(Array.init)) else { return nil }

    var oldToken = 0
    var newToken = 0
    var oldPos = oldIndent
    var newPos = newIndent
    for edit in edits {
        switch edit {
        case .equal(let count):
            for _ in 0..<count {
                oldPos += oldTokens[oldToken].count
                newPos += newTokens[newToken].count
                oldToken += 1
                newToken += 1
            }
        case .change(let deleted, let inserted):
            var length = 0
            for _ in 0..<deleted {
                length += oldTokens[oldToken].count
                oldToken += 1
            }
            if length > 0 { pushMergingWhitespace(&oldRanges, oldPos, oldPos + length, in: old) }
            oldPos += length

            length = 0
            for _ in 0..<inserted {
                length += newTokens[newToken].count
                newToken += 1
            }
            if length > 0 { pushMergingWhitespace(&newRanges, newPos, newPos + length, in: new) }
            newPos += length
        }
    }
    return (oldRanges.isEmpty && newRanges.isEmpty) ? nil : (oldRanges, newRanges)
}

/// Slides pure insertions and pure deletions within ambiguous equal runs so change
/// boundaries align with line starts and line ends (similar to Git's diff slider heuristic).
private func alignEditsToLineBoundaries(
    _ rawEdits: [Edit],
    oldTokens: [HunkToken],
    newTokens: [HunkToken]
) -> [Edit] {
    var edits = rawEdits
    func scoreSpan(_ start: Int, len: Int, in tokens: [HunkToken]) -> Int {
        let end = start + len
        var score = 0
        if start == 0 || tokens[start].row != tokens[start - 1].row { score += 4 }
        if end == tokens.count || tokens[end].row != tokens[end - 1].row { score += 4 }
        let rowSpan = tokens[end - 1].row - tokens[start].row
        score -= rowSpan * 2
        return score
    }

    var oi = 0
    var ni = 0
    var idx = 0
    while idx < edits.count {
        switch edits[idx] {
        case .equal(let count):
            oi += count
            ni += count
        case .change(let deleted, let inserted):
            let prevEqual: Int
            if idx > 0, case .equal(let c) = edits[idx - 1] { prevEqual = c } else { prevEqual = 0 }
            let nextEqual: Int
            if idx + 1 < edits.count, case .equal(let c) = edits[idx + 1] { nextEqual = c } else { nextEqual = 0 }

            if deleted == 0, inserted > 0, prevEqual + nextEqual > 0 {
                var minS = ni
                while ni - minS < prevEqual, newTokens[minS - 1].text == newTokens[minS + inserted - 1].text {
                    minS -= 1
                }
                var maxS = ni
                while maxS - ni < nextEqual, newTokens[maxS].text == newTokens[maxS + inserted].text {
                    maxS += 1
                }
                if minS < maxS {
                    var bestS = ni
                    var bestScore = scoreSpan(ni, len: inserted, in: newTokens)
                    for s in minS...maxS {
                        let sc = scoreSpan(s, len: inserted, in: newTokens)
                        if sc > bestScore {
                            bestScore = sc
                            bestS = s
                        }
                    }
                    let shift = bestS - ni
                    if shift != 0 {
                        if idx > 0, case .equal(let c) = edits[idx - 1] {
                            edits[idx - 1] = .equal(c + shift)
                        } else if shift > 0 {
                            edits.insert(.equal(shift), at: idx)
                            idx += 1
                        }
                        if idx + 1 < edits.count, case .equal(let c) = edits[idx + 1] {
                            edits[idx + 1] = .equal(c - shift)
                        } else if shift < 0 {
                            edits.insert(.equal(-shift), at: idx + 1)
                        }
                        oi += shift
                        ni = bestS
                    }
                }
            } else if inserted == 0, deleted > 0, prevEqual + nextEqual > 0 {
                var minS = oi
                while oi - minS < prevEqual, oldTokens[minS - 1].text == oldTokens[minS + deleted - 1].text {
                    minS -= 1
                }
                var maxS = oi
                while maxS - oi < nextEqual, oldTokens[maxS].text == oldTokens[maxS + deleted].text {
                    maxS += 1
                }
                if minS < maxS {
                    var bestS = oi
                    var bestScore = scoreSpan(oi, len: deleted, in: oldTokens)
                    for s in minS...maxS {
                        let sc = scoreSpan(s, len: deleted, in: oldTokens)
                        if sc > bestScore {
                            bestScore = sc
                            bestS = s
                        }
                    }
                    let shift = bestS - oi
                    if shift != 0 {
                        if idx > 0, case .equal(let c) = edits[idx - 1] {
                            edits[idx - 1] = .equal(c + shift)
                        } else if shift > 0 {
                            edits.insert(.equal(shift), at: idx)
                            idx += 1
                        }
                        if idx + 1 < edits.count, case .equal(let c) = edits[idx + 1] {
                            edits[idx + 1] = .equal(c - shift)
                        } else if shift < 0 {
                            edits.insert(.equal(-shift), at: idx + 1)
                        }
                        oi = bestS
                        ni += shift
                    }
                }
            }
            oi += deleted
            ni += inserted
        }
        idx += 1
    }
    return edits
}

/// Finds the parts of deleted and added lines within one contiguous hunk that actually
/// changed, using hunk-level Patience/Histogram token diffing so unchanged words that
/// shifted lines or wrapped across lines are not falsely highlighted.
public func intralineHunkRanges(_ oldLines: [String], _ newLines: [String]) -> (old: [[TextRange]], new: [[TextRange]]) {
    let emptyOld = Array(repeating: [TextRange](), count: oldLines.count)
    let emptyNew = Array(repeating: [TextRange](), count: newLines.count)
    guard !oldLines.isEmpty, !newLines.isEmpty,
        oldLines.count <= maxHunkLines, newLines.count <= maxHunkLines
    else {
        return (emptyOld, emptyNew)
    }

    let oldUnits = oldLines.map { Array($0.utf16) }
    let newUnits = newLines.map { Array($0.utf16) }

    // Fast path for a 1-to-1 line replacement where only whitespace/indentation changed.
    if oldUnits.count == 1, newUnits.count == 1 {
        let old = oldUnits[0]
        let new = newUnits[0]
        if old == new || old.count > maxLineLength || new.count > maxLineLength {
            return (emptyOld, emptyNew)
        }
        let oldIndent = old.prefix(while: isSpace).count
        let newIndent = new.prefix(while: isSpace).count
        if old[oldIndent...] == new[newIndent...] {
            let ws = singleLineWhitespaceRanges(old, new)
            return ([ws?.old ?? []], [ws?.new ?? []])
        }
    }

    guard let oldTokens = tokenizeHunk(oldUnits),
        let newTokens = tokenizeHunk(newUnits)
    else {
        return (emptyOld, emptyNew)
    }

    let rawEdits = patienceHistogramDiff(oldTokens.map(\.text), newTokens.map(\.text))
    let edits = alignEditsToLineBoundaries(rawEdits, oldTokens: oldTokens, newTokens: newTokens)

    var oldMatched = [Bool](repeating: false, count: oldTokens.count)
    var newMatched = [Bool](repeating: false, count: newTokens.count)
    var oi = 0
    var ni = 0
    for edit in edits {
        switch edit {
        case .equal(let count):
            for _ in 0..<count {
                oldMatched[oi] = true
                newMatched[ni] = true
                oi += 1
                ni += 1
            }
        case .change(let deleted, let inserted):
            oi += deleted
            ni += inserted
        }
    }

    let oldRanges = buildLineRanges(lines: oldUnits, tokens: oldTokens, matched: oldMatched)
    let newRanges = buildLineRanges(lines: newUnits, tokens: newTokens, matched: newMatched)

    // For a single-line hunk where every non-whitespace token matched, highlight whitespace edits.
    if oldUnits.count == 1, newUnits.count == 1,
        oldRanges[0].isEmpty, newRanges[0].isEmpty,
        oldMatched.allSatisfy({ $0 }), newMatched.allSatisfy({ $0 }),
        let ws = singleLineWhitespaceRanges(oldUnits[0], newUnits[0])
    {
        return ([ws.old], [ws.new])
    }

    return (oldRanges, newRanges)
}

/// Finds the parts of a single replaced line that actually changed, by word.
/// Returns nil when the lines are too long or too different to compare usefully.
public func intralineRanges(_ oldText: String, _ newText: String) -> (old: [TextRange], new: [TextRange])? {
    if oldText == newText { return nil }
    let hunk = intralineHunkRanges([oldText], [newText])
    if hunk.old[0].isEmpty && hunk.new[0].isEmpty { return nil }
    return (hunk.old[0], hunk.new[0])
}
