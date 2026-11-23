import SwiftUI

/// A small spinner for work that is taking a while: work done within `delay` shows nothing.
/// It keeps its space while hidden, so nothing moves when it appears.
struct SyncSpinner: View {
    var active: Bool
    var delay: Duration = .seconds(1)
    @State private var shown = false

    var body: some View {
        ProgressView()
            .controlSize(.small)
            .opacity(shown ? 1 : 0)
            .accessibilityHidden(!shown)
            .task(id: active) {
                shown = false
                guard active else { return }
                try? await Task.sleep(for: delay)
                if !Task.isCancelled { shown = true }
            }
    }
}
