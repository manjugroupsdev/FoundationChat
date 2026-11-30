import Foundation

// MMS-328: ported from Aivida Airix eb1ecc5 tests and adapted to the MMS layers.

@main struct MyWorkStageNavigationTests {
    static func main() {
        var count = 0
        func check(_ value: Bool, _ message: String) { precondition(value, message); count += 1 }
        let wires = ["yet_to_call", "ai_processing", "outcome_pending", "completed"]
        let items = MyWorkStageNavigation.items(counts: nil, selectedWire: "outcome_pending")
        check(items.map(\.wire) == wires, "fixed lane order and existing wire values")
        check(items.map(\.workState) == ["call_due", "ai_processing", "outcome_pending", "completed"], "existing work-state values")
        check(items.map(\.label) == ["To call", "AI", "Outcome", "Done"], "short accessible lane labels")
        check(items.map(\.icon) == [.call, .ai, .outcome, .done], "distinct stable icon roles")
        check(items.map(\.selected) == [false, false, true, false], "only selected lane is selected")
        check(items.allSatisfy { $0.count == nil }, "unknown counts are not fabricated zeroes")
        let counts = ["yet_to_call": 23, "ai_processing": 0, "completed": 5]
        let fresh = MyWorkStageNavigation.items(counts: counts, selectedWire: "completed")
        check(fresh.map(\.count) == [23, 0, nil, 5], "zero, missing and positive counts remain distinct")
        check(fresh.map(\.selected) == [false, false, false, true], "count paint follows current selection")
        check(fresh == MyWorkStageNavigation.items(counts: counts, selectedWire: "completed"), "repaint is deterministic")
        check(MyWorkStageNavigation.items(counts: counts, selectedWire: "unknown").allSatisfy { !$0.selected }, "unknown wire never selects a different lane")
        print("MyWorkStageNavigationTests: \(count) checks passed")
    }
}
