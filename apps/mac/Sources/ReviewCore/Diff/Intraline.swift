/// Lines longer than this are not compared: the cost outweighs the benefit.
private let maxLength = 2000
/// When more than this share of both lines changed, the lines are unrelated and
/// highlighting nearly all of each would only add noise.
private let maxChangedRatio = 0.7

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

/// Splits into words, runs of whitespace, and single punctuation characters.
private func tokens(_ units: ArraySlice<UInt16>) -> [ArraySlice<UInt16>] {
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

/// Appends a range, merging it into the previous one when they touch.
private func push(_ ranges: inout [TextRange], _ start: Int, _ end: Int) {
    if let last = ranges.last, last.upperBound == start {
        ranges[ranges.count - 1] = last.lowerBound..<end
    } else {
        ranges.append(start..<end)
    }
}

/// Finds the parts of a replaced line that actually changed, by word.
/// Returns nil when the lines are too long or too different to compare usefully.
public func intralineRanges(_ oldText: String, _ newText: String) -> (old: [TextRange], new: [TextRange])? {
    if oldText == newText { return nil }
    let old = Array(oldText.utf16)
    let new = Array(newText.utf16)
    if old.count > maxLength || new.count > maxLength { return nil }

    // Leading whitespace is compared separately so that re-indenting a line
    // highlights only the indentation, not every word after it.
    let oldIndent = old.prefix(while: isSpace).count
    let newIndent = new.prefix(while: isSpace).count
    var oldRanges: [TextRange] = []
    var newRanges: [TextRange] = []
    if old[..<oldIndent] != new[..<newIndent] {
        if oldIndent > 0 { oldRanges.append(0..<oldIndent) }
        if newIndent > 0 { newRanges.append(0..<newIndent) }
    }

    let oldTokens = tokens(old[oldIndent...])
    let newTokens = tokens(new[newIndent...])
    guard let edits = diff(oldTokens.map(Array.init), newTokens.map(Array.init)) else { return nil }

    var oldToken = 0
    var newToken = 0
    var oldPos = oldIndent
    var newPos = newIndent
    var oldChanged = 0
    var newChanged = 0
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
            if length > 0 { push(&oldRanges, oldPos, oldPos + length) }
            oldPos += length
            oldChanged += length

            length = 0
            for _ in 0..<inserted {
                length += newTokens[newToken].count
                newToken += 1
            }
            if length > 0 { push(&newRanges, newPos, newPos + length) }
            newPos += length
            newChanged += length
        }
    }

    let oldBody = old.count - oldIndent
    let newBody = new.count - newIndent
    let mostlyRewritten =
        oldBody > 0 && newBody > 0
        && Double(oldChanged) / Double(oldBody) > maxChangedRatio
        && Double(newChanged) / Double(newBody) > maxChangedRatio
    if mostlyRewritten { return nil }

    return (oldRanges, newRanges)
}
