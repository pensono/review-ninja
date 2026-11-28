import SwiftUI

/// A spinner for work that is taking a while: work done within `delay` shows nothing, unless it is `immediate`,
/// as work someone asked for is. It keeps its space while hidden, so nothing moves when it appears, unless
/// `keepsSpace` is false.
struct SyncSpinner: View {
    var active: Bool
    var delay: Duration = .seconds(1)
    var immediate = false
    var size: ControlSize = .small
    var keepsSpace = true
    @State private var shown = false

    var body: some View {
        HStack(spacing: 0) {
            if shown || keepsSpace {
                ProgressView()
                    .controlSize(size)
                    .opacity(shown ? 1 : 0)
                    .accessibilityHidden(!shown)
            }
        }
        .task(id: [active, immediate]) {
            guard active else {
                shown = false
                return
            }
            guard !immediate, !shown else {
                shown = true
                return
            }
            try? await Task.sleep(for: delay)
            if !Task.isCancelled { shown = true }
        }
    }
}
