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
            .frame(width: 460)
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

    @ViewBuilder private var triage: some View {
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
        } footer: {
            Text(
                "Comfortable shows two-line rows with full metadata and labels. "
                    + "Compact fits more pull requests on screen in a single line."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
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

/// A custom section's name and rules, laid out within the section's own row.
private struct SectionEditor: View {
    let app: AppModel
    let section: CustomSection
    let onDone: () -> Void

    private static let labelWidth: CGFloat = 110

    private func setRules(_ change: @escaping (inout PriorityRules) -> Void) {
        app.updateCustomSection(section.id) { change(&$0.rules) }
    }

    private func row(_ label: String, help: String, @ViewBuilder field: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: Self.labelWidth, alignment: .trailing)
                .padding(.top, 5)
                .help(help)
            field()
        }
    }

    private func note(@ViewBuilder content: () -> some View) -> some View {
        content().padding(.leading, Self.labelWidth + 8)
    }

    var body: some View {
        let rules = section.rules
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                row("Name", help: "The section's title in the sidebar.") {
                    RuleField(app: app, label: "Name", prompt: "High Priority", value: section.name) { text in
                        let name = text.trimmingCharacters(in: .whitespaces)
                        if !name.isEmpty { app.updateCustomSection(section.id) { $0.name = name } }
                    }
                }
                note {
                    Text("Lists open pull requests matching any of these:")
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                }
                row("From people", help: "Every open pull request one of them wrote, drafts included.") {
                    TokenSelector(
                        app: app,
                        kind: .people,
                        label: "From people",
                        placeholder: "Select or type username…",
                        values: rules.people,
                        listedRepos: rules.repos
                    ) { next in setRules { $0.people = next } }
                }
                row("In repositories", help: "Every open pull request in one of them, drafts included.") {
                    TokenSelector(
                        app: app,
                        kind: .repos,
                        label: "In repositories",
                        placeholder: "Select or type owner/repo…",
                        values: rules.repos
                    ) { next in setRules { $0.repos = next } }
                }
                row("With labels", help: "Waiting for your review and carrying one of them.") {
                    TokenSelector(
                        app: app,
                        kind: .labels,
                        label: "With labels",
                        placeholder: "Select or type label…",
                        values: rules.labels,
                        listedRepos: rules.repos
                    ) { next in setRules { $0.labels = next } }
                }
                row("Matching search", help: "Any GitHub search, limited to open pull requests.") {
                    RuleField(app: app, label: "Matching search", prompt: "org:acme label:hotfix", value: rules.query) {
                        text in setRules { $0.query = text.trimmingCharacters(in: .whitespaces) }
                    }
                }
                note {
                    Toggle(
                        "Asked for your review by name",
                        isOn: Binding(
                            get: { rules.requestedByName },
                            set: { value in setRules { $0.requestedByName = value } })
                    )
                    .toggleStyle(.checkbox)
                    .help("Your review was requested directly, not through a team.")
                }
            }
            HStack {
                Button("Delete Section", role: .destructive) { app.deleteCustomSection(section.id) }
                Spacer()
                Button("Done", action: onDone)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quinary, in: RoundedRectangle(cornerRadius: 8))
    }
}

/// A text field that applies its value on Return or when left, rather than on every keystroke, and can
/// offer completions for the comma-separated entry being typed.
private struct RuleField: View {
    let app: AppModel
    let label: String
    let prompt: String
    let value: String
    var suggest: SuggestionKind?
    var repos: [String] = []
    let onCommit: (String) -> Void
    @State private var text: String
    @State private var focused = false
    @State private var dismissed = false
    @State private var highlight = 0
    @State private var suggestions: [String] = []

    init(
        app: AppModel, label: String, prompt: String, value: String, suggest: SuggestionKind? = nil,
        repos: [String] = [], onCommit: @escaping (String) -> Void
    ) {
        self.app = app
        self.label = label
        self.prompt = prompt
        self.value = value
        self.suggest = suggest
        self.repos = repos
        self.onCommit = onCommit
        _text = State(initialValue: value)
    }

    private struct Lookup: Equatable {
        var text: String
        var focused: Bool
        var repos: [String]
    }

    private var open: Bool { focused && !dismissed && !suggestions.isEmpty }
    private var active: Int { min(highlight, suggestions.count - 1) }

    var body: some View {
        KeyedTextField(
            text: Binding(get: { text }, set: { edit($0) }), label: label, prompt: prompt,
            suggestions: open ? suggestions : [], highlight: active,
            onFocus: { isFocused in
                focused = isFocused
                if !isFocused { commit() }
            },
            onKey: handle, onPick: accept)
        .frame(maxWidth: .infinity)
        // Shows the saved value once parsed, such as without entries that were not valid.
        .onChange(of: value) { text = value }
        .task(id: Lookup(text: text, focused: focused, repos: repos)) {
            guard let suggest, focused else { return suggestions = [] }
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let found = await app.suggestions(suggest, for: text, listedRepos: repos)
            if !Task.isCancelled { suggestions = found }
        }
    }

