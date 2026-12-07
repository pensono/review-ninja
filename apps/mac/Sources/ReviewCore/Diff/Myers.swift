/// One step of an edit script. Within a block of changes, deletions are
/// reported before insertions, the way a unified diff orders them.
enum Edit: Equatable {
    case equal(Int)
    case change(deleted: Int, inserted: Int)
}

/// Longest edit distance explored by default. The search keeps a row of state per step,
/// so memory grows with the square of this.
private let defaultMaxDistance = 3000

/// Computes a shortest edit script between two sequences (Myers' algorithm).
/// Returns nil when the sequences are too different to compare within
/// `maxDistance` steps or before `deadline`.
func diff<T: Hashable>(
    _ old: [T], _ new: [T], maxDistance: Int = defaultMaxDistance, deadline: ContinuousClock.Instant? = nil
) -> [Edit]? {
    // Comparing small integers is far cheaper than comparing lines of text.
    var ids: [T: Int32] = [:]
    func intern(_ values: [T]) -> [Int32] {
        values.map { value in
            if let id = ids[value] { return id }
            let id = Int32(ids.count)
            ids[value] = id
            return id
        }
    }
    let a = intern(old)
    let b = intern(new)

    var start = 0
    while start < a.count, start < b.count, a[start] == b[start] { start += 1 }
    var endA = a.count
    var endB = b.count
    while endA > start, endB > start, a[endA - 1] == b[endB - 1] {
        endA -= 1
        endB -= 1
    }

    var edits: [Edit] = []
    if start > 0 { edits.append(.equal(start)) }
    let n = endA - start
    let m = endB - start
    if n == 0 || m == 0 {
        if n + m > 0 { edits.append(.change(deleted: n, inserted: m)) }
    } else {
        guard let middle = shortestEdit(a[start..<endA], b[start..<endB], maxDistance: maxDistance, deadline: deadline)
        else {
            return nil
        }
        edits.append(contentsOf: middle)
    }
    if a.count - endA > 0 { edits.append(.equal(a.count - endA)) }
    return edits
}

private func shortestEdit(
    _ a: ArraySlice<Int32>,
    _ b: ArraySlice<Int32>,
    maxDistance: Int,
    deadline: ContinuousClock.Instant?
) -> [Edit]? {
    let n = a.count
    let m = b.count
    let a0 = a.startIndex
    let b0 = b.startIndex
    let limit = min(n + m, maxDistance)
    let offset = limit + 1
    // v[offset + k] is the furthest x reached on diagonal k (where k = x - y).
    var v = [Int32](repeating: 0, count: 2 * limit + 3)
    // trace[d] is the part of `v` that step d reads, as it stood before step d.
    var trace: [[Int32]] = []
    var distance = -1

    search: for d in 0...limit {
        if d % 16 == 15, let deadline, ContinuousClock.now > deadline { return nil }
        trace.append(Array(v[(offset - d - 1)...(offset + d + 1)]))
        var k = -d
        while k <= d {
            var x: Int
            if k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1]) {
                x = Int(v[offset + k + 1])
            } else {
                x = Int(v[offset + k - 1]) + 1
            }
            var y = x - k
            while x < n, y < m, a[a0 + x] == b[b0 + y] {
                x += 1
                y += 1
            }
            v[offset + k] = Int32(x)
            if x >= n, y >= m {
                distance = d
                break search
            }
            k += 2
        }
    }
    if distance < 0 { return nil }

    // Walk back from the end, recording each step in reverse.
    enum Step { case equal, delete, insert }
    var steps: [Step] = []
    var x = n
    var y = m
    var d = distance
    while d > 0 {
        let snapshot = trace[d]
        let at = { (k: Int) in Int(snapshot[k + d + 1]) }
        let k = x - y
        let previousK = (k == -d || (k != d && at(k - 1) < at(k + 1))) ? k + 1 : k - 1
        let previousX = at(previousK)
        let previousY = previousX - previousK
        while x > previousX, y > previousY {
            steps.append(.equal)
            x -= 1
            y -= 1
        }
        if x == previousX {
            steps.append(.insert)
            y -= 1
        } else {
            steps.append(.delete)
            x -= 1
        }
        d -= 1
    }
    for _ in 0..<x { steps.append(.equal) }

    var edits: [Edit] = []
    var equal = 0
    var deleted = 0
    var inserted = 0
    func flushChange() {
        if deleted + inserted > 0 { edits.append(.change(deleted: deleted, inserted: inserted)) }
        deleted = 0
        inserted = 0
    }
    for step in steps.reversed() {
        switch step {
        case .equal:
            flushChange()
            equal += 1
        case .delete, .insert:
            if equal > 0 { edits.append(.equal(equal)) }
            equal = 0
            if step == .delete { deleted += 1 } else { inserted += 1 }
        }
    }
    flushChange()
    if equal > 0 { edits.append(.equal(equal)) }
    return edits
}
