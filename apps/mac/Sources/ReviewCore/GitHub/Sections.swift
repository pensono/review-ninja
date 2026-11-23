import Foundation

/// A sidebar section the viewer defines: pull requests matching any of its rules.
public struct CustomSection: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var rules: PriorityRules

    public init(id: String = "section-\(UUID().uuidString)", name: String = "New Section", rules: PriorityRules = .init())
    {
        self.id = id
        self.name = name
        self.rules = rules
    }

    /// The custom section every viewer starts with, keeping the id High Priority always had.
    public static func highPriority(_ rules: PriorityRules = .init()) -> CustomSection {
        CustomSection(id: "highPriority", name: "High Priority", rules: rules)
    }
}

/// Every section in the order shown: as the viewer arranged them, with any they have not
/// placed, such as a section just added, after the one before it in `ids`.
public func orderSections(_ order: [String], ids: [String]) -> [String] {
    let known = Set(ids)
    var seen = Set<String>()
    var result = order.filter { known.contains($0) && seen.insert($0).inserted }
    for (index, id) in ids.enumerated() where !result.contains(id) {
        let before = ids[..<index].last { result.contains($0) }
        result.insert(id, at: before.flatMap { result.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
    }
    return result
}

/// Where a row being dragged lands: `order` with `id` placed among the others so that its middle, `center`
/// down from the top of the list, falls past the middles of the rows before it. `heights` are the rows'.
public func dragOrder(_ order: [String], moving id: String, center: Double, heights: [String: Double]) -> [String] {
    var rest = order.filter { $0 != id }
    var top = 0.0
    var index = 0
    for other in rest {
        let height = heights[other] ?? 0
        if center <= top + height / 2 { break }
        index += 1
        top += height
    }
    rest.insert(id, at: index)
    return rest
}

/// The order with a section moved past the next one in a direction that `shown` holds,
/// so hidden sections are not counted as a step. Nil when it is already at that end.
public func moveSection(_ order: [String], _ id: String, by delta: Int, shown: Set<String>? = nil) -> [String]? {
    guard var target = order.firstIndex(of: id) else { return nil }
    let shown = shown ?? Set(order)
    repeat { target += delta } while order.indices.contains(target) && !shown.contains(order[target])
    guard order.indices.contains(target) else { return nil }
    let neighbor = order[target]
    var rest = order.filter { $0 != id }
    let at = rest.firstIndex(of: neighbor)! + (delta > 0 ? 1 : 0)
    rest.insert(id, at: at)
    return rest
}
