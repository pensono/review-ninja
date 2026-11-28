import Foundation

extension PullDetail {
    /// A Cursor session's changes, in the shape the views that show a pull request's files take. Its head names
    /// the two sides the changes are between, so a diff built for one is never shown for another.
    public static func session(_ session: CursorSession, changes: SessionChanges, files: [ChangedFile]) -> PullDetail {
        PullDetail(
            summary: PullSummary(
                id: "session:\(session.id)", ref: .session(session.id), title: session.name, url: nil, state: .open,
                isDraft: false, author: nil, createdAt: session.updatedAt ?? .distantPast,
                updatedAt: session.updatedAt ?? .distantPast, reviewDecision: nil, checkState: nil,
                viewerCanUpdate: false, headRefName: changes.branch ?? session.branch),
            additions: files.reduce(0) { $0 + $1.additions },
            deletions: files.reduce(0) { $0 + $1.deletions },
            changedFiles: files.count,
            body: "",
            baseRefName: changes.baseName ?? "",
            baseOid: changes.baseOid,
            headLabel: changes.branch ?? "",
            headOid: "\(changes.base.name)..\(changes.head.name)",
            commitCount: changes.commitCount,
            commits: changes.commits,
            viewerDidAuthor: true,
            pendingReviewID: nil,
            viewerHasReviewed: false,
            viewerLatestReview: nil,
            files: files,
            filesTruncated: changes.truncated,
            threads: [],
            activity: [],
            bots: [],
            reviewers: [],
            checks: [],
            previewPages: [])
    }
}
