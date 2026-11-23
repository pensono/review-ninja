import Testing

@testable import ReviewCore

struct SectionsTests {
    let ids = ["pinned", "recents", "high", "waiting", "mine"]

    @Test func keepsTheGivenOrderWhenNothingHasBeenArranged() {
        #expect(orderSections([], ids: ids) == ids)
    }

    @Test func followsTheArrangedOrderAndDropsSectionsThatAreGone() {
        #expect(
            orderSections(["mine", "gone", "pinned", "recents", "high", "waiting"], ids: ids)
                == ["mine", "pinned", "recents", "high", "waiting"])
    }

    @Test func putsANewSectionAfterTheOneBeforeIt() {
        let withNew = ["pinned", "recents", "high", "new", "waiting", "mine"]
        #expect(
            orderSections(["mine", "high", "waiting", "pinned", "recents"], ids: withNew)
                == ["mine", "high", "new", "waiting", "pinned", "recents"])
        #expect(orderSections(["recents"], ids: ["pinned", "recents"]) == ["pinned", "recents"])
    }

    @Test func movesPastANeighbor() {
        let order = ["a", "b", "c", "d"]
        #expect(moveSection(order, "b", by: -1) == ["b", "a", "c", "d"])
        #expect(moveSection(order, "b", by: 1) == ["a", "c", "b", "d"])
        #expect(moveSection(order, "a", by: -1) == nil)
        #expect(moveSection(order, "d", by: 1) == nil)
        #expect(moveSection(order, "z", by: 1) == nil)
    }

    @Test func placesADraggedRowPastTheMiddlesAboveIt() {
        let order = ["a", "b", "c", "d"]
        let heights: [String: Double] = ["a": 10, "b": 10, "c": 40, "d": 10]
        #expect(dragOrder(order, moving: "a", center: 5, heights: heights) == order)
        #expect(dragOrder(order, moving: "a", center: 6, heights: heights) == ["b", "a", "c", "d"])
        #expect(dragOrder(order, moving: "a", center: 31, heights: heights) == ["b", "c", "a", "d"])
        #expect(dragOrder(order, moving: "d", center: 2, heights: heights) == ["d", "a", "b", "c"])
        #expect(dragOrder(order, moving: "b", center: 500, heights: heights) == ["a", "c", "d", "b"])
    }

    @Test func stepsOverHiddenSections() {
        let order = ["a", "b", "c", "d"]
        let shown: Set = ["a", "c", "d"]
        #expect(moveSection(order, "c", by: -1, shown: shown) == ["c", "a", "b", "d"])
        #expect(moveSection(order, "a", by: 1, shown: shown) == ["b", "c", "a", "d"])
        #expect(moveSection(["a", "b"], "a", by: 1, shown: ["a"]) == nil)
    }
}
