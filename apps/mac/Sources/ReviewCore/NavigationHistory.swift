import Foundation

/// A place in the app that Back/Forward history can return to: a pull request or session,
/// and optionally a specific file and one-based line number within it.
public struct NavigationLocation: Equatable, Sendable {
    public var pull: PullRef
    public var file: String?
    public var line: Int?

    public init(pull: PullRef, file: String? = nil, line: Int? = nil) {
        self.pull = pull
        self.file = file
        self.line = line
    }
}

/// Back/forward navigation stack for visited locations.
public struct NavigationHistory<Item: Equatable & Sendable>: Equatable, Sendable {
    public private(set) var back: [Item] = []
    public private(set) var forward: [Item] = []
    public private(set) var current: Item?
    public let limit: Int

    public init(limit: Int = 100) {
        self.limit = max(1, limit)
    }

    public var canGoBack: Bool { !back.isEmpty }
    public var canGoForward: Bool { !forward.isEmpty }
    public var previousItem: Item? { back.last }
    public var nextItem: Item? { forward.last }

    /// Records navigating to `item`, pushing the previous item onto `back` and clearing `forward`.
    public mutating func visit(_ item: Item) {
        if current == item { return }
        if let previous = current {
            back.append(previous)
            if back.count > limit {
                back.removeFirst(back.count - limit)
            }
        }
        current = item
        forward.removeAll(keepingCapacity: true)
    }

    /// Moves back to the most recent item matching `isReachable`, skipping any that no longer exist.
    @discardableResult
    public mutating func goBack(where isReachable: (Item) -> Bool = { _ in true }) -> Item? {
        while let candidate = back.popLast() {
            guard isReachable(candidate) else { continue }
            if let previous = current {
                forward.append(previous)
            }
            current = candidate
            return candidate
        }
        return nil
    }

    /// Moves forward to the next item matching `isReachable`, skipping any that no longer exist.
    @discardableResult
    public mutating func goForward(where isReachable: (Item) -> Bool = { _ in true }) -> Item? {
        while let candidate = forward.popLast() {
            guard isReachable(candidate) else { continue }
            if let previous = current {
                back.append(previous)
                if back.count > limit {
                    back.removeFirst(back.count - limit)
                }
            }
            current = candidate
            return candidate
        }
        return nil
    }

    /// Updates the current location in place (for example, refining the line number before a jump).
    public mutating func replaceCurrent(_ item: Item) {
        current = item
    }

    public mutating func clear() {
        back.removeAll()
        forward.removeAll()
        current = nil
    }
}
