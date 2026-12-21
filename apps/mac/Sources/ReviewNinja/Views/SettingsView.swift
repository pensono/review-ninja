import ReviewCore
import SwiftUI

enum SettingsTab: Hashable {
    case diff, review, search, sidebar, triage, logins
}

struct SettingsView: View {
    @Bindable var app: AppModel
    @State private var expanded: Set<String> = []
    @State private var drag: SectionDrag?
    @State private var rowHeights: [String: CGFloat] = [:]
    @State private var expandedTriage: Set<String> = []
    @State private var triageDrag: SectionDrag?
    @State private var triageRowHeights: [String: CGFloat] = [:]
    @State private var githubTokenInput = ""
    @State private var editingGitHubToken = false
    @State private var waitingForCLILogin = false
    @State private var cursorKeyInput = ""
    @State private var editingCursorKey = false
    @State private var fxAPIKeyInput = ""
    @State private var editingFXAPIKey = false
    @State private var fxManualCodeInput = ""
    @State private var copiedFXCode = false

    var body: some View {
        TabView(selection: $app.settingsTab) {
            pane(diff).tabItem { tab("Diff", "rectangle.split.2x1") }.tag(SettingsTab.diff)
            pane(review).tabItem { tab("Review", "checkmark.bubble") }.tag(SettingsTab.review)
            pane(search).tabItem { tab("Search", "magnifyingglass") }.tag(SettingsTab.search)
            pane(sidebar).tabItem { tab("Sidebar", "sidebar.left") }.tag(SettingsTab.sidebar)
            pane(triage).tabItem { tab("Triage", "tray") }.tag(SettingsTab.triage)
            pane(logins).tabItem { tab("Logins", "person.badge.key") }.tag(SettingsTab.logins)
        }
        .onAppear(perform: openEditingSection)
        .onChange(of: app.editingSectionID) { openEditingSection() }
    }

