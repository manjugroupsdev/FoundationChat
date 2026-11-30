import Foundation

// MMS-328: ported from Aivida Airix eb1ecc5 (AX-296 lead workspace).

nonisolated enum MyWorkStageIcon: Equatable { case call, ai, outcome, done }
nonisolated struct MyWorkStageNavigationItem: Equatable {
    let wire: String
    let workState: String
    let label: String
    let icon: MyWorkStageIcon
    let count: Int?
    let selected: Bool
}

/// Presentation only. Existing stage wire values and count meanings are unchanged.
nonisolated enum MyWorkStageNavigation {
    static func items(counts: [String: Int]?, selectedWire: String) -> [MyWorkStageNavigationItem] {
        let lanes: [(String, String, String, MyWorkStageIcon)] = [
            ("yet_to_call", "call_due", "To call", .call),
            ("ai_processing", "ai_processing", "AI", .ai),
            ("outcome_pending", "outcome_pending", "Outcome", .outcome),
            ("completed", "completed", "Done", .done)
        ]
        return lanes.map { wire, workState, label, icon in
            MyWorkStageNavigationItem(wire: wire, workState: workState, label: label,
                icon: icon, count: counts?[wire], selected: wire == selectedWire)
        }
    }
}
