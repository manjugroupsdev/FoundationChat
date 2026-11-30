import Foundation

// AX-244: the telecaller's day from core dashboard/overview (own scope,
// today IST), as the web Telecaller dashboard header shows it (Android
// telecaller/dashboard/DayStats.kt). Foundation-only.

nonisolated struct DayStats: Sendable, Equatable {
    let calls: Int
    let answered: Int
    let missed: Int
    let outbound: Int
    let inbound: Int
    let followupsDueToday: Int
    let followupsOverdue: Int
    let followupsDoneToday: Int

    /// Answer rate in %, or nil with no calls.
    var answerRate: Int? {
        calls > 0 ? Int((Double(answered) * 100 / Double(calls)).rounded()) : nil
    }

    /// "Answered · 67%" / "Answered".
    var answeredLabel: String { answerRate.map { "Answered · \($0)%" } ?? "Answered" }
}

/// `dashboard/overview` data.
nonisolated struct DayStatsRequest: Encodable, Sendable, Equatable {
    let date: String
    var scope = "own"
    var includeUniqueCallDirections = false

    init(dayKey: String) {
        date = dayKey
    }
}

nonisolated enum DayStatsParser {
    static let pollMs: Int64 = 60_000

    static func parse(_ json: MyWorkJSON?) -> DayStats? {
        guard let o = json?.object else { return nil }
        let calls = o["calls"]?.object
        let byStatus = calls?["byStatus"]?.object
        let f = o["followups"]?.object
        if calls == nil && f == nil { return nil }
        func n(_ src: [String: MyWorkJSON]?, _ key: String) -> Int { src.flatMap { MyWorkField.int($0, key) } ?? 0 }
        return DayStats(
            calls: n(calls, "total"),
            answered: n(calls, "answered"),
            missed: n(calls, "abandoned") + n(calls, "noAnswer") + n(byStatus, "mobileMissed"),
            outbound: n(calls, "outbound"),
            inbound: n(calls, "inbound"),
            followupsDueToday: n(f, "todayPending"),
            followupsOverdue: n(f, "pendingOverdue"),
            followupsDoneToday: n(f, "completedToday") + n(f, "actionTakenToday")
        )
    }
}
