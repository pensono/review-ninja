import Foundation
import os

/// The app's loggers, all under one subsystem so Console and `log stream` can show them together.
///
/// What GitHub sends, such as repository names, paths, logins and error messages, is logged with the default
/// privacy, which redacts it from the system log outside a debugging session. The app's own names, statuses,
/// timings and counts are public.
extension Logger {
    public static let subsystem = Bundle.main.bundleIdentifier ?? "dev.reviewninja.mac"

    /// Requests to GitHub and how they went.
    public static let network = Logger(subsystem: subsystem, category: "network")
    /// GitHub's answers kept on disk.
    public static let cache = Logger(subsystem: subsystem, category: "cache")
    /// Signing in and out.
    public static let session = Logger(subsystem: subsystem, category: "session")
    /// Loading and acting on pull requests.
    public static let pull = Logger(subsystem: subsystem, category: "pull")
    /// Preview browser and MCP OAuth discovery/connections.
    public static let preview = Logger(subsystem: subsystem, category: "preview")
}

extension Duration {
    /// Whole milliseconds, for the log.
    public var milliseconds: Int {
        Int(components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000)
    }
}
