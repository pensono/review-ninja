import SwiftUI

struct SignInView: View {
    let app: AppModel
    @State private var token = ""

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "arrow.triangle.pull")
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(Color.accentColor)
            VStack(spacing: 4) {
                Text("Review Ninja").font(.system(size: 22, weight: .semibold))
                Text("Sign in to GitHub to review pull requests.").foregroundStyle(.secondary)
            }

            if Credentials.cliPath != nil {
                Button {
                    Task { await app.signInWithCLI() }
                } label: {
                    Text("Use GitHub CLI Account").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(token.isEmpty ? .defaultAction : nil)

                HStack {
                    VStack { Divider() }
                    Text("or").font(.caption).foregroundStyle(.tertiary)
                    VStack { Divider() }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                SecureField("Personal access token", text: $token)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .onSubmit { signIn() }
                HStack(spacing: 4) {
                    Text("Needs the “repo” scope. Stored in Keychain.")
                    Link("Create a token…", destination: Credentials.githubTokenCreateURL)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Button(action: signIn) {
                    Text("Sign In with Token").frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .disabled(token.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            if app.isSigningIn { ProgressView().controlSize(.small) }
            if let error = app.signInError {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(Color.diffDel)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: 320)
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .disabled(app.isSigningIn)
    }

    private func signIn() {
        let pasted = token
        token = ""
        Task { await app.signIn(pastedToken: pasted) }
    }
}