    private func edit(_ next: String) {
        text = next
        dismissed = false
        highlight = 0
    }

    private func accept(_ suggestion: String) {
        edit(completeEntry(text, with: suggestion))
    }

    private func handle(_ key: KeyedTextField.Key) -> Bool {
        switch key {
        case .up, .down:
            guard open else { return false }
            highlight = (active + (key == .down ? 1 : -1) + suggestions.count) % suggestions.count
            return true
        case .tab:
            guard open, !typedEntry(text).isEmpty else { return false }
            accept(suggestions[active])
            return true
        case .submit:
            if open {
                accept(suggestions[active])
                return true
            }
            commit()
            return false
        case .cancel:
            guard open else { return false }
            dismissed = true
            return true
        }
    }

    private func commit() {
        if text != value { onCommit(text) }
    }
}

/// The suggestions shown under a rule field.
private struct SuggestionList: View {
    let suggestions: [String]
    let highlight: Int
    let width: CGFloat
    let onPick: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(suggestions.enumerated()), id: \.element) { index, suggestion in
                Text(suggestion)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(index == highlight ? Color.white : Color.primary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        index == highlight ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 4)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture { onPick(suggestion) }
            }
        }
        .padding(4)
        .frame(width: width)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
    }
}

/// An AppKit text field, so the arrows, Return, Tab and Escape can be handled before the field editor's
/// own use of them, and focus is known as soon as it arrives rather than on the first keystroke. Its
/// suggestions float under it in a panel of their own, leaving the layout around it alone.
private struct KeyedTextField: NSViewRepresentable {
    enum Key { case up, down, tab, submit, cancel }

    @Binding var text: String
    let label: String
    let prompt: String
    let suggestions: [String]
    let highlight: Int
    let onFocus: (Bool) -> Void
    /// Whether the key was handled, keeping the field from acting on it too.
    let onKey: (Key) -> Bool
    let onPick: (String) -> Void

    func makeNSView(context: Context) -> FocusReportingField {
        let field = FocusReportingField()
        field.bezelStyle = .roundedBezel
        field.placeholderString = prompt
        field.setAccessibilityLabel(label)
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        field.stringValue = text
        return field
    }

    func updateNSView(_ field: FocusReportingField, context: Context) {
        context.coordinator.parent = self
        field.onFocus = { onFocus(true) }
        if field.stringValue != text {
            field.stringValue = text
            field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        }
        if suggestions.isEmpty {
            context.coordinator.hideSuggestions()
        } else {
            context.coordinator.showSuggestions(below: field) { width in
                SuggestionList(suggestions: suggestions, highlight: highlight, width: width, onPick: onPick)
            }
        }
    }

    static func dismantleNSView(_ field: FocusReportingField, coordinator: Coordinator) {
        coordinator.hideSuggestions()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FocusReportingField, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 200
        return CGSize(width: width, height: nsView.intrinsicContentSize.height)
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: KeyedTextField
        private var panel: SuggestionPanel?
        private var host: FirstMouseHostingView<SuggestionList>?

        init(parent: KeyedTextField) { self.parent = parent }

        func showSuggestions(below field: NSTextField, content: (CGFloat) -> SuggestionList) {
            guard let window = field.window else { return }
            let width = field.bounds.width
            let list = content(width)
            let host = self.host ?? FirstMouseHostingView(rootView: list)
            host.rootView = list
            let panel = self.panel ?? SuggestionPanel(content: host)
            self.host = host
            self.panel = panel
            let height = host.fittingSize.height
            let anchor = window.convertToScreen(field.convert(field.bounds, to: nil))
            panel.setFrame(
                NSRect(x: anchor.minX, y: anchor.minY - 4 - height, width: width, height: height), display: true)
            if panel.parent !== window {
                panel.parent?.removeChildWindow(panel)
                window.addChildWindow(panel, ordered: .above)
            }
            panel.orderFront(nil)
        }

        func hideSuggestions() {
            guard let panel, panel.isVisible else { return }
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            parent.onFocus(true)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            parent.onFocus(false)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): parent.onKey(.up)
            case #selector(NSResponder.moveDown(_:)): parent.onKey(.down)
            case #selector(NSResponder.insertTab(_:)): parent.onKey(.tab)
            case #selector(NSResponder.insertNewline(_:)): parent.onKey(.submit)
            case #selector(NSResponder.cancelOperation(_:)): parent.onKey(.cancel)
            default: false
            }
        }
    }

    final class FocusReportingField: NSTextField {
        var onFocus: (() -> Void)?

        override func becomeFirstResponder() -> Bool {
            let became = super.becomeFirstResponder()
            if became { onFocus?() }
            return became
        }
    }

    /// Never key, so typing stays in the field while the suggestions show.
    final class SuggestionPanel: NSPanel {
        init(content: NSView) {
            super.init(
                contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            contentView = content
            isOpaque = false
            backgroundColor = .clear
            hasShadow = true
            isReleasedWhenClosed = false
            hidesOnDeactivate = true
        }

        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    /// Takes the click that picks a suggestion even though its panel is never key.
    final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}
