import Foundation

private final class Outcome<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T?

    var value: T? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// Runs a read of what was kept to completion before returning, so the first frame can show its result.
/// The read must not need the main actor, which is waiting on it; `limit` bounds how long it holds the
/// window back, after which it gives nil and the caller falls back to loading as usual.
func waitForKept<T>(limit: TimeInterval = 0.3, _ read: @escaping @Sendable () async throws -> T) -> T? {
    let outcome = Outcome<T>()
    let done = DispatchSemaphore(value: 0)
    Task.detached(priority: .userInitiated) {
        outcome.value = try? await read()
        done.signal()
    }
    guard done.wait(timeout: .now() + limit) == .success else { return nil }
    return outcome.value
}
