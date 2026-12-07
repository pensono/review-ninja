/// Lines longer than this are not compared: the cost outweighs the benefit.
private let maxLineLength = 2000
/// Hunks with more lines than this on either side are treated as broad rewrites.
private let maxHunkLines = 80
/// Maximum non-whitespace characters per side for character-level Myers in a sub-block.
private let maxSubBlockChars = 4000
/// Maximum Myers edit distance for character-level sub-block refinement before falling back to words.
private let maxCharMyersDistance = 600
/// When more than this share of a line's non-whitespace characters changed (outside a
/// mostly-preserved multi-line hunk), highlighting almost the entire line adds noise.
private let maxChangedRatio = 0.7
/// Minimum hunk-level matched character share (across both sides) for a multi-line
/// hunk to be treated as mostly preserved/reflowed rather than a broad rewrite.
private let minReflowMatchedRatio = 0.35
/// Minimum matched word characters required before treating a multi-line hunk as reflowed.
private let minReflowMatchedWordChars = 4
/// Minimum similarity and length ratio for Stage 1 line-level pairing inside a multi-line hunk.
private let minLineAnchorSimilarity = 0.65
private let minLineAnchorLengthRatio = 0.65

/// Half-open ranges of UTF-16 code units within a line. UTF-16 is used because
/// that is how AppKit addresses text.
public typealias TextRange = Range<Int>

private func isSpace(_ unit: UInt16) -> Bool {
    unit == 0x20 || unit == 0x09 || unit == 0x0B || unit == 0x0C || unit == 0xA0
}

private func isWordCodePoint(_ cp: UInt32) -> Bool {
    switch cp {
    case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x5F: return true
    default: return cp > 0x7F && cp != 0xA0
    }
}

private func isUpperASCII(_ cp: UInt32) -> Bool {
    cp >= 0x41 && cp <= 0x5A
}

private func isLowerASCII(_ cp: UInt32) -> Bool {
    cp >= 0x61 && cp <= 0x7A
}

private func isStructuralDelimiter(_ cp: UInt32) -> Bool {
    switch cp {
    // ()[]{},;'"`
    case 0x28, 0x29, 0x5B, 0x5D, 0x7B, 0x7D, 0x2C, 0x3B, 0x27, 0x22, 0x60: return true
    default: return false
    }
}

/// One non-whitespace Unicode scalar (combining UTF-16 surrogate pairs) inside a sub-block.
private struct CharElem {
    let row: Int
    let start: Int
    let end: Int
    let codePoint: UInt32
    let isWord: Bool
    let isDelimiter: Bool
}

