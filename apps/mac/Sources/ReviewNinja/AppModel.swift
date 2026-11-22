import AppKit
import Observation
import ReviewCore

/// Everything the window shows: who is signed in, the inbox, and the open pull request.
@MainActor
@Observable
final class AppModel {
    enum Session {
        case starting
        case signedOut
        case signedIn(Viewer, TokenSource)
    }

    struct Toast: Identifiable, Equatable {
        let id = UUID()
        var message: String
    }

    private(set) var session: Session = .starting
    private(set) var client: GitHubClient?
    var signInError: String?
    var isSigningIn = false

    private(set) var inbox: [InboxSectionID: InboxSection] = [:]
    private(set) var inboxErrors: [InboxSectionID: String] = [:]
    private(set) var inboxLoading = false
    var inboxFilter = ""

    /// The open pull request. Nil shows the empty state.
    private(set) var pull: PullModel?

    private(set) var viewMode: ViewMode
    private(set) var collapseUnchanged: Bool
    /// Lines shown around each repository search result.
    private(set) var searchContext: Int
    /// The share of split view's width taken by the old file, on the left.
    private(set) var splitRatio: CGFloat

    var showQuickOpen = false
    var showReview = false
    var toast: Toast?

    private let defaults = UserDefaults.standard
    private var toastTask: Task<Void, Never>?

    init() {
        viewMode = ViewMode(rawValue: defaults.string(forKey: "viewMode") ?? "") ?? .unified
        collapseUnchanged = defaults.bool(forKey: "collapseUnchanged")
        searchContext = defaults.object(forKey: "searchContext") == nil ? 1 : defaults.integer(forKey: "searchContext")
        splitRatio = defaults.object(forKey: "splitRatio") == nil ? 0.5 : Self.clampSplit(defaults.double(forKey: "splitRatio"))
    }

    static func clampSplit(_ ratio: CGFloat) -> CGFloat {
        min(0.8, max(0.2, ratio))
    }

    var viewer: Viewer? {
        if case .signedIn(let viewer, _) = session { viewer } else { nil }
    }

    // MARK: Preferences

    func setViewMode(_ mode: ViewMode) {
        viewMode = mode
        defaults.set(mode.rawValue, forKey: "viewMode")
    }

    func setCollapseUnchanged(_ collapse: Bool) {
        collapseUnchanged = collapse
        defaults.set(collapse, forKey: "collapseUnchanged")
    }

    func setSplitRatio(_ ratio: CGFloat) {
        splitRatio = Self.clampSplit(ratio)
        defaults.set(Double(splitRatio), forKey: "splitRatio")
    }

    func setSearchContext(_ lines: Int) {
        searchContext = max(0, min(maxSearchContext, lines))
        defaults.set(searchContext, forKey: "searchContext")
    }

    // MARK: Session

    /// Signs in with whatever was used last time, without asking.
    func start() async {
        if let token = Credentials.environmentToken {
            await signIn(token: token, source: .environment)
        } else if defaults.string(forKey: "tokenSource") == TokenSource.cli.rawValue {
            await signInWithCLI()
        } else if let token = Credentials.keychainToken() {
            await signIn(token: token, source: .keychain)
        }
        if case .starting = session { session = .signedOut }
    }

    func signInWithCLI() async {
        isSigningIn = true
        defer { isSigningIn = false }
        guard let token = await Credentials.cliToken() else {
            signInError = "The GitHub CLI is not signed in. Run “gh auth login” in a terminal, then try again."
            session = .signedOut
            return
        }
        await signIn(token: token, source: .cli)
    }

    func signIn(pastedToken: String) async {
        let token = pastedToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        await signIn(token: token, source: .keychain)
    }

    private func signIn(token: String, source: TokenSource) async {
        isSigningIn = true
        defer { isSigningIn = false }
        let client = GitHubClient(token: token)
        do {
            let viewer = try await client.viewer()
            if source == .keychain, !Credentials.saveToKeychain(token) {
                showToast("Signed in, but the token could not be saved to the Keychain.")
            }
            defaults.set(source.rawValue, forKey: "tokenSource")
            self.client = client
            signInError = nil
            session = .signedIn(viewer, source)
            refreshInbox()
            restoreLastPull()
        } catch {
            signInError =
                (error as? GitHubError)?.status == 401
                ? "GitHub did not accept that token." : error.localizedDescription
            session = .signedOut
        }
    }

    func signOut() {
        Credentials.deleteFromKeychain()
        defaults.removeObject(forKey: "tokenSource")
        defaults.removeObject(forKey: "lastPull")
        client = nil
        pull = nil
        inbox = [:]
        inboxErrors = [:]
        session = .signedOut
    }

    // MARK: Inbox

    func refreshInbox() {
        guard let client else { return }
        inboxLoading = true
        Task {
            // The three searches run side by side; each fills in as it arrives.
            await withTaskGroup(of: Void.self) { group in
                for id in InboxSectionID.allCases {
                    group.addTask { @MainActor in
                        do {
                            self.inbox[id] = try await client.inboxSection(id)
                            self.inboxErrors[id] = nil
                        } catch {
                            self.inboxErrors[id] = error.localizedDescription
                            self.handleAuthFailure(error)
                        }
                    }
                }
            }
            inboxLoading = false
        }
    }

    func summary(for ref: PullRef) -> PullSummary? {
        for section in InboxSectionID.allCases {
            if let match = inbox[section]?.pulls.first(where: { $0.ref == ref }) { return match }
        }
        return nil
    }

    // MARK: Pull request

    func open(_ ref: PullRef?) {
        guard let ref, let client else {
            pull = nil
            return
        }
        if pull?.ref == ref { return }
        pull = PullModel(ref: ref, client: client, app: self)
        defaults.set(ref.description, forKey: "lastPull")
        pull?.reload()
    }

    private func restoreLastPull() {
        guard pull == nil, let saved = defaults.string(forKey: "lastPull") else { return }
        open(PullRef(parsing: saved))
    }

    func refresh() {
        refreshInbox()
        pull?.reload()
    }

    // MARK: Feedback

    func showToast(_ message: String) {
        let toast = Toast(message: message)
        self.toast = toast
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled, self.toast == toast { self.toast = nil }
        }
    }

    /// A rejected token means the session is over, whatever the user was doing.
    func handleAuthFailure(_ error: Error) {
        guard (error as? GitHubError)?.status == 401, client != nil else { return }
        client = nil
        pull = nil
        signInError = "Your GitHub session has ended. Sign in again."
        session = .signedOut
    }
}
