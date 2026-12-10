import Foundation
import Testing

@testable import ReviewCore

private func makeDetail(threads: [ReviewThread]) -> PullDetail {
    PullDetail(
        summary: PullSummary(
            id: "p", ref: PullRef(owner: "o", repo: "r", number: 1), title: "t", url: nil, state: .open,
            isDraft: false, author: nil, createdAt: .distantPast, updatedAt: .distantPast, reviewDecision: nil,
            checkState: nil, openThreadCount: threads.filter { !$0.isResolved }.count),
        additions: 0, deletions: 0, changedFiles: 0, body: "", baseRefName: "main", baseOid: "b", headLabel: "h",
        headOid: "h", commitCount: 0, commits: [], viewerDidAuthor: false, pendingReviewID: nil,
        viewerHasReviewed: false, viewerLatestReview: nil, files: [],
        filesTruncated: false, threads: threads, activity: [], bots: [], reviewers: [], checks: [], previewPages: [])
}

private final class DetailHolder {
    var detail: PullDetail?
    init(_ detail: PullDetail?) { self.detail = detail }
}

@Suite("ResolveThread")
struct ResolveThreadTests {
    @Test("resolving and unresolving a thread through an optional class property updates state without exclusivity crash")
    func resolvesAndUnresolvesSafelyThroughOptionalProperty() {
        let t1 = ReviewThread(id: "t1", path: "a.swift", line: 10, isResolved: false, viewerCanResolve: true, viewerCanUnresolve: false)
        let t2 = ReviewThread(id: "t2", path: "b.swift", line: 20, isResolved: false, viewerCanResolve: true, viewerCanUnresolve: false)
        let holder = DetailHolder(makeDetail(threads: [t1, t2]))

        let resolvedChanged = holder.detail?.setThreadResolved(id: "t1", resolved: true)
        #expect(resolvedChanged == true)
        #expect(holder.detail?.threads[0].isResolved == true)
        #expect(holder.detail?.threads[0].viewerCanResolve == false)
        #expect(holder.detail?.threads[0].viewerCanUnresolve == true)
        #expect(holder.detail?.summary.openThreadCount == 1)

        let secondResolved = holder.detail?.setThreadResolved(id: "t2", resolved: true)
        #expect(secondResolved == true)
        #expect(holder.detail?.summary.openThreadCount == 0)

        let reopened = holder.detail?.setThreadResolved(id: "t1", resolved: false)
        #expect(reopened == true)
        #expect(holder.detail?.threads[0].isResolved == false)
        #expect(holder.detail?.threads[0].viewerCanResolve == true)
        #expect(holder.detail?.threads[0].viewerCanUnresolve == false)
        #expect(holder.detail?.summary.openThreadCount == 1)
    }

    @Test("resolving an unknown thread id returns false and leaves openThreadCount unchanged")
    func ignoresUnknownThreadID() {
        let t1 = ReviewThread(id: "t1", path: "a.swift", line: 10, isResolved: false)
        var detail = makeDetail(threads: [t1])

        #expect(detail.setThreadResolved(id: "missing", resolved: true) == false)
        #expect(detail.threads[0].isResolved == false)
        #expect(detail.summary.openThreadCount == 1)
    }
}