/// Extracts non-whitespace Unicode scalars from a range of lines, tracking exact UTF-16 ranges.
private func extractChars(_ lines: [[UInt16]], rowOffset: Int = 0) -> [CharElem] {
    var out: [CharElem] = []
    for (localRow, units) in lines.enumerated() {
        if units.count > maxLineLength { continue }
        let row = rowOffset + localRow
        var i = 0
        while i < units.count {
            let u = units[i]
            if isSpace(u) {
                i += 1
                continue
            }
            var end = i + 1
            var cp = UInt32(u)
            if u >= 0xD800, u <= 0xDBFF, i + 1 < units.count {
                let low = units[i + 1]
                if low >= 0xDC00, low <= 0xDFFF {
                    cp = 0x10000 + ((UInt32(u - 0xD800) << 10) | UInt32(low - 0xDC00))
                    end = i + 2
                }
            }
            out.append(
                CharElem(
                    row: row,
                    start: i,
                    end: end,
                    codePoint: cp,
                    isWord: isWordCodePoint(cp),
                    isDelimiter: isStructuralDelimiter(cp)
                )
            )
            i = end
        }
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

/// Merges adjacent `.equal` and `.change` entries and removes empty edits.
private func normalizeEdits(_ raw: [Edit]) -> [Edit] {
    var out: [Edit] = []
    out.reserveCapacity(raw.count)
    for edit in raw {
        switch edit {
        case .equal(let count) where count <= 0:
            continue
        case .change(let d, let ins) where d == 0 && ins == 0:
            continue
        case .equal(let count):
            if case .equal(let prev) = out.last {
                out[out.count - 1] = .equal(prev + count)
            } else {
                out.append(.equal(count))
            }
        case .change(let d, let ins):
            if case .change(let pd, let pi) = out.last {
                out[out.count - 1] = .change(deleted: pd + d, inserted: pi + ins)
            } else {
                out.append(.change(deleted: d, inserted: ins))
            }
        }
    }
    return out
}

// MARK: - Stage 1: Line-similarity alignment (IntelliJ / VS Code)

private struct LineProfile {
    let nonSpace: [UInt32]
    let tokens: [[UInt32]: Int]
    let tokenCount: Int
    let wordChars: Int
}

private func profileLine(_ units: [UInt16]) -> LineProfile {
    let chars = extractChars([units])
    let nonSpace = chars.map(\.codePoint)
    var tokens: [[UInt32]: Int] = [:]
    var tokenCount = 0
    var wordChars = 0

    var i = 0
    while i < chars.count {
        if chars[i].isWord {
            var end = i + 1
            while end < chars.count, chars[end].isWord, chars[end].start == chars[end - 1].end {
                end += 1
            }
            let word = chars[i..<end].map(\.codePoint)
            tokens[word, default: 0] += 1
            tokenCount += 1
            wordChars += end - i
            i = end
        } else {
            tokens[[chars[i].codePoint], default: 0] += 1
            tokenCount += 1
            i += 1
        }
    }
    return LineProfile(nonSpace: nonSpace, tokens: tokens, tokenCount: tokenCount, wordChars: wordChars)
}

/// Computes weighted line similarity for Stage 1 anchoring.
/// Returns `2.0` for exact whitespace-stripped matches, `dice` for high-similarity pairs, or `0`.
private func lineAnchorWeight(_ a: LineProfile, _ b: LineProfile) -> Double {
    guard !a.nonSpace.isEmpty, !b.nonSpace.isEmpty else { return 0 }
    if a.nonSpace == b.nonSpace { return 2.0 }

    let minLen = min(a.nonSpace.count, b.nonSpace.count)
    let maxLen = max(a.nonSpace.count, b.nonSpace.count)
    guard Double(minLen) / Double(maxLen) >= minLineAnchorLengthRatio else { return 0 }
    guard a.tokenCount > 0, b.tokenCount > 0 else { return 0 }

    var sharedTokens = 0
    var sharedWordChars = 0
    for (tok, countA) in a.tokens {
        guard let countB = b.tokens[tok] else { continue }
        let shared = min(countA, countB)
        sharedTokens += shared
        if let first = tok.first, isWordCodePoint(first) {
            sharedWordChars += shared * tok.count
        }
    }
    guard sharedWordChars >= 3 else { return 0 }
    let dice = Double(sharedTokens * 2) / Double(a.tokenCount + b.tokenCount)
    return dice >= minLineAnchorSimilarity ? dice : 0
}

/// Finds monotonic 1-to-1 line anchors within a multi-line hunk using weighted LCS DP
/// so character diffing runs locally per matched line pair / gap instead of matching
/// across distant unrelated lines.
private func alignHunkLines(_ oldUnits: [[UInt16]], _ newUnits: [[UInt16]]) -> [(old: Int, new: Int)] {
    let n = oldUnits.count
    let m = newUnits.count
    // Skip 1-to-N or N-to-1 blocks so wrapped statements stay together for Stage 2.
    guard n >= 2, m >= 2 else { return [] }

    let oldProfiles = oldUnits.map(profileLine)
    let newProfiles = newUnits.map(profileLine)

    var weights = Array(repeating: Array(repeating: 0.0, count: m), count: n)
    var hasAnyAnchor = false
    for i in 0..<n {
        for j in 0..<m {
            let w = lineAnchorWeight(oldProfiles[i], newProfiles[j])
            if w > 0 {
                weights[i][j] = w
                hasAnyAnchor = true
            }
        }
    }
    guard hasAnyAnchor else { return [] }

    var dp = Array(repeating: Array(repeating: 0.0, count: m + 1), count: n + 1)
    for i in stride(from: n - 1, through: 0, by: -1) {
        for j in stride(from: m - 1, through: 0, by: -1) {
            var best = max(dp[i + 1][j], dp[i][j + 1])
            let w = weights[i][j]
            if w > 0 {
                let matchScore = w + dp[i + 1][j + 1]
                if matchScore > best { best = matchScore }
            }
            dp[i][j] = best
        }
    }

    var anchors: [(old: Int, new: Int)] = []
    var i = 0
    var j = 0
    while i < n, j < m {
        let w = weights[i][j]
        if w > 0, abs(dp[i][j] - (w + dp[i + 1][j + 1])) < 1e-9 {
            anchors.append((i, j))
            i += 1
            j += 1
        } else if dp[i + 1][j] >= dp[i][j + 1] {
            i += 1
        } else {
            j += 1
        }
    }
    return anchors
}

// MARK: - Stage 2: VS Code character-level refinement & heuristic optimizations

/// True when `prev` and `cur` are immediately adjacent on the same line and form a
/// clean camelCase or snake_case sub-word boundary.
private func isSubWordBoundary(prev: CharElem, cur: CharElem, next: CharElem?) -> Bool {
    guard prev.row == cur.row, prev.end == cur.start, prev.isWord, cur.isWord else { return false }
    if prev.codePoint == 0x5F || cur.codePoint == 0x5F { return true }
    if isLowerASCII(prev.codePoint), isUpperASCII(cur.codePoint) { return true }
    if isUpperASCII(prev.codePoint), isUpperASCII(cur.codePoint),
        let next, next.row == cur.row, cur.end == next.start, isLowerASCII(next.codePoint)
    {
        return true
    }
    return false
}

/// True when two consecutive `CharElem`s sit side-by-side inside the same word with no space between them.
private func touchesSameWord(_ a: CharElem, _ b: CharElem) -> Bool {
    a.row == b.row && a.end == b.start && a.isWord && b.isWord
}

/// Pass A (VS Code `optimizeSequenceDiffs`): slides pure insertions and pure deletions
/// within ambiguous equal runs so change boundaries land on line, word, or camelCase boundaries.
private func shiftEditsToBetterBoundaries(
    _ rawEdits: [Edit],
    oldChars: [CharElem],
    newChars: [CharElem]
) -> [Edit] {
    var edits = rawEdits

    func boundaryScore(at index: Int, in chars: [CharElem]) -> Int {
        if index == 0 || index == chars.count { return 6 }
        let prev = chars[index - 1]
        let cur = chars[index]
        if prev.row != cur.row { return 6 }
        if prev.end < cur.start { return 5 }  // whitespace gap between tokens
        if prev.isWord != cur.isWord { return 4 }
        let next = index + 1 < chars.count ? chars[index + 1] : nil
        if isSubWordBoundary(prev: prev, cur: cur, next: next) { return 3 }
        return 0
    }

    func scoreSpan(_ start: Int, len: Int, in chars: [CharElem]) -> Int {
        let end = start + len
        let rowSpan = chars[end - 1].row - chars[start].row
        return boundaryScore(at: start, in: chars) + boundaryScore(at: end, in: chars) - rowSpan * 3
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
            let prevEqual: Int = if idx > 0, case .equal(let c) = edits[idx - 1] { c } else { 0 }
            let nextEqual: Int = if idx + 1 < edits.count, case .equal(let c) = edits[idx + 1] { c } else { 0 }

            if deleted == 0, inserted > 0, prevEqual + nextEqual > 0 {
                var minS = ni
                while ni - minS < prevEqual,
                    newChars[minS - 1].codePoint == newChars[minS + inserted - 1].codePoint
                {
                    minS -= 1
                }
                var maxS = ni
                while maxS - ni < nextEqual,
                    newChars[maxS].codePoint == newChars[maxS + inserted].codePoint
                {
                    maxS += 1
                }
                if minS < maxS {
                    var bestS = ni
                    var bestScore = scoreSpan(ni, len: inserted, in: newChars)
                    for s in minS...maxS {
                        let sc = scoreSpan(s, len: inserted, in: newChars)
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
                while oi - minS < prevEqual,
                    oldChars[minS - 1].codePoint == oldChars[minS + deleted - 1].codePoint
                {
                    minS -= 1
                }
                var maxS = oi
                while maxS - oi < nextEqual,
                    oldChars[maxS].codePoint == oldChars[maxS + deleted].codePoint
                {
                    maxS += 1
                }
                if minS < maxS {
                    var bestS = oi
                    var bestScore = scoreSpan(oi, len: deleted, in: oldChars)
                    for s in minS...maxS {
                        let sc = scoreSpan(s, len: deleted, in: oldChars)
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
    return normalizeEdits(edits)
}

/// Pass B (VS Code `removeShortMatches`): absorbs short coincidental equal runs that
/// sit on the same row strictly between two changes (e.g. a stray shared letter like
/// `a` in `alpha` -> `gamma` or connector `.` in `a.b` -> `d.e`), while keeping
/// structural delimiters `()[]{},;'"` intact.
private func removeShortMatches(
    _ rawEdits: [Edit],
    oldChars: [CharElem],
    newChars: [CharElem]
) -> [Edit] {
    var edits = normalizeEdits(rawEdits)
    var oi = 0
    var ni = 0
    var idx = 0

    while idx < edits.count {
        guard case .equal(let count) = edits[idx] else {
            if case .change(let d, let ins) = edits[idx] {
                oi += d
                ni += ins
            }
            idx += 1
            continue
        }

        if idx > 0, idx + 1 < edits.count,
            case .change(let d1, let i1) = edits[idx - 1],
            case .change(let d2, let i2) = edits[idx + 1],
            (d1 > 0 && d2 > 0) || (i1 > 0 && i2 > 0)
        {
            let oldEqRow = oldChars[oi].row
            let newEqRow = newChars[ni].row
            var sameRow = true
            var hasDelimiter = false
            var allWord = true
            for offset in 0..<count {
                let ot = oldChars[oi + offset]
                let nt = newChars[ni + offset]
                if ot.row != oldEqRow || nt.row != newEqRow {
                    sameRow = false
                    break
                }
                if ot.isDelimiter { hasDelimiter = true }
                if !ot.isWord { allWord = false }
            }
            if sameRow, d1 > 0, d2 > 0 {
                if oldChars[oi - 1].row != oldEqRow || oldChars[oi + count].row != oldEqRow {
                    sameRow = false
                }
            }
            if sameRow, i1 > 0, i2 > 0 {
                if newChars[ni - 1].row != newEqRow || newChars[ni + count].row != newEqRow {
                    sameRow = false
                }
            }

            let touchesWord =
                (d1 > 0 && touchesSameWord(oldChars[oi - 1], oldChars[oi]))
                || (d2 > 0 && touchesSameWord(oldChars[oi + count - 1], oldChars[oi + count]))
                || (i1 > 0 && touchesSameWord(newChars[ni - 1], newChars[ni]))
                || (i2 > 0 && touchesSameWord(newChars[ni + count - 1], newChars[ni + count]))

            let shouldAbsorb =
                sameRow && !hasDelimiter
                && (count <= 2
                    || (count <= 3 && allWord && touchesWord && (d1 + i1 + d2 + i2) >= count * 3))

            if shouldAbsorb {
                edits[idx - 1] = .change(deleted: d1 + count + d2, inserted: i1 + count + i2)
                edits.removeSubrange(idx...(idx + 1))
                oi += count + d2
                ni += count + i2
                continue
            }
        }

        oi += count
        ni += count
        idx += 1
    }
    return edits
}

/// Pass C (VS Code `extendDiffsToEntireWordIfAppropriate`): expands any edit that starts
/// or ends mid-word outward to the enclosing word boundary, while preserving clean
/// camelCase and snake_case sub-word boundaries (e.g. `cachedHtmlSource`, `getURL` -> `getURI`).
private func extendDiffsToWordBoundaries(
    _ rawEdits: [Edit],
    oldChars: [CharElem],
    newChars: [CharElem]
) -> [Edit] {
    var edits = normalizeEdits(rawEdits)

    var changed = true
    while changed {
        changed = false
        var oi = 0
        var ni = 0
        var idx = 0
        while idx < edits.count {
            guard case .change(let d, let ins) = edits[idx] else {
                if case .equal(let count) = edits[idx] {
                    oi += count
                    ni += count
                }
                idx += 1
                continue
            }

            // 1. Check left boundary against preceding `.equal`.
            var expandLeft = 0
            if idx > 0, case .equal(let prevEq) = edits[idx - 1], prevEq > 0 {
                let prevO = oldChars[oi - 1]
                let prevN = newChars[ni - 1]
                let oldCutsMidWord: Bool =
                    d > 0 && touchesSameWord(prevO, oldChars[oi])
                    && !isSubWordBoundary(
                        prev: prevO, cur: oldChars[oi],
                        next: oi + 1 < oldChars.count ? oldChars[oi + 1] : nil)
                let newCutsMidWord: Bool =
                    ins > 0 && touchesSameWord(prevN, newChars[ni])
                    && !isSubWordBoundary(
                        prev: prevN, cur: newChars[ni],
                        next: ni + 1 < newChars.count ? newChars[ni + 1] : nil)

                if oldCutsMidWord || newCutsMidWord {
                    var k = 1
                    while k < prevEq {
                        let oOutside = oldChars[oi - k - 1]
                        let oInside = oldChars[oi - k]
                        let nOutside = newChars[ni - k - 1]
                        let nInside = newChars[ni - k]
                        guard touchesSameWord(oOutside, oInside), touchesSameWord(nOutside, nInside) else { break }
                        let oNext = oi - k + 1 < oldChars.count ? oldChars[oi - k + 1] : nil
                        let nNext = ni - k + 1 < newChars.count ? newChars[ni - k + 1] : nil
                        if isSubWordBoundary(prev: oOutside, cur: oInside, next: oNext)
                            && isSubWordBoundary(prev: nOutside, cur: nInside, next: nNext)
                        {
                            break
                        }
                        k += 1
                    }
                    expandLeft = k
                }
            }

            // 2. Check right boundary against following `.equal`.
            var expandRight = 0
            if idx + 1 < edits.count, case .equal(let nextEq) = edits[idx + 1], nextEq > 0 {
                let nextO = oldChars[oi + d]
                let nextN = newChars[ni + ins]
                let oldCutsMidWord: Bool =
                    d > 0 && touchesSameWord(oldChars[oi + d - 1], nextO)
                    && !isSubWordBoundary(
                        prev: oldChars[oi + d - 1], cur: nextO,
                        next: oi + d + 1 < oldChars.count ? oldChars[oi + d + 1] : nil)
                let newCutsMidWord: Bool =
                    ins > 0 && touchesSameWord(newChars[ni + ins - 1], nextN)
                    && !isSubWordBoundary(
                        prev: newChars[ni + ins - 1], cur: nextN,
                        next: ni + ins + 1 < newChars.count ? newChars[ni + ins + 1] : nil)

                if oldCutsMidWord || newCutsMidWord {
                    var k = 1
                    while k < nextEq {
                        let oInside = oldChars[oi + d + k - 1]
                        let oOutside = oldChars[oi + d + k]
                        let nInside = newChars[ni + ins + k - 1]
                        let nOutside = newChars[ni + ins + k]
                        guard touchesSameWord(oInside, oOutside), touchesSameWord(nInside, nOutside) else { break }
                        let oNext = oi + d + k + 1 < oldChars.count ? oldChars[oi + d + k + 1] : nil
                        let nNext = ni + ins + k + 1 < newChars.count ? newChars[ni + ins + k + 1] : nil
                        if isSubWordBoundary(prev: oInside, cur: oOutside, next: oNext)
                            && isSubWordBoundary(prev: nInside, cur: nOutside, next: nNext)
                        {
                            break
                        }
                        k += 1
                    }
                    expandRight = k
                }
            }

            if expandLeft > 0 || expandRight > 0 {
                if expandLeft > 0, case .equal(let prevEq) = edits[idx - 1] {
                    edits[idx - 1] = .equal(prevEq - expandLeft)
                }
                if expandRight > 0, case .equal(let nextEq) = edits[idx + 1] {
                    edits[idx + 1] = .equal(nextEq - expandRight)
                }
                edits[idx] = .change(
                    deleted: d + expandLeft + expandRight,
                    inserted: ins + expandLeft + expandRight
                )
                edits = normalizeEdits(edits)
                changed = true
                break
            }

            oi += d
            ni += ins
            idx += 1
        }
    }
    return edits
}

/// Word-token fallback used only when a sub-block exceeds the character Myers budget.
private func wordTokenFallbackEdits(oldChars: [CharElem], newChars: [CharElem]) -> [Edit] {
    struct WordSpan {
        let start: Int
        let len: Int
        let text: [UInt32]
    }
    func groupWords(_ chars: [CharElem]) -> [WordSpan] {
        var spans: [WordSpan] = []
        var i = 0
        while i < chars.count {
            var end = i + 1
            if chars[i].isWord {
                while end < chars.count, touchesSameWord(chars[end - 1], chars[end]) { end += 1 }
            }
            spans.append(WordSpan(start: i, len: end - i, text: chars[i..<end].map(\.codePoint)))
            i = end
        }
        return spans
    }

    let oldSpans = groupWords(oldChars)
    let newSpans = groupWords(newChars)
    guard let wordEdits = diff(oldSpans.map(\.text), newSpans.map(\.text)) else {
        return [.change(deleted: oldChars.count, inserted: newChars.count)]
    }
    var charEdits: [Edit] = []
    var oi = 0
    var ni = 0
    for edit in wordEdits {
        switch edit {
        case .equal(let count):
            var chars = 0
            for _ in 0..<count {
                chars += oldSpans[oi].len
                oi += 1
                ni += 1
            }
            charEdits.append(.equal(chars))
        case .change(let deleted, let inserted):
            var delChars = 0
            for _ in 0..<deleted {
                delChars += oldSpans[oi].len
                oi += 1
            }
            var insChars = 0
            for _ in 0..<inserted {
                insChars += newSpans[ni].len
                ni += 1
            }
            charEdits.append(.change(deleted: delChars, inserted: insChars))
        }
    }
    return normalizeEdits(charEdits)
}

/// Refines a single sub-block `(oldSub, newSub)` with VS Code's character-level Myers +
/// boundary shifting + short-match cleanup + word-boundary extension.
private func refineSubBlock(
    oldChars: [CharElem],
    newChars: [CharElem],
    oldMatched: inout [Bool],
    oldBase: Int,
    newMatched: inout [Bool],
    newBase: Int
) {
    guard !oldChars.isEmpty, !newChars.isEmpty else { return }

    let rawEdits: [Edit]
    if oldChars.count <= maxSubBlockChars, newChars.count <= maxSubBlockChars,
        let charEdits = diff(
            oldChars.map(\.codePoint),
            newChars.map(\.codePoint),
            maxDistance: maxCharMyersDistance
        )
    {
        rawEdits = charEdits
    } else {
        rawEdits = wordTokenFallbackEdits(oldChars: oldChars, newChars: newChars)
    }

    let shifted = shiftEditsToBetterBoundaries(rawEdits, oldChars: oldChars, newChars: newChars)
    let cleaned = removeShortMatches(shifted, oldChars: oldChars, newChars: newChars)
    let extended = extendDiffsToWordBoundaries(cleaned, oldChars: oldChars, newChars: newChars)

    var oi = 0
    var ni = 0
    for edit in extended {
        switch edit {
        case .equal(let count):
            for _ in 0..<count {
                oldMatched[oldBase + oi] = true
                newMatched[newBase + ni] = true
                oi += 1
                ni += 1
            }
        case .change(let deleted, let inserted):
            oi += deleted
            ni += inserted
        }
    }
}

// MARK: - Stage 3: Per-line highlight range construction

/// Converts per-character matched flags into cleaned per-line UTF-16 highlight ranges.
/// When `highlightFullUnmatchedLines` is true (a multi-line hunk whose code is mostly
/// preserved/reflowed across lines), newly added/deleted lines are highlighted across
/// their non-whitespace body so they stand out from unchanged wrapped lines.
private func buildLineRanges(
    lines: [[UInt16]],
    chars: [CharElem],
    matched: [Bool],
    highlightFullUnmatchedLines: Bool
) -> [[TextRange]] {
    var result = Array(repeating: [TextRange](), count: lines.count)
    var charIndex = 0
    for row in 0..<lines.count {
        let rowStart = charIndex
        while charIndex < chars.count, chars[charIndex].row == row {
            charIndex += 1
        }
        let rowEnd = charIndex
        if rowStart == rowEnd { continue }

        var matchedCount = 0
        var unmatchedCount = 0
        var bodyUnits = 0
        var changedUnits = 0
        var matchedWordUnits = 0

        for idx in rowStart..<rowEnd {
            let elem = chars[idx]
            let len = elem.end - elem.start
            bodyUnits += len
            if matched[idx] {
                matchedCount += 1
                if elem.isWord { matchedWordUnits += len }
            } else {
                unmatchedCount += 1
                changedUnits += len
            }
        }

        if unmatchedCount == 0 { continue }

        if highlightFullUnmatchedLines {
            if matchedCount == 0 || (matchedWordUnits == 0 && changedUnits > 2) {
                result[row] = [chars[rowStart].start..<chars[rowEnd - 1].end]
                continue
            }
        } else {
            if matchedCount == 0 { continue }
            if matchedWordUnits == 0 && changedUnits > 2 { continue }
            if bodyUnits > 0 && Double(changedUnits) / Double(bodyUnits) > maxChangedRatio { continue }
        }

        var ranges: [TextRange] = []
        let units = lines[row]
        for idx in rowStart..<rowEnd where !matched[idx] {
            let elem = chars[idx]
            pushMergingWhitespace(&ranges, elem.start, elem.end, in: units)
        }
        result[row] = ranges
    }
    return result
}

/// Tokenizes a single line including whitespace runs (used only for pure-whitespace
/// single-line edits where all non-whitespace characters already matched).
private func tokenizeWithSpace(_ units: ArraySlice<UInt16>) -> [ArraySlice<UInt16>] {
    var out: [ArraySlice<UInt16>] = []
    var i = units.startIndex
    while i < units.endIndex {
        var end = i + 1
        if isWordCodePoint(UInt32(units[i])) {
            while end < units.endIndex, isWordCodePoint(UInt32(units[end])) { end += 1 }
        } else if isSpace(units[i]) {
            while end < units.endIndex, isSpace(units[end]) { end += 1 }
        }
        out.append(units[i..<end])
        i = end
    }
    return out
}

/// Single-line whitespace-inclusive diff used only when all non-whitespace characters matched.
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

// MARK: - Public entry points

/// Finds the parts of deleted and added lines within one contiguous hunk that actually
/// changed, using a VS Code / IntelliJ-style two-stage diff:
/// 1. Line-similarity alignment inside multi-line hunks to pair matching/edited lines.
/// 2. Character-level Myers refinement with boundary shifting, short-match cleanup,
///    and word / camelCase / snake_case boundary extension.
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

    // Extract characters per row so Stage 1 sub-blocks map directly into flat matched flags.
    var oldChars: [CharElem] = []
    var oldRowOffsets = Array(repeating: 0, count: oldUnits.count + 1)
    for row in 0..<oldUnits.count {
        oldRowOffsets[row] = oldChars.count
        oldChars.append(contentsOf: extractChars([oldUnits[row]], rowOffset: row))
    }
    oldRowOffsets[oldUnits.count] = oldChars.count

    var newChars: [CharElem] = []
    var newRowOffsets = Array(repeating: 0, count: newUnits.count + 1)
    for row in 0..<newUnits.count {
        newRowOffsets[row] = newChars.count
        newChars.append(contentsOf: extractChars([newUnits[row]], rowOffset: row))
    }
    newRowOffsets[newUnits.count] = newChars.count

    var oldMatched = [Bool](repeating: false, count: oldChars.count)
    var newMatched = [Bool](repeating: false, count: newChars.count)

    func refineRowRange(_ oStart: Int, _ oEnd: Int, _ nStart: Int, _ nEnd: Int) {
        guard oStart < oEnd, nStart < nEnd else { return }
        let oBase = oldRowOffsets[oStart]
        let oLimit = oldRowOffsets[oEnd]
        let nBase = newRowOffsets[nStart]
        let nLimit = newRowOffsets[nEnd]
        refineSubBlock(
            oldChars: Array(oldChars[oBase..<oLimit]),
            newChars: Array(newChars[nBase..<nLimit]),
            oldMatched: &oldMatched,
            oldBase: oBase,
            newMatched: &newMatched,
            newBase: nBase
        )
    }

    // Stage 1: pair matching/similar lines in multi-line hunks, refining each gap and anchor locally.
    let anchors = alignHunkLines(oldUnits, newUnits)
    if anchors.isEmpty {
        refineRowRange(0, oldUnits.count, 0, newUnits.count)
    } else {
        var curOld = 0
        var curNew = 0
        for anchor in anchors {
            refineRowRange(curOld, anchor.old, curNew, anchor.new)
            refineRowRange(anchor.old, anchor.old + 1, anchor.new, anchor.new + 1)
            curOld = anchor.old + 1
            curNew = anchor.new + 1
        }
        refineRowRange(curOld, oldUnits.count, curNew, newUnits.count)
    }

    // Compute hunk-level overlap to decide whether completely unmatched lines in a
    // multi-line hunk should be highlighted (e.g. a new property added during line wrapping).
    var matchedUnits = 0
    var matchedWordUnits = 0
    var totalOldUnits = 0
    for i in 0..<oldChars.count {
        let len = oldChars[i].end - oldChars[i].start
        totalOldUnits += len
        if oldMatched[i] {
            matchedUnits += len
            if oldChars[i].isWord { matchedWordUnits += len }
        }
    }
    var totalNewUnits = 0
    for elem in newChars { totalNewUnits += elem.end - elem.start }

    let totalUnits = totalOldUnits + totalNewUnits
    let hunkMatchedRatio = totalUnits > 0 ? Double(matchedUnits * 2) / Double(totalUnits) : 0
    let isReflowedHunk =
        (oldUnits.count > 1 || newUnits.count > 1)
        && matchedWordUnits >= minReflowMatchedWordChars
        && hunkMatchedRatio >= minReflowMatchedRatio

    let oldRanges = buildLineRanges(
        lines: oldUnits, chars: oldChars, matched: oldMatched, highlightFullUnmatchedLines: isReflowedHunk)
    let newRanges = buildLineRanges(
        lines: newUnits, chars: newChars, matched: newMatched, highlightFullUnmatchedLines: isReflowedHunk)

    // For a single-line hunk where every non-whitespace character matched, highlight whitespace edits.
    if oldUnits.count == 1, newUnits.count == 1,
        oldRanges[0].isEmpty, newRanges[0].isEmpty,
        oldMatched.allSatisfy({ $0 }), newMatched.allSatisfy({ $0 }),
        let ws = singleLineWhitespaceRanges(oldUnits[0], newUnits[0])
    {
        return ([ws.old], [ws.new])
    }

    return (oldRanges, newRanges)
}

/// Finds the parts of a single replaced line that actually changed.
/// Returns nil when the lines are too long or too different to compare usefully.
public func intralineRanges(_ oldText: String, _ newText: String) -> (old: [TextRange], new: [TextRange])? {
    if oldText == newText { return nil }
    let hunk = intralineHunkRanges([oldText], [newText])
    if hunk.old[0].isEmpty && hunk.new[0].isEmpty { return nil }
    return (hunk.old[0], hunk.new[0])
}
