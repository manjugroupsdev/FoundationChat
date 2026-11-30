import Foundation

// MMS-328: ported from Aivida Airix eb1ecc5 (AX-296 lead workspace).
// MMS: no field-visit panel (its Airix endpoint is undeployed); History shows
// saved call outcomes only.

nonisolated enum LeadWorkspaceSection: String, CaseIterable, Identifiable, Sendable {
    case summary = "Summary", profile = "Profile", calls = "Calls", verification = "Call verification", history = "History"
    var id: Self { self }
}
nonisolated struct LeadOutcomeHistoryRow: Sendable, Equatable {
    let outcome: String; let notes: String?; let savedBy: String?; let savedAt: Int64?; let callAt: Int64?
}
nonisolated enum LeadOutcomeHistory {
    static let fieldVisitNotice = "Field visit history is not available in this mobile build. This does not mean there are no visits."
    static func rows(_ calls: [TimelineCall]) -> [LeadOutcomeHistoryRow] {
        calls.compactMap { call -> LeadOutcomeHistoryRow? in
            guard let outcome = MyWorkFormat.nonBlank(call.confirmedOutcome) else { return nil }
            return .init(outcome: outcome, notes: MyWorkFormat.nonBlank(call.confirmedRemarks),
                savedBy: MyWorkFormat.nonBlank(call.confirmedByName), savedAt: call.confirmedAt, callAt: call.callAt)
        }.enumerated().sorted {
            let lhs = $0.element.savedAt ?? $0.element.callAt ?? .min
            let rhs = $1.element.savedAt ?? $1.element.callAt ?? .min
            return lhs == rhs ? $0.offset < $1.offset : lhs > rhs
        }.map(\.element)
    }
}
nonisolated enum LeadWorkspaceError: Error { case unavailable }
nonisolated struct LeadReviewBanner: Equatable, Sendable { let title: String; let description: String }
nonisolated enum LeadWorkspaceReview {
    static func call(_ data: LeadTimelineData, entryID: String?) -> TimelineCall? {
        if let entryID { return data.calls.first { $0.callEntryId == entryID } }
        return data.calls.max { ($0.callAt ?? .min) < ($1.callAt ?? .min) }
    }
    static func banner(_ status: String?, call: TimelineCall?) -> LeadReviewBanner? {
        guard let status else { return nil }
        switch status {
        case "completed": return .init(title: "Call review completed", description: "The call review is complete. Saved decisions are listed in Call verification.")
        case "skipped": return .init(title: "No AI review needed", description: "No meaningful conversation or recording is available for this review.")
        case "failed": return .init(title: "AI review unavailable", description: "Review the available call details and confirm the final outcome manually.")
        case "agent_review":
            if MyWorkFormat.nonBlank(call?.summary) == nil { return .init(title: "AI summary unavailable", description: "Review the available recording or call details before confirming the outcome.") }
            return .init(title: "AI review ready", description: "Review the transcript and AI brief, then choose and confirm the final outcome.")
        default: return .init(title: "AI review processing", description: "The review is still processing. Any suggested outcome needs staff confirmation.")
        }
    }
}
nonisolated struct LeadVerificationRequest: Encodable, Sendable, Equatable { let leadId: String }
nonisolated struct VerifiedCall: Sendable, Equatable, Identifiable {
    let id: String; let coreID: String?; let at: Int64?; let status: String?; let agent: String?
    let talkSeconds: Int?; let feedback: String?; let confirmedOutcome: String?; let confirmedNotes: String?
    let confirmedBy: String?; let followupDate: String?; let followupStatus: String?; let objections: [String]; let transcriptPreview: String?
}
nonisolated struct LegacyCallOutcome: Sendable, Equatable, Identifiable {
    let id: String; let kind: String?; let status: String?; let notes: String?; let at: Int64?; let dueDate: String?; let staff: String?
}
nonisolated struct LeadVerification: Sendable, Equatable {
    let calls: [VerifiedCall]; let legacy: [LegacyCallOutcome]
    static func parse(_ raw: MyWorkJSON, leadID: String) throws -> LeadVerification? {
        if raw == .null { return nil }
        guard let root = raw.object, let lead = root["lead"]?.object,
              [text(lead, "_id"), text(lead, "coreLeadId")].contains(leadID),
              let calls = root["calls"]?.array, let legacy = root["legacyFollowups"]?.array else { throw LeadWorkspaceError.unavailable }
        let callRows = try calls.map { value -> VerifiedCall in
            guard let c = value.object, let id = text(c, "callId") else { throw LeadWorkspaceError.unavailable }
            let followup = c["linkedFollowup"]?.object ?? [:]
            return VerifiedCall(id: id, coreID: text(c, "coreCallId"), at: MyWorkField.long(c, "callAt") ?? MyWorkField.long(c, "creationTime"),
                status: text(c, "status"), agent: text(c, "agentName") ?? text(c, "assignedToStaffName") ?? text(c, "agent"),
                talkSeconds: CallTalkTime.parseSeconds(c["talkTime"]), feedback: text(c, "summary"), confirmedOutcome: text(c, "confirmedOutcome"),
                confirmedNotes: text(c, "confirmedNextStep") ?? text(c, "confirmedRemarks"), confirmedBy: text(c, "confirmedByName"),
                followupDate: text(followup, "dueDate"), followupStatus: text(followup, "status"),
                objections: c["objections"]?.array?.compactMap { value in if case .string(let text) = value { return MyWorkFormat.nonBlank(text) }; return nil } ?? [],
                transcriptPreview: text(c, "transcriptPreview"))
        }
        let legacyRows = try legacy.map { value -> LegacyCallOutcome in
            guard let row = value.object, let id = text(row, "_id") else { throw LeadWorkspaceError.unavailable }
            return LegacyCallOutcome(id: id, kind: text(row, "kind"), status: text(row, "status"), notes: text(row, "description") ?? text(row, "notes"),
                at: MyWorkField.long(row, "createdAt"), dueDate: text(row, "dueDate"), staff: text(row, "assignedToStaffName"))
        }
        guard Set(callRows.map(\.id)).count == callRows.count, Set(legacyRows.map(\.id)).count == legacyRows.count else { throw LeadWorkspaceError.unavailable }
        return Self(calls: callRows.sorted { ($0.at ?? .min) > ($1.at ?? .min) }, legacy: legacyRows.sorted { ($0.at ?? .min) > ($1.at ?? .min) })
    }
    private static func text(_ o: [String: MyWorkJSON], _ key: String) -> String? {
        guard case .string(let s)? = o[key] else { return nil }; return MyWorkFormat.nonBlank(s)
    }
}