    /// A tab with its symbol drawn as a plain image. The toolbar draws symbols larger when Settings opens than after
    /// anything disables it, such as a modal panel, but leaves a plain image its own size.
    private func tab(_ title: String, _ symbolName: String) -> some View {
        Label {
            Text(title)
        } icon: {
            let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 21, weight: .regular)) ?? NSImage()
            let image = NSImage(size: symbol.size, flipped: false) { rect in
                symbol.draw(in: rect)
                return true
            }
            image.isTemplate = true
            return Image(nsImage: image)
        }
    }

    private func pane(_ content: some View) -> some View {
        Form { content }
            .formStyle(.grouped)
            .frame(width: 540)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var diff: some View {
        Section {
            Picker("Layout", selection: Binding(get: { app.viewMode }, set: { app.setViewMode($0) })) {
                Text("Unified").tag(ViewMode.unified)
                Text("Split").tag(ViewMode.split)
            }
            Picker(
                "Comments",
                selection: Binding(get: { app.commentDisplayStyle }, set: { app.setCommentDisplayStyle($0) })
            ) {
                ForEach(CommentDisplayStyle.allCases, id: \.self) { style in
                    Text(style.label).tag(style)
                }
            }
            Toggle(
                "Collapse unchanged lines",
                isOn: Binding(get: { app.collapseUnchanged }, set: { app.setCollapseUnchanged($0) }))
            Toggle("Wrap long lines", isOn: Binding(get: { app.wrapLines }, set: { app.setWrapLines($0) }))
            Toggle(
                "Skip changes to imports",
                isOn: Binding(get: { app.skipImports }, set: { app.setSkipImports($0) }))
            Toggle(
                "Sticky signatures",
                isOn: Binding(get: { app.stickySignatures }, set: { app.setStickySignatures($0) }))
            if app.stickySignatures {
                Picker("Sticky model", selection: Binding(get: { app.stickyModel }, set: { app.setStickyModel($0) })) {
                    ForEach(StickyScrollModel.allCases, id: \.self) { model in
                        Text(model.label).tag(model)
                    }
                }
                Stepper(
                    "Max sticky lines: \(app.stickyMaxLines)",
                    value: Binding(get: { app.stickyMaxLines }, set: { app.setStickyMaxLines($0) }),
                    in: minStickyMaxLines...maxStickyMaxLines)
                Toggle(
                    "Scroll sticky lines with editor",
                    isOn: Binding(get: { app.stickyScrollWithEditor }, set: { app.setStickyScrollWithEditor($0) }))
            }
        } footer: {
            Text(
                "Files open centered on their first change, passing over changes that only add or remove imports. "
                    + "Sticky signatures follow VS Code's Sticky Scroll rules (Outline falls back to Folding, then Indentation)."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        SyntaxSettings(app: app)
    }

    @ViewBuilder private var review: some View {
        Section {
            Picker(
                "New comments",
                selection: Binding(get: { app.commentsStartReview }, set: { app.setCommentsStartReview($0) })
            ) {
                Text("Post right away").tag(false)
                Text("Start a review").tag(true)
            }
        } footer: {
            Text(
                "What ⌘↩ and the main button do while you have no review under way; ⇧⌘↩ does the other. "
                    + "Once a review is under way, comments are added to it."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }

        Section {
            Picker(
                "Human reviewers",
                selection: Binding(get: { app.humanReviewReadyRule }, set: { app.setHumanReviewReadyRule($0) })
            ) {
                ForEach(ReviewReadyRule.allCases, id: \.self) { rule in
                    Text(rule.label).tag(rule)
                }
            }
            Picker(
                "Bot reviewers",
                selection: Binding(get: { app.botReviewReadyRule }, set: { app.setBotReviewReadyRule($0) })
            ) {
                ForEach(ReviewReadyRule.allCases, id: \.self) { rule in
                    Text(rule.label).tag(rule)
                }
            }
        } header: {
            Text("Show as Ready if")
        } footer: {
            Text("Controls when human or bot approvals turn the Reviews status dot green.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var logins: some View {
        Section {
            HStack(spacing: 8) {
                Text("GitHub")
                Spacer()
                githubActionButton
                Picker(
                    "GitHub login",
                    selection: Binding(
                        get: { app.githubLoginMethod },
                        set: { next in
                            editingGitHubToken = (next == .token && !app.detectedGitHubLogins.hasKeychainToken)
                            waitingForCLILogin = false
                            Task { await app.setGitHubLoginMethod(next) }
                        }
                    )
                ) {
                    Text(app.detectedGitHubLogins.autoLabel).tag(GitHubLoginMethod.auto)
                    Divider()
                    Text(GitHubLoginMethod.cli.label).tag(GitHubLoginMethod.cli)
                    Text(GitHubLoginMethod.token.label).tag(GitHubLoginMethod.token)
                    Text(GitHubLoginMethod.environment.label).tag(GitHubLoginMethod.environment)
                }
                .labelsHidden()
                .fixedSize()
            }
            .task { await app.refreshDetectedLogins() }

            if editingGitHubToken {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        SecureField("Personal access token", text: $githubTokenInput, prompt: Text("ghp_…"))
                            .onSubmit { saveGitHubToken() }
                        Button("Save") { saveGitHubToken() }
                            .disabled(
                                app.isSigningIn
                                    || githubTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            )
                    }
                    HStack(spacing: 10) {
                        Link("Create a token…", destination: Credentials.githubTokenCreateURL)
                            .font(.caption)
                        Spacer()
                        if app.detectedGitHubLogins.hasKeychainToken {
                            Button("Remove") {
                                editingGitHubToken = false
                                githubTokenInput = ""
                                Task { await app.removeGitHubKeychainToken() }
                            }
                            .font(.caption)
                        }
                        Button("Cancel") {
                            editingGitHubToken = false
                            githubTokenInput = ""
                        }
                        .font(.caption)
                    }
                }
            }

            if waitingForCLILogin {
                HStack(spacing: 8) {
                    Text("Finish signing in with “gh auth login” in Terminal, then check again.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Check Again") {
                        Task {
                            await app.signInWithCLI()
                            if app.detectedGitHubLogins.cliAuthenticated {
                                waitingForCLILogin = false
                            }
                        }
                    }
                    .controlSize(.small)
                    .disabled(app.isSigningIn)
                }
            }
        } header: {
            Text("GitHub")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if app.isSigningIn {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Checking GitHub credentials…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if case .signedIn(let viewer, let source) = app.session {
                    Text("Signed in as @\(viewer.login) via \(source.label).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(githubStatusFallback)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let error = app.signInError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(Color.diffDel)
                }
            }
        }

        Section {
            LabeledContent("Local") {
                Text(app.detectedCursorLogins.localLabel)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Text("Cloud Agents")
                Spacer()
                cursorActionButton
                Picker(
                    "Grok Build login",
                    selection: Binding(
                        get: { app.cursorLoginMethod },
                        set: { next in
                            app.setCursorLoginMethod(next)
                            editingCursorKey = (next == .keychain && !app.detectedCursorLogins.hasKeychainKey)
                        }
                    )
                ) {
                    Text(app.detectedCursorLogins.autoLabel).tag(CursorLoginMethod.auto)
                    Divider()
                    Text(CursorLoginMethod.keychain.label).tag(CursorLoginMethod.keychain)
                    Text(CursorLoginMethod.environment.label).tag(CursorLoginMethod.environment)
                }
                .labelsHidden()
                .fixedSize()
            }

            if editingCursorKey {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        SecureField("Cloud Agents API key", text: $cursorKeyInput, prompt: Text("key_…"))
                            .onSubmit { saveCursorKey() }
                        Button("Save") { saveCursorKey() }
                            .disabled(cursorKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    HStack(spacing: 10) {
                        Spacer()
                        if app.detectedCursorLogins.hasKeychainKey {
                            Button("Remove") {
                                app.clearCursorAPIKey()
                                editingCursorKey = false
                                cursorKeyInput = ""
                            }
                            .font(.caption)
                        }
                        Button("Cancel") {
                            editingCursorKey = false
                            cursorKeyInput = ""
                        }
                        .font(.caption)
                    }
                }
            }
        } header: {
            Text("Grok Build")
        } footer: {
            Text(
                "Local reads Grok Build’s local sessions (~/.grok/agent-host-daemon) directly and sends replies via "
                    + "Desktop Bridge when enabled in Beta settings. Cloud Agents (bc-*) use the Grok Build API."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }

        fxSection
    }

    @ViewBuilder private var fxSection: some View {
        let snapshot = app.fxSnapshot
        let effectiveMode: FXRuntimeMethod = {
            switch app.fxRuntimeMethod {
            case .auto:
                if snapshot.hasLocal { return .local }
                return snapshot.hasSavedAPIKey ? .embeddedAPIKey : .embeddedOAuth
            case .local, .embeddedOAuth, .embeddedAPIKey:
                return app.fxRuntimeMethod
            }
        }()
        let activeSource: FXBinarySource? = {
            switch effectiveMode {
            case .local:
                snapshot.hasLocal ? .local : nil
            case .embeddedOAuth, .embeddedAPIKey:
                snapshot.hasEmbedded ? .embedded : nil
            case .auto:
                snapshot.autoSource
            }
        }()
        let isOAuthAuthenticated = effectiveMode == .embeddedOAuth && snapshot.status?.authenticated == true
        let activeAPIKeyProvider: FXProvider = app.fxProvider.supportsAPIKey ? app.fxProvider : (app.fxAPIKeyProvider ?? .vercel)
        let hasKeyForSelectedProvider = app.fxAPIKeyProvider == activeAPIKeyProvider && app.fxKeychainAPIKey != nil

        Section {
            HStack(spacing: 8) {
                Text("Runtime")
                Spacer()
                if effectiveMode.isEmbedded {
                    if app.isInstallingEmbeddedFX {
                        ProgressView()
                            .controlSize(.small)
                        Text("Downloading…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if !snapshot.hasEmbedded {
                        Button("Download…") {
                            Task { await app.installEmbeddedFX() }
                        }
                        .disabled(app.isStartingFXLogin)
                    }
                }
                Picker(
                    "fx runtime",
                    selection: Binding(
                        get: { app.fxRuntimeMethod },
                        set: { next in
                            if next == .embeddedAPIKey {
                                editingFXAPIKey = app.fxKeychainAPIKey == nil
                            } else {
                                editingFXAPIKey = false
                                fxAPIKeyInput = ""
                            }
                            if next != .embeddedOAuth && next != .auto {
                                fxManualCodeInput = ""
                            }
                            Task { await app.setFXRuntimeMethod(next) }
                        }
                    )
                ) {
                    Text(snapshot.autoLabel).tag(FXRuntimeMethod.auto)
                    Divider()
                    Text(FXRuntimeMethod.local.label).tag(FXRuntimeMethod.local)
                    Text(FXRuntimeMethod.embeddedOAuth.label).tag(FXRuntimeMethod.embeddedOAuth)
                    Text(FXRuntimeMethod.embeddedAPIKey.label).tag(FXRuntimeMethod.embeddedAPIKey)
                }
                .labelsHidden()
                .fixedSize()
            }

            if effectiveMode == .embeddedOAuth {
                HStack(spacing: 8) {
                    Text("Token Provider")
                    Spacer()
                    if app.fxLoginSession != nil {
                        Button("Cancel") {
                            fxManualCodeInput = ""
                            app.cancelFXProviderLogin()
                        }
                    } else {
                        Button(app.isStartingFXLogin ? "Starting…" : "Sign In…") {
                            copiedFXCode = false
                            Task { await app.startFXProviderLogin(provider: app.fxProvider) }
                        }
                        .disabled(app.isStartingFXLogin || app.isInstallingEmbeddedFX)
                    }
                    Picker(
                        "Token provider",
                        selection: Binding(
                            get: { app.fxProvider },
                            set: { app.setFXProvider($0) }
                        )
                    ) {
                        ForEach(FXProvider.allCases) { provider in
                            Text(provider.label).tag(provider)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }

                if let session = app.fxLoginSession {
                    VStack(alignment: .leading, spacing: 8) {
                        if let prompt = app.fxLoginPrompt {
                            Text(prompt.title)
                                .font(.caption.weight(.medium))
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(prompt.choices) { choice in
                                    HStack(spacing: 8) {
                                        Text(choice.label)
                                            .font(.caption)
                                        if choice.isDefault {
                                            Text("default")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Button("Select") {
                                            app.selectFXLoginChoice(choice)
                                        }
                                        .controlSize(.small)
                                    }
                                }
                            }
                        } else {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Waiting for \(session.provider.label) authorization…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("Open Browser") {
                                    NSWorkspace.shared.open(session.authorizeURL)
                                }
                                .controlSize(.small)
                            }

                            if let code = session.userCode {
                                HStack(spacing: 8) {
                                    Text("Verification code:")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(code)
                                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                                    Button(copiedFXCode ? "Copied" : "Copy") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(code, forType: .string)
                                        copiedFXCode = true
                                    }
                                    .controlSize(.small)
                                }
                            }

                            if session.acceptsManualInput {
                                HStack(spacing: 6) {
                                    TextField("Paste callback URL or code if browser didn’t return", text: $fxManualCodeInput)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.caption)
                                        .onSubmit { submitFXManualInput() }
                                    Button("Submit") { submitFXManualInput() }
                                        .controlSize(.small)
                                        .disabled(fxManualCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                }
                            }
                        }
                    }
                }
            }

            if effectiveMode == .embeddedAPIKey {
                HStack(spacing: 8) {
                    Text("Token Provider")
                    Spacer()
                    Button(hasKeyForSelectedProvider ? "Change Key…" : "Set Key…") {
                        editingFXAPIKey.toggle()
                    }
                    Picker(
                        "Token provider",
                        selection: Binding(
                            get: { activeAPIKeyProvider },
                            set: { next in
                                app.setFXProvider(next)
                                editingFXAPIKey = app.fxAPIKeyProvider != next || app.fxKeychainAPIKey == nil
                                fxAPIKeyInput = ""
                            }
                        )
                    ) {
                        ForEach(FXProvider.apiKeyProviders) { provider in
                            Text(provider.label).tag(provider)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }

                if editingFXAPIKey {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            SecureField(
                                "\(activeAPIKeyProvider.label) API key",
                                text: $fxAPIKeyInput,
                                prompt: Text(activeAPIKeyProvider.apiKeyPlaceholder)
                            )
                            .onSubmit { saveFXAPIKey(for: activeAPIKeyProvider) }
                            Button("Save") { saveFXAPIKey(for: activeAPIKeyProvider) }
                                .disabled(fxAPIKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        HStack(spacing: 10) {
                            Spacer()
                            if app.fxKeychainAPIKey != nil {
                                Button("Remove") {
                                    editingFXAPIKey = false
                                    fxAPIKeyInput = ""
                                    Task { await app.clearFXAPIKey() }
                                }
                                .font(.caption)
                            }
                            Button("Cancel") {
                                editingFXAPIKey = false
                                fxAPIKeyInput = ""
                            }
                            .font(.caption)
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                Text(fxStatusSummary(snapshot: snapshot, effectiveMode: effectiveMode, activeSource: activeSource))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if isOAuthAuthenticated && app.fxLoginSession == nil {
                    Button("Sign Out") {
                        Task { await app.signOutFX() }
                    }
                    .controlSize(.small)
                }
            }

            if let error = app.fxError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("fx")
        } footer: {
            Text(fxFooterText(for: effectiveMode))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func fxFooterText(for effectiveMode: FXRuntimeMethod) -> String {
        switch effectiveMode {
        case .local, .auto:
            "Uses your local fx CLI and its ~/.fx sign-in for MCP previews. Auto prefers Local CLI and falls back to Embedded."
        case .embeddedOAuth:
            "Uses Review Ninja’s isolated embedded fx runtime with browser sign-in through the app."
        case .embeddedAPIKey:
            "Uses Review Ninja’s isolated embedded fx runtime with an API key stored in your Keychain."
        }
    }

    private func fxStatusSummary(
        snapshot: FXRuntimeSnapshot,
        effectiveMode: FXRuntimeMethod,
        activeSource: FXBinarySource?
    ) -> String {
        let runtimeText: String
        switch activeSource {
        case .local:
            let version = snapshot.localVersion.map { " \($0)" } ?? ""
            runtimeText = "Local CLI\(version)"
        case .embedded:
            let version = snapshot.embeddedVersion.map { " \($0)" } ?? ""
            runtimeText = snapshot.embeddedIsBundled ? "Embedded - bundled\(version)" : "Embedded\(version)"
        case nil:
            switch app.fxRuntimeMethod {
            case .local:
                return "Local fx CLI not found. Install from fx.sh or switch to Auto or Embedded."
            case .embeddedOAuth:
                return "Embedded fx is not downloaded yet. Click Download… or Sign In… to install it."
            case .embeddedAPIKey:
                return "Embedded fx is not downloaded yet. Click Download… to install it."
            case .auto:
                return "No fx runtime detected. Click Download… or Sign In… to use Embedded fx."
            }
        }

        if effectiveMode == .embeddedAPIKey {
            if let provider = snapshot.savedAPIKeyProvider, snapshot.hasSavedAPIKey {
                return "\(runtimeText) · \(provider.label) API key saved"
            }
            return "\(runtimeText) · No API key saved"
        }

        if let status = snapshot.status, status.authenticated {
            if let team = status.team, !team.isEmpty {
                return "\(runtimeText) · Signed in (\(team))"
            }
            return "\(runtimeText) · Signed in (\(status.auth))"
        }
        return effectiveMode == .local
            ? "\(runtimeText) · Not signed in (run fx login in Terminal)"
            : "\(runtimeText) · Not signed in"
    }

    private func saveFXAPIKey(for provider: FXProvider) {
        let key = fxAPIKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        editingFXAPIKey = false
        fxAPIKeyInput = ""
        Task { await app.saveFXAPIKey(key, for: provider) }
    }

    private func submitFXManualInput() {
        let value = fxManualCodeInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        fxManualCodeInput = ""
        app.submitFXLoginManualInput(value)
    }

    /// Button placed to the left of the GitHub dropdown whenever the active choice needs user interaction.
    @ViewBuilder private var githubActionButton: some View {
        let detected = app.detectedGitHubLogins
        let effective = app.githubLoginMethod == .auto ? detected.autoMethod : app.githubLoginMethod
        switch effective {
        case .token:
            Button(detected.hasKeychainToken ? "Change Token…" : "Set Token…") {
                editingGitHubToken.toggle()
            }
            .disabled(app.isSigningIn)
        case .cli:
            if !detected.cliInstalled {
                Button("Install gh…") { Credentials.startCLILoginFlow() }
            } else if !detected.cliAuthenticated {
                Button("Sign In…") {
                    waitingForCLILogin = true
                    Credentials.startCLILoginFlow()
                }
            } else if case .signedIn(_, .cli) = app.session {
                EmptyView()
            } else {
                Button("Sign In") {
                    Task { await app.signInWithCLI() }
                }
                .disabled(app.isSigningIn)
            }
        case nil:
            if app.githubLoginMethod == .auto {
                Button("Sign In…") {
                    if detected.cliInstalled {
                        waitingForCLILogin = true
                        Credentials.startCLILoginFlow()
                    } else {
                        editingGitHubToken = true
                    }
                }
                .disabled(app.isSigningIn)
            }
        case .environment, .auto:
            EmptyView()
        }
    }

    private var githubStatusFallback: String {
        switch app.githubLoginMethod {
        case .auto:
            "Not signed in. Auto checks GITHUB_TOKEN, GitHub CLI, then a saved Personal Access Token."
        case .cli:
            app.detectedGitHubLogins.cliInstalled
                ? "GitHub CLI is not signed in. Click Sign In… to run gh auth login."
                : "GitHub CLI (gh) was not found on this Mac."
        case .token:
            "Enter a Personal Access Token with the “repo” scope. It is stored in your Keychain."
        case .environment:
            "GITHUB_TOKEN is not set in this process’s environment."
        }
    }

    /// Button placed to the left of the Cursor dropdown whenever the active choice needs user interaction.
    @ViewBuilder private var cursorActionButton: some View {
        let detected = app.detectedCursorLogins
        let effective = app.cursorLoginMethod == .auto ? detected.autoMethod : app.cursorLoginMethod
        if effective == .keychain || (app.cursorLoginMethod == .auto && effective == nil) {
            Button(detected.hasKeychainKey ? "Change Key…" : "Set Key…") {
                editingCursorKey.toggle()
            }
        }
    }

    private func saveGitHubToken() {
        let token = githubTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        githubTokenInput = ""
        Task {
            await app.signIn(pastedToken: token)
            if app.signInError == nil {
                editingGitHubToken = false
            }
        }
    }

    private func saveCursorKey() {
        let key = cursorKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        app.saveCursorAPIKey(key)
        cursorKeyInput = ""
        editingCursorKey = false
    }

    private func toggleTriage(_ id: String) {
        if expandedTriage.remove(id) == nil { expandedTriage.insert(id) }
    }

    @ViewBuilder private var triage: some View {
        Section {
            if app.triageLists.isEmpty {
                Text("No triage lists yet.")
                    .foregroundStyle(.secondary)
            } else {
                triageSectionList
            }
        } header: {
            Text("Lists")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                Button("New List") {
                    let list = app.addTriageList(TriageList())
                    withAnimation(.snappy(duration: 0.2)) { _ = expandedTriage.insert(list.id) }
                }
                Text("Top to bottom, as Triage lists them; drag the handles to reorder them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }

        Section {
            Picker(
                "Row layout",
                selection: Binding(get: { app.triageRowStyle }, set: { app.setTriageRowStyle($0) })
            ) {
                Text("Comfortable (two-line)").tag(TriageRowStyle.comfortable)
                Text("Compact (single-line)").tag(TriageRowStyle.compact)
            }
            Toggle(
                "Hide pinned pull requests",
                isOn: Binding(get: { app.triageHidePinned }, set: { app.setTriageHidePinned($0) })
            )
        } header: {
            Text("Display")
        } footer: {
            Text(
                "Comfortable shows two-line rows with full metadata and labels. "
                    + "Compact fits more pull requests on screen in a single line."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private static let triageListSpace = "triage-lists"

    private var triageSectionList: some View {
        let ids = app.triageLists.map(\.id)
        let order = triageDrag?.order ?? ids
        let byID = Dictionary(uniqueKeysWithValues: app.triageLists.map { ($0.id, $0) })
        return VStack(spacing: 0) {
            ForEach(Array(order.enumerated()), id: \.element) { index, id in
                if let list = byID[id] {
                    let dragging = triageDrag?.id == id
                    let belowDragged = index > 0 && triageDrag.map { $0.order[index - 1] == $0.id } == true
                    triageRow(list, ids: ids)
                        .padding(.vertical, 7)
                        .background {
                            GeometryReader { geometry in
                                Color.clear.preference(key: TriageRowHeights.self, value: [id: geometry.size.height])
                            }
                        }
                        .overlay(alignment: .top) {
                            if index > 0 && !dragging && !belowDragged { Divider() }
                        }
                        .background {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color(nsColor: .controlBackgroundColor))
                                .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
                                .padding(.horizontal, -6)
                                .opacity(dragging ? 1 : 0)
                        }
                        .offset(y: triageDrag.map { dragging ? triageOffset(of: $0) : 0 } ?? 0)
                        .zIndex(dragging ? 1 : 0)
                }
            }
        }
        .coordinateSpace(name: Self.triageListSpace)
        .onPreferenceChange(TriageRowHeights.self) { triageRowHeights = $0 }
        .padding(.vertical, -8)
    }

    private func triageTop(of id: String, in order: [String]) -> CGFloat {
        order.prefix { $0 != id }.reduce(0) { $0 + (triageRowHeights[$1] ?? 0) }
    }

    private func triageOffset(of drag: SectionDrag) -> CGFloat {
        let total = drag.start.reduce(0) { $0 + (triageRowHeights[$1] ?? 0) }
        let wanted = triageTop(of: drag.id, in: drag.start) + drag.translation
        let clamped = min(max(wanted, 0), total - (triageRowHeights[drag.id] ?? 0))
        return clamped - triageTop(of: drag.id, in: drag.order)
    }

    private func reorderTriage(_ id: String, ids: [String]) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.triageListSpace))
            .onChanged { value in
                var current = triageDrag ?? SectionDrag(id: id, start: ids, order: ids, translation: 0)
                current.translation = value.translation.height
                let center =
                    triageTop(of: id, in: current.start) + current.translation + (triageRowHeights[id] ?? 0) / 2
                let order = dragOrder(
                    current.start, moving: id, center: center, heights: triageRowHeights.mapValues(Double.init))
                if order == current.order {
                    triageDrag = current
                } else {
                    current.order = order
                    withAnimation(Self.reorderAnimation) { triageDrag = current }
                }
            }
            .onEnded { _ in
                guard let current = triageDrag else { return }
                if current.order != current.start { app.setTriageListOrder(current.order) }
                withAnimation(Self.reorderAnimation) { triageDrag = nil }
            }
    }

    private func triageRow(_ list: TriageList, ids: [String]) -> some View {
        let open = expandedTriage.contains(list.id)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .frame(width: 12)
                    Text(list.displayName).fontWeight(open ? .semibold : .regular)
                    if !list.isConfigured {
                        Text("No filters yet").font(.caption).foregroundStyle(.tertiary)
                    } else if list.useRawQuery {
                        Text("GitHub query").font(.caption).foregroundStyle(.tertiary)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.snappy(duration: 0.2)) { toggleTriage(list.id) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .help(open ? "Click to close" : "Click to configure")

                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(triageDrag?.id == list.id ? .secondary : .tertiary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
                    .onHover { inside in inside ? NSCursor.openHand.push() : NSCursor.pop() }
                    .gesture(reorderTriage(list.id, ids: ids))
                    .help("Drag to reorder")
                    .accessibilityLabel("Reorder \(list.displayName)")
            }
            .contextMenu {
                if let up = moveSection(ids, list.id, by: -1) { Button("Move Up") { app.setTriageListOrder(up) } }
                if let down = moveSection(ids, list.id, by: 1) {
                    Button("Move Down") { app.setTriageListOrder(down) }
                }
                Divider()
                Button("Delete", role: .destructive) { app.removeTriageList(list.id) }
            }

            if open {
                TriageListEditor(
                    app: app,
                    list: list,
                    showNameField: true,
                    onDelete: {
                        expandedTriage.remove(list.id)
                        app.removeTriageList(list.id)
                    }
                ) {
                    withAnimation(.snappy(duration: 0.2)) { toggleTriage(list.id) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08))
                }
            }
        }
    }

    @ViewBuilder private var search: some View {
        Section {
            Picker(
                "Context lines",
                selection: Binding(get: { app.searchContext }, set: { app.setSearchContext($0) })
            ) {
                ForEach(0...maxSearchContext, id: \.self) { Text(String($0)).tag($0) }
            }
        } footer: {
            Text("Lines shown above and below each match when searching the repository.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func title(_ id: String) -> String {
        if let custom = app.customSections.first(where: { $0.id == id }) { return custom.name }
        if let inbox = InboxSectionID(rawValue: id) { return inbox.title }
        if id == AppModel.cursorSectionID { return "In Development" }
        return id == "pinned" ? "Pinned" : "Recents"
    }

    private func toggle(_ id: String) {
        if expanded.remove(id) == nil { expanded.insert(id) }
    }

    /// Opens up the section Settings was asked to show.
    private func openEditingSection() {
        guard let id = app.editingSectionID else { return }
        expanded.insert(id)
        app.editingSectionID = nil
    }

    @ViewBuilder private var sidebar: some View {
        Section {
            sectionList
        } header: {
            Text("Sections")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                Button("New Section") { app.addCustomSection() }
                Text(
                    "Top to bottom, as the sidebar lists them; drag the handles to reorder them. Your own sections "
                        + "list the open pull requests matching any of their rules."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    /// The sections as rows of one list, so a row being dragged can float over the others as they make way.
    private var sectionList: some View {
        let ids = app.sectionIDs
        let order = drag?.order ?? ids
        return VStack(spacing: 0) {
            ForEach(Array(order.enumerated()), id: \.element) { index, id in
                let dragging = drag?.id == id
                let belowDragged = index > 0 && drag.map { $0.order[index - 1] == $0.id } == true
                sectionRow(id, ids: ids)
                    .padding(.vertical, 7)
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(key: RowHeights.self, value: [id: geometry.size.height])
                        }
                    }
                    .overlay(alignment: .top) {
                        if index > 0 && !dragging && !belowDragged { Divider() }
                    }
                    .background {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color(nsColor: .controlBackgroundColor))
                            .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
                            .padding(.horizontal, -6)
                            .opacity(dragging ? 1 : 0)
                    }
                    .offset(y: drag.map { dragging ? offset(of: $0) : 0 } ?? 0)
                    .zIndex(dragging ? 1 : 0)
            }
        }
        .coordinateSpace(name: Self.listSpace)
        .onPreferenceChange(RowHeights.self) { rowHeights = $0 }
        // The Form pads its row as well as each section row padding itself.
        .padding(.vertical, -8)
    }

    private static let listSpace = "sections"
    private static let reorderAnimation = Animation.snappy(duration: 0.2)

    private func top(of id: String, in order: [String]) -> CGFloat {
        order.prefix { $0 != id }.reduce(0) { $0 + (rowHeights[$1] ?? 0) }
    }

    /// How far the dragged row sits from its place in the order so far, keeping it under the pointer and
    /// within the list.
    private func offset(of drag: SectionDrag) -> CGFloat {
        let total = drag.start.reduce(0) { $0 + (rowHeights[$1] ?? 0) }
        let wanted = top(of: drag.id, in: drag.start) + drag.translation
        let clamped = min(max(wanted, 0), total - (rowHeights[drag.id] ?? 0))
        return clamped - top(of: drag.id, in: drag.order)
    }

    private func reorder(_ id: String, ids: [String]) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.listSpace))
            .onChanged { value in
                var current = drag ?? SectionDrag(id: id, start: ids, order: ids, translation: 0)
                current.translation = value.translation.height
                let center = top(of: id, in: current.start) + current.translation + (rowHeights[id] ?? 0) / 2
                let order = dragOrder(
                    current.start, moving: id, center: center, heights: rowHeights.mapValues(Double.init))
                if order == current.order {
                    drag = current
                } else {
                    current.order = order
                    withAnimation(Self.reorderAnimation) { drag = current }
                }
            }
            .onEnded { _ in
                guard let current = drag else { return }
                if current.order != current.start { app.setSectionOrder(current.order) }
                withAnimation(Self.reorderAnimation) { drag = nil }
            }
    }

    /// One row per section, holding its editor while it is open so the section reads as one block.
    private func sectionRow(_ id: String, ids: [String]) -> some View {
        let custom = app.customSections.first(where: { $0.id == id })
        let open = custom != nil && expanded.contains(id)
        let hidden = app.hiddenSections.contains(id)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .frame(width: 12)
                        .opacity(custom == nil ? 0 : 1)
                    if let custom {
                        Text(custom.name).fontWeight(open ? .semibold : .regular).opacity(hidden ? 0.5 : 1)
                        if hidden {
                            Text("Hidden").font(.caption).foregroundStyle(.tertiary)
                        } else if custom.rules.isEmpty {
                            Text("No rules yet").font(.caption).foregroundStyle(.tertiary)
                        }
                        Spacer()
                    } else {
                        Text(title(id)).foregroundStyle(.secondary).opacity(hidden ? 0.5 : 1)
                        Text(hidden ? "Hidden" : "Built in").font(.caption).foregroundStyle(.tertiary)
                        Spacer()
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    guard custom != nil else { return }
                    withAnimation(.snappy(duration: 0.2)) { toggle(id) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(custom == nil ? [] : .isButton)
                .help(custom == nil ? "" : open ? "Click to close" : "Click to edit")
                Button {
                    app.setSectionHidden(id, !hidden)
                } label: {
                    Image(systemName: hidden ? "eye.slash" : "eye")
                        .foregroundStyle(.tertiary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(hidden ? "Show in the sidebar" : "Hide from the sidebar")
                .accessibilityLabel(hidden ? "Show \(title(id))" : "Hide \(title(id))")
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(drag?.id == id ? .secondary : .tertiary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
                    .onHover { inside in inside ? NSCursor.openHand.push() : NSCursor.pop() }
                    .gesture(reorder(id, ids: ids))
                    .help("Drag to reorder")
                    .accessibilityLabel("Reorder \(title(id))")
            }
            .contextMenu {
                if let up = moveSection(ids, id, by: -1) { Button("Move Up") { app.setSectionOrder(up) } }
                if let down = moveSection(ids, id, by: 1) { Button("Move Down") { app.setSectionOrder(down) } }
            }
            if let custom, open {
                SectionEditor(app: app, section: custom) {
                    withAnimation(.snappy(duration: 0.2)) { toggle(id) }
                }
            }
        }
    }
}

/// A section row being dragged: the order when it started, the order it would be dropped in, and how far
/// the pointer has moved.
private struct SectionDrag: Equatable {
    var id: String
    var start: [String]
    var order: [String]
    var translation: CGFloat
}

private struct RowHeights: PreferenceKey {
    static let defaultValue: [String: CGFloat] = [:]

    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue()) { $1 }
    }
}

private struct TriageRowHeights: PreferenceKey {
    static let defaultValue: [String: CGFloat] = [:]

    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue()) { $1 }
    }
}

/// A custom section's name and rules, matching the Triage configure panel's single-spine pill editor.
private struct SectionEditor: View {
    let app: AppModel
    let section: CustomSection
    let onDone: () -> Void

    private static let labelWidth: CGFloat = 82

    @State private var nameDraft: String
    @State private var queryDraft: String
    @State private var doneHovered = false
    @FocusState private var focusedField: Field?

    private enum Field: Hashable { case name, query }

    init(app: AppModel, section: CustomSection, onDone: @escaping () -> Void) {
        self.app = app
        self.section = section
        self.onDone = onDone
        _nameDraft = State(initialValue: section.name)
        _queryDraft = State(initialValue: section.rules.query)
    }

    private func setRules(_ change: @escaping (inout PriorityRules) -> Void) {
        app.updateCustomSection(section.id) { change(&$0.rules) }
    }

    private func commitName() {
        let trimmed = nameDraft.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            nameDraft = section.name
        } else if trimmed != section.name {
            app.updateCustomSection(section.id) { $0.name = trimmed }
        }
    }

    private func commitQuery() {
        let trimmed = queryDraft.trimmingCharacters(in: .whitespaces)
        if trimmed != section.rules.query {
            setRules { $0.query = trimmed }
        }
    }

    private func commitAll() {
        commitName()
        commitQuery()
    }

    private func rowLabel(_ title: String, help: String, topPadding: CGFloat = 0) -> some View {
        Text(title)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .frame(width: Self.labelWidth, alignment: .trailing)
            .padding(.top, topPadding)
            .help(help)
    }

    var body: some View {
        let rules = section.rules
        VStack(alignment: .leading, spacing: 0) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 11) {
                GridRow(alignment: .center) {
                    rowLabel("Name", help: "The section's title in the sidebar.")
                    TextField("Name", text: $nameDraft, prompt: Text("High Priority"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5))
                        .focused($focusedField, equals: .name)
                        .onSubmit(commitName)
                }

                GridRow(alignment: .center) {
                    Color.clear.frame(width: Self.labelWidth, height: 1)
                    Text("Matches open pull requests matching any of these:")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                }

                GridRow(alignment: .top) {
                    rowLabel("Repositories", help: "Every open pull request in one of them, drafts included.", topPadding: 4)
                    TogglePillPicker(
                        app: app,
                        kind: .repos,
                        placeholder: "Filter or type owner/repo…",
                        values: rules.repos
                    ) { next in setRules { $0.repos = next } }
                }

                GridRow(alignment: .top) {
                    rowLabel("People", help: "Every open pull request one of them wrote, drafts included.", topPadding: 4)
                    TogglePillPicker(
                        app: app,
                        kind: .people,
                        placeholder: "Filter or type username…",
                        values: rules.people,
                        listedRepos: rules.repos
                    ) { next in setRules { $0.people = next } }
                }

                GridRow(alignment: .top) {
                    rowLabel("Labels", help: "Waiting for your review and carrying one of them.", topPadding: 4)
                    TogglePillPicker(
                        app: app,
                        kind: .labels,
                        placeholder: "Filter or type label…",
                        values: rules.labels,
                        listedRepos: rules.repos
                    ) { next in setRules { $0.labels = next } }
                }

                GridRow(alignment: .center) {
                    rowLabel("Review", help: "Your review was requested directly, not through a team.")
                    Toggle(
                        "Asked for your review by name",
                        isOn: Binding(
                            get: { rules.requestedByName },
                            set: { value in setRules { $0.requestedByName = value } }
                        )
                    )
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
                    .help("Your review was requested directly, not through a team.")
                }

                GridRow(alignment: .center) {
                    rowLabel("Search", help: "Any GitHub search, limited to open pull requests.")
                    TextField("Search", text: $queryDraft, prompt: Text("org:acme label:hotfix"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        .focused($focusedField, equals: .query)
                        .onSubmit(commitQuery)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1)

            HStack(spacing: 10) {
                Button {
                    app.deleteCustomSection(section.id)
                } label: {
                    Text("Delete Section")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.diffDel)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .handCursor()

                Spacer()

                Button {
                    commitAll()
                    onDone()
                } label: {
                    Text("Done")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .frame(height: 22)
                        .background(
                            Color.accentColor.opacity(doneHovered ? 0.9 : 1),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .shadow(color: Color.black.opacity(0.18), radius: 1, y: 0.5)
                }
                .buttonStyle(.plain)
                .onHover { doneHovered = $0 }
                .handCursor()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.028), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08))
        }
        .onChange(of: focusedField) { previous, _ in
            if previous == .name { commitName() }
            if previous == .query { commitQuery() }
        }
        .onChange(of: section.name) { _, next in
            if focusedField != .name && nameDraft != next { nameDraft = next }
        }
        .onChange(of: section.rules.query) { _, next in
            if focusedField != .query && queryDraft != next { queryDraft = next }
        }
        .onDisappear(perform: commitAll)
    }
}
