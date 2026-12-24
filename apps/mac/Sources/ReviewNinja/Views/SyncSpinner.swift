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

    private var placeholderSide: CGFloat {
        switch size {
        case .mini: 10
        case .small: 16
        default: 32
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            if shown {
                ProgressView()
                    .controlSize(size)
            } else if keepsSpace {
                Color.clear
                    .frame(width: placeholderSide, height: placeholderSide)
                    .accessibilityHidden(true)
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

/// `content`, such as a checkmark, that turns into a spinner while a change to it is slow to reach GitHub. It keeps
/// the content's space, so nothing around it moves.
struct SlowSwap<Content: View>: View {
    var slow: Bool
    var size: ControlSize = .mini
    @ViewBuilder var content: Content

    var body: some View {
        content
            .opacity(slow ? 0 : 1)
            .scaleEffect(slow ? 0.4 : 1)
            .overlay {
                if slow {
                    ProgressView()
                        .controlSize(size)
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                        .accessibilityLabel("Sending to GitHub")
                }
            }
            .animation(.spring(duration: 0.3, bounce: 0.3), value: slow)
    }
}
