import Foundation

// MMS-328 (iOS half of MMS-327/328): the post-call outcome, as the MMS web
// My Work outcome console saves it (web my-work-page.tsx outcomeChoices +
// mms-external-leads.tsx flows, core outcomes/save). Ported from Aivida
// Airix iOS (AX-238) and adapted to MMS exactly like the Android port
// (telecaller/outcome/OutcomeLogic.kt + OutcomeRepository.kt, MMS-327):
// Follow-up, SV, CP, Booking, Not Interested (real-estate form), Complaint,
// Job Enquiry, Invalid Lead. No Support / Other topic / Fix a Visit /
// Online Meet on MMS.
//
// Foundation-only: tests/MmsMyWorkLogicTests.swift compiles this file with
// MyWorkModels / MyWorkFormat / MyWorkLeadTimeline and drives OutcomeSaver
// with a fake source.

// MARK: - Flows

/// The MMS outcome cards, in the web's order.
nonisolated enum OutcomeFlow: String, CaseIterable, Sendable, Hashable, Identifiable {
    case followUp, sv, cpVisit, booking, notInterested, complaint, jobEnquiry, invalidLead

    /// Web flow id.
    var id: String {
        switch self {
        case .followUp: return "fu"
        case .sv: return "sv"
        case .cpVisit: return "cp_visit"
        case .booking: return "booking"
        case .notInterested: return "ni"
        case .complaint: return "complaint"
        case .jobEnquiry: return "job_enquiry"
        case .invalidLead: return "invalid_lead"
        }
    }

    var label: String {
        switch self {
        case .followUp: return "Follow-up"
        case .sv: return "SV"
        case .cpVisit: return "CP"
        case .booking: return "Booking"
        case .notInterested: return "Not Interested"
        case .complaint: return "Complaint"
        case .jobEnquiry: return "Job Enquiry"
        case .invalidLead: return "Invalid Lead"
        }
    }

    /// `result` sent to core outcomes/save.
    var result: String {
        switch self {
        case .followUp: return "follow_up"
        case .sv: return "site_visit"
        case .cpVisit: return "client_place_visit"
        case .booking: return "booking"
        case .notInterested: return "not_interested"
        case .complaint: return "complaint"
        case .jobEnquiry: return "job_enquiry"
        case .invalidLead: return "invalid_lead"
        }
    }

    var hint: String {
        switch self {
        case .followUp: return "Call them back at a set time"
        case .sv: return "Fix a site visit"
        case .cpVisit: return "Fix a client place visit"
        case .booking: return "Mark for online booking"
        case .notInterested: return "Tell us why"
        case .complaint: return "Note the complaint"
        case .jobEnquiry: return "Asking about a job"
        case .invalidLead: return "Wrong number or not a lead"
        }
    }

    static let aiIndependentResults: Set<String> = ["invalid_lead", "trash", "job_enquiry", "other_topic"]

    /// Core lets these through while AI is still running (core save.go:65).
    var aiIndependent: Bool { Self.aiIndependentResults.contains(result) }

    static func byId(_ id: String?) -> OutcomeFlow? { allCases.first { $0.id == id } }
}

nonisolated enum FollowUpPriority: String, CaseIterable, Sendable, Hashable {
    case high, medium, low

    var wire: String { rawValue }
    var label: String {
        switch self {
        case .high: return "High"
        case .medium: return "Medium"
        case .low: return "Low"
        }
    }

    var temperature: String {
        switch self {
        case .high: return "hot"
        case .medium: return "warm"
        case .low: return "cold"
        }
    }
}

/// MMS Not Interested: looking for a different property, or another reason (notes).
nonisolated enum NotInterestedMode: String, CaseIterable, Sendable, Hashable {
    case differentProperty, other

    var label: String {
        switch self {
        case .differentProperty: return "Looking for a different property"
        case .other: return "Other reason"
        }
    }
}

/// web PROPERTY_TYPES / PAYMENT_TYPES / NOT_INTERESTED_BUDGET_RANGES
/// (lib/telecaller-not-interested.ts; Android MmsNotInterested).
nonisolated enum MmsNotInterested {
    static let propertyTypes = ["Plot", "Villa", "Apartment"]
    static let paymentTypes = ["Cash", "Loan"]
    static let budgetRanges = [
        "Up to \u{20B9}30 lakhs",
        "\u{20B9}30\u{2013}50 lakhs",
        "\u{20B9}50\u{2013}75 lakhs",
        "\u{20B9}75 lakhs\u{2013}\u{20B9}1 crore",
        "Above \u{20B9}1 crore",
    ]
    static let customBudget = "__custom_budget__"
    static let customBudgetLabel = "Custom entry"

    /// web normalizeNotInterestedDetails: comma list, trimmed, de-duplicated, order kept.
    static func locations(_ raw: String) -> [String] {
        var seen = Set<String>()
        return raw.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// The budget to save: a picked range, or the custom text.
    static func budget(_ draft: OutcomeDraft) -> String {
        (draft.niBudget == customBudget ? draft.niCustomBudget : draft.niBudget)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// A free follow-up slot from core followups/availableSlots.
nonisolated struct FollowUpSlot: Sendable, Hashable {
    let time: String
    let label: String
    let available: Bool
    let reason: String?
}

/// What the outcome sheet collected.
nonisolated struct OutcomeDraft: Sendable, Equatable {
    var flow: OutcomeFlow
    var followUpDate: String? = nil
    var followUpTime: String? = nil
    var priority: FollowUpPriority = .medium
    var notes: String = ""
    /// MMS Not Interested fields (web NotInterested dialog).
    var niMode: NotInterestedMode = .differentProperty
    var niPropertyType: String = ""
    var niLocations: String = ""
    var niPaymentType: String = ""
    var niBudget: String = ""
    var niCustomBudget: String = ""
    /// SV: the MFPL site visit created for this outcome, or the out-of-station GM handoff.
    var createdSiteVisitId: String? = nil
    var createdHandoffId: String? = nil
    /// CP: the Convex clientPlaceVisits id created for this outcome.
    var createdVisitId: String? = nil
    /// "Site visit created." / "CP visit created." once the visit exists.
    var visitSummary: String? = nil
    /// Follow-up already created for this draft (a retry must not create a second).
    var createdFollowupId: String? = nil
    /// eb1ecc5: the staff the first save attempt ran as; a retry by another account is refused.
    var actorKey: String? = nil

    init(
        flow: OutcomeFlow,
        followUpDate: String? = nil,
        followUpTime: String? = nil,
        priority: FollowUpPriority = .medium,
        notes: String = "",
        niMode: NotInterestedMode = .differentProperty,
        niPropertyType: String = "",
        niLocations: String = "",
        niPaymentType: String = "",
        niBudget: String = "",
        niCustomBudget: String = "",
        createdSiteVisitId: String? = nil,
        createdHandoffId: String? = nil,
        createdVisitId: String? = nil,
        visitSummary: String? = nil,
        createdFollowupId: String? = nil
    ) {
        self.flow = flow
        self.followUpDate = followUpDate
        self.followUpTime = followUpTime
        self.priority = priority
        self.notes = notes
        self.niMode = niMode
        self.niPropertyType = niPropertyType
        self.niLocations = niLocations
        self.niPaymentType = niPaymentType
        self.niBudget = niBudget
        self.niCustomBudget = niCustomBudget
        self.createdSiteVisitId = createdSiteVisitId
        self.createdHandoffId = createdHandoffId
        self.createdVisitId = createdVisitId
        self.visitSummary = visitSummary
        self.createdFollowupId = createdFollowupId
    }
}

/// Where the outcome is filed + which lead.
nonisolated struct OutcomeTarget: Sendable, Equatable {
    var leadId: String
    var customerName: String
    var source: MyWorkOutcomeSource
    var callId: String? = nil
    var aiSuggestedOutcome: String? = nil
    var aiConfidence: Double? = nil
    /// A call-review card whose AI analysis isn't ready yet (web locks every card).
    var aiPending = false
    var phone: String? = nil
    var organizationName: String? = nil
    var coreLeadId: String? = nil

    init(
        leadId: String,
        customerName: String,
        source: MyWorkOutcomeSource,
        callId: String? = nil,
        aiSuggestedOutcome: String? = nil,
        aiConfidence: Double? = nil,
        aiPending: Bool = false,
        phone: String? = nil,
        organizationName: String? = nil,
        coreLeadId: String? = nil
    ) {
        self.leadId = leadId
        self.customerName = customerName
        self.source = source
        self.callId = callId
        self.aiSuggestedOutcome = aiSuggestedOutcome
        self.aiConfidence = aiConfidence
        self.aiPending = aiPending
        self.phone = phone
        self.organizationName = organizationName
        self.coreLeadId = coreLeadId
    }

    static func from(_ item: MissionItem) -> OutcomeTarget? {
        guard let leadId = item.leadId ?? item.coreLeadId else { return nil }
        return OutcomeTarget(
            leadId: leadId,
            customerName: MyWorkFormat.displayName(item),
            source: MyWorkFormat.outcomeSource(item),
            callId: item.callId ?? item.coreCallId,
            aiSuggestedOutcome: item.aiSuggestedOutcome,
            aiConfidence: item.aiConfidence,
            aiPending: !OutcomeRules.reviewReady(item),
            phone: item.phone,
            organizationName: item.organizationName,
            coreLeadId: item.coreLeadId
        )
    }

    /// The customer screen's target: the outcome-pending row, else the
    /// viewer's open call review on the timeline (Android outcomeTarget()).
    static func forLead(item: MissionItem?, timeline: LeadTimelineData?) -> OutcomeTarget? {
        if let item, item.workState == "outcome_pending", let target = from(item) { return target }
        guard let data = timeline,
              let review = data.calls.first(where: {
                  $0.callEntryStatus == "agent_review" && $0.confirmedOutcome == nil
                      && MyWorkFormat.nonBlank($0.callEntryId) != nil
              }) else { return nil }
        return OutcomeTarget(
            leadId: data.lead.id,
            customerName: data.lead.contactName ?? item?.clientName ?? "Customer",
            source: MyWorkOutcomeSource(callEntryId: review.callEntryId),
            callId: review.callId,
            aiSuggestedOutcome: item?.aiSuggestedOutcome ?? review.aiAction,
            aiConfidence: item?.aiConfidence,
            phone: data.lead.mobileNumber,
            organizationName: data.lead.organizationName,
            coreLeadId: data.lead.coreLeadId
        )
    }

    /// A lead-only target (outcome right after a call from the customer screen).
    static func forLead(_ lead: TimelineLead) -> OutcomeTarget {
        OutcomeTarget(
            leadId: lead.id,
            customerName: lead.contactName ?? "Customer",
            source: MyWorkOutcomeSource(),
            phone: lead.mobileNumber,
            organizationName: lead.organizationName,
            coreLeadId: lead.coreLeadId
        )
    }
}

// MARK: - Requests

/// `followups/availableSlots`.
nonisolated struct FollowUpSlotsRequest: Encodable, Sendable, Equatable {
    let assignedToStaffId: String
    let dueDate: String
    let leadId: String
}

/// `followups/createRow` for a Follow-up outcome. Nil fields are omitted.
nonisolated struct FollowUpCreateRequest: Encodable, Sendable, Equatable {
    let leadId: String
    let callId: String?
    let kind: String
    let title: String
    let description: String?
    let priority: String
    let dueDate: String?
    let dueTime: String?
}

/// `leads/update` before Not Interested / Complaint / Booking. Nil fields
/// are omitted (Android filters nulls out of the map).
nonisolated struct LeadStatusUpdateRequest: Encodable, Sendable, Equatable {
    let id: String
    let followUpStatus: String
    let followUpRemarks: String?
    /// Not Interested, different property: "Kovai, Salem".
    var locationPreferred: String? = nil
    /// Not Interested, different property: the budget range or custom text.
    var budget: String? = nil
}

/// `outcomes/save` (the idempotency key is added by the client). Nil fields
/// are omitted.
nonisolated struct OutcomeSaveRequest: Encodable, Sendable, Equatable {
    let leadId: String
    let workItemId: String?
    let callEntryId: String?
    let sourceFollowupId: String?
    let sourceAbandonedCallId: String?
    let result: String
    let temperature: String?
    let remarks: String?
    let linkedFollowupId: String?
    /// CP: the client place visit created for this outcome.
    var mfplCpVisitId: String? = nil
    /// SV: the MFPL site visit created for this outcome.
    var mfplSiteVisitId: String? = nil
    /// SV: the out-of-station GM handoff requested instead of a visit.
    var mfplHandoffId: String? = nil
}

/// `followups/updateRow` (Reschedule on the not-connected card).
nonisolated struct FollowUpRescheduleRequest: Encodable, Sendable, Equatable {
    let id: String
    let dueDate: String
    let dueTime: String
}

/// Receipt from core outcomes/save.
nonisolated struct OutcomeReceipt: Sendable, Equatable {
    let applied: Bool
    let result: String?
    let workItemAlreadyClosed: String?
}

// MARK: - Rules

nonisolated enum OutcomeRules {
    /// MMS outcome choices (web my-work-page.tsx outcomeChoices), web order:
    /// FU, SV, CP, Booking, NI, Complaint, Job Enquiry, Invalid Lead.
    static func visibleFlows() -> [OutcomeFlow] { OutcomeFlow.allCases }

    /// web reviewReady: a call-review row unlocks only once AI handed it to the agent.
    static func reviewReady(_ item: MissionItem) -> Bool {
        item.kind != "call_review" || item.reviewStatus == "agent_review" || item.workState == "outcome_pending"
    }

    /// web aividaMyWorkSuggestedFlow, mapped to the MMS cards (Android suggestedFlow).
    static func suggestedFlow(_ aiSuggestedOutcome: String?) -> OutcomeFlow? {
        guard let raw = aiSuggestedOutcome else { return nil }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        switch s {
        case "SV", "SITE_VISIT": return .sv
        case "FIELD_VISIT", "FIX_VISIT", "CP", "CP_VISIT", "CLIENT_PLACE_VISIT": return .cpVisit
        case "BOOKING", "ONLINE_BOOKING": return .booking
        case "FOLLOW_UP", "FOLLOWUP": return .followUp
        case "NOT_INTERESTED": return .notInterested
        case "COMPLAINT": return .complaint
        case "JOB_ENQUIRY": return .jobEnquiry
        case "TRASH", "INVALID", "INVALID_LEAD": return .invalidLead
        default: return nil
        }
    }

    /// "AI suggests SV · 85%" (confidence 0–1 or 0–100), nil when none.
    static func aiSuggestionLine(_ target: OutcomeTarget) -> String? {
        guard let flow = suggestedFlow(target.aiSuggestedOutcome) else { return nil }
        var pct = ""
        if let c = target.aiConfidence, c > 0 {
            pct = " · \(Int((c <= 1 ? c * 100 : c).rounded()))%"
        }
        return "AI suggests \(flow.label)\(pct)"
    }

    static let aiLockMessage =
        "Analysis is still running. Outcome actions will unlock automatically when the review is ready."

    static let svCreateFirst = "Create the site visit or GM handoff before completing this call as Site visit."
    static let cpCreateFirst = "Create the CP visit before completing this call as CP visit."
    static let sessionChanged = "Session changed. Reopen this outcome."

    /// Client checks, same wording as the web / Android; nil when the draft can be saved.
    static func validate(_ draft: OutcomeDraft, nowMs: Int64) -> String? {
        switch draft.flow {
        case .followUp:
            return validateFollowUp(date: draft.followUpDate, time: draft.followUpTime, nowMs: nowMs)
        case .notInterested:
            switch draft.niMode {
            case .other:
                return blank(draft.notes) ? "Enter notes for the not interested reason" : nil
            case .differentProperty:
                if blank(draft.niPropertyType) { return "Select preferred property type" }
                if blank(draft.niBudget) { return "Select budget or choose custom entry" }
                if MmsNotInterested.budget(draft).isEmpty { return "Enter the customer's budget" }
                return nil
            }
        case .sv:
            return MyWorkFormat.nonBlank(draft.createdSiteVisitId) == nil && MyWorkFormat.nonBlank(draft.createdHandoffId) == nil
                ? svCreateFirst : nil
        case .cpVisit:
            return MyWorkFormat.nonBlank(draft.createdVisitId) == nil ? cpCreateFirst : nil
        case .complaint:
            return blank(draft.notes) ? "Enter complaint details" : nil
        case .booking, .jobEnquiry, .invalidLead:
            return nil
        }
    }

    private static func blank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func isVisit(_ flow: OutcomeFlow) -> Bool { flow == .sv || flow == .cpVisit }

    /// web lib/telecaller-followup-schedule.ts.
    static func validateFollowUp(date: String?, time: String?, nowMs: Int64) -> String? {
        guard let date, !date.trimmingCharacters(in: .whitespaces).isEmpty else { return "Pick a follow-up date" }
        guard let time, !time.trimmingCharacters(in: .whitespaces).isEmpty else { return "Pick a follow-up time" }
        guard let at = istMillis(date: date, time: time) else { return "Pick a valid follow-up date and time" }
        if at <= nowMs { return "Choose a future follow-up date and time (India time)" }
        return nil
    }

    /// Epoch ms of an IST `yyyy-MM-dd` + `HH:mm`; nil when not a real date/time.
    static func istMillis(date: String, time: String) -> Int64? {
        let text = "\(date) \(time)"
        let f = formatter("yyyy-MM-dd HH:mm", timeZone: MyWorkFormat.ist)
        f.isLenient = false
        guard let parsed = f.date(from: text), f.string(from: parsed) == text else { return nil }
        return MyWorkFormat.nowMillis(parsed)
    }

    /// Default follow-up day: tomorrow in IST.
    static func tomorrow(nowMs: Int64) -> String {
        MyWorkFormat.dayKey(nowMs + MyWorkFormat.dayMs)
    }

    static func temperature(_ draft: OutcomeDraft) -> String? {
        switch draft.flow {
        case .followUp: return draft.priority.temperature
        case .notInterested: return "cold"
        case .complaint, .cpVisit: return "warm"
        case .sv, .booking: return "hot"
        case .jobEnquiry, .invalidLead: return nil
        }
    }

    /// web encodeNotInterestedRemarks: `NOT_INTERESTED::{...}` for both MMS modes.
    static func mmsNotInterestedRemarks(_ draft: OutcomeDraft) -> String {
        func q(_ text: String) -> String { "\"" + jsonString(text) + "\"" }
        var fields: [String] = []
        if draft.niMode == .other {
            fields.append(#""reasons":["Other"]"#)
            fields.append(#""notes":"# + q(draft.notes.trimmingCharacters(in: .whitespacesAndNewlines)))
        } else {
            fields.append(#""reasons":[]"#)
            let locations = MmsNotInterested.locations(draft.niLocations)
            if !locations.isEmpty {
                fields.append(#""locations":["# + locations.map(q).joined(separator: ",") + "]")
            }
            fields.append(#""propertyType":"# + q(draft.niPropertyType))
            let payment = draft.niPaymentType.trimmingCharacters(in: .whitespacesAndNewlines)
            if !payment.isEmpty { fields.append(#""paymentType":"# + q(payment)) }
            fields.append(#""budgetRange":"# + q(MmsNotInterested.budget(draft)))
        }
        return "NOT_INTERESTED::{" + fields.joined(separator: ",") + "}"
    }

    static func remarks(_ draft: OutcomeDraft) -> String? {
        if draft.flow == .notInterested { return mmsNotInterestedRemarks(draft) }
        let trimmed = draft.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Lead status written before the save (web: Not Interested → rejected,
    /// Complaint → complaints, Booking → online_booking).
    static func leadStatusBeforeSave(_ flow: OutcomeFlow) -> String? {
        switch flow {
        case .notInterested: return "rejected"
        case .complaint: return "complaints"
        case .booking: return "online_booking"
        default: return nil
        }
    }

    /// `leads/update` for the status written before the save (web: Not
    /// Interested also stores locationPreferred + budget for the property
    /// mode; the web's manualProfile.propertyType merge stays web-only, as on
    /// Android, since mobile doesn't hold the lead's profile).
    static func leadStatusRequest(_ target: OutcomeTarget, _ draft: OutcomeDraft) -> LeadStatusUpdateRequest? {
        guard let status = leadStatusBeforeSave(draft.flow) else { return nil }
        var request = LeadStatusUpdateRequest(id: target.leadId, followUpStatus: status, followUpRemarks: remarks(draft))
        if draft.flow == .notInterested && draft.niMode == .differentProperty {
            let locations = MmsNotInterested.locations(draft.niLocations)
            request.locationPreferred = locations.isEmpty ? nil : locations.joined(separator: ", ")
            let budget = MmsNotInterested.budget(draft)
            request.budget = budget.isEmpty ? nil : budget
        }
        return request
    }

    static func followUpRequest(_ target: OutcomeTarget, _ draft: OutcomeDraft) -> FollowUpCreateRequest {
        let description = draft.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return FollowUpCreateRequest(
            leadId: target.leadId,
            callId: target.callId,
            kind: "call_back",
            title: "Follow up with customer",
            description: description.isEmpty ? nil : description,
            priority: draft.priority.wire,
            dueDate: draft.followUpDate,
            dueTime: draft.followUpTime
        )
    }

    static func saveRequest(_ target: OutcomeTarget, _ draft: OutcomeDraft, linkedFollowupId: String?) -> OutcomeSaveRequest {
        OutcomeSaveRequest(
            leadId: target.leadId,
            workItemId: target.source.workItemId,
            callEntryId: target.source.callEntryId,
            sourceFollowupId: target.source.sourceFollowupId,
            sourceAbandonedCallId: target.source.sourceAbandonedCallId,
            result: draft.flow.result,
            temperature: temperature(draft),
            remarks: remarks(draft),
            linkedFollowupId: linkedFollowupId,
            mfplCpVisitId: draft.flow == .cpVisit ? MyWorkFormat.nonBlank(draft.createdVisitId) : nil,
            mfplSiteVisitId: draft.flow == .sv ? MyWorkFormat.nonBlank(draft.createdSiteVisitId) : nil,
            mfplHandoffId: draft.flow == .sv ? MyWorkFormat.nonBlank(draft.createdHandoffId) : nil
        )
    }

    /// web routes/outcomes.ts key: `outcome:<leadId>:<fnv1a32 of the payload + minute>`.
    /// The same save retried within the minute replays the stored receipt
    /// instead of conflicting. Parts in Android's order (… mfplSiteVisitId,
    /// mfplCpVisitId, mfplHandoffId, staffId, minute).
    static func idempotencyKey(_ request: OutcomeSaveRequest, staffId: String?, nowMs: Int64) -> String {
        let parts: [String] = [
            request.leadId, request.workItemId ?? "", request.callEntryId ?? "", request.sourceFollowupId ?? "",
            request.sourceAbandonedCallId ?? "", request.result, request.temperature ?? "", request.remarks ?? "",
            request.linkedFollowupId ?? "", request.mfplSiteVisitId ?? "", request.mfplCpVisitId ?? "",
            request.mfplHandoffId ?? "", staffId ?? "", String(nowMs / 60_000),
        ]
        let json = "[" + parts.map { "\"" + jsonString($0) + "\"" }.joined(separator: ",") + "]"
        return "outcome:\(request.leadId):\(fnv1a32(json))"
    }

    static func fnv1a32(_ text: String) -> String {
        var hash: UInt32 = 0x811c_9dc5
        for byte in text.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 0x0100_0193
        }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: max(0, 8 - hex.count)) + hex
    }

    /// The inside of a JSON string literal, escaped like JSON.stringify.
    static func jsonString(_ value: String) -> String {
        var out = ""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if scalar.value < 0x20 {
                    let hex = String(scalar.value, radix: 16)
                    out += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out
    }

    /// "2:30 PM" for a slot time "14:30".
    static func slotLabel(_ time: String) -> String {
        let utc = TimeZone(secondsFromGMT: 0)!
        guard let date = formatter("HH:mm", timeZone: utc).date(from: time) else { return time }
        return formatter("h:mm a", timeZone: utc).string(from: date)
    }

    /// "Fri, 27 Nov" for a day key.
    static func prettyDay(_ dayKey: String) -> String {
        guard let day = MyWorkFormat.dayDate(dayKey) else { return dayKey }
        return formatter("EEE, dd MMM", timeZone: MyWorkFormat.ist).string(from: day)
    }

    /// Free slots still in the future (the sheet's time chips).
    static func freeSlots(_ slots: [FollowUpSlot], day: String, nowMs: Int64) -> [FollowUpSlot] {
        slots.filter { $0.available && (istMillis(date: day, time: $0.time) ?? 0) > nowMs }
    }

    /// Notes field placeholder per flow; nil hides the field (Android renderForm).
    static func notesHint(_ draft: OutcomeDraft) -> String? {
        switch draft.flow {
        case .followUp: return "Description (optional)"
        case .complaint: return "Complaint details"
        case .sv, .cpVisit: return "Notes (optional)"
        case .booking: return "Remarks (optional)"
        case .notInterested: return draft.niMode == .other ? "Notes for the not interested reason" : nil
        case .jobEnquiry, .invalidLead: return nil
        }
    }

    /// SV / CP block text before the visit exists (Android renderForm).
    static func visitPrompt(_ flow: OutcomeFlow) -> String {
        "Create the \(visitNoun(flow)) first (enter the customer's details in the form). The outcome saves right after."
    }

    static func visitNoun(_ flow: OutcomeFlow) -> String { flow == .sv ? "site visit" : "CP visit" }

    static func savedMessage(_ receipt: OutcomeReceipt) -> String {
        receipt.workItemAlreadyClosed != nil ? "Outcome saved (the task was already closed)" : "Outcome saved"
    }

    fileprivate static func formatter(_ pattern: String, timeZone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = timeZone
        f.dateFormat = pattern
        return f
    }
}

// MARK: - Parsers

nonisolated enum OutcomeParsers {
    static func slots(_ json: MyWorkJSON?) -> [FollowUpSlot] {
        guard let list = json?["slots"]?.array else { return [] }
        return list.compactMap { element in
            guard let s = element.object, let time = MyWorkField.str(s, "time") else { return nil }
            return FollowUpSlot(
                time: time,
                label: MyWorkField.str(s, "label") ?? OutcomeRules.slotLabel(time),
                available: MyWorkField.bool(s, "available") ?? false,
                reason: MyWorkField.str(s, "reason")
            )
        }
    }

    /// createRow answers a bare id string (sometimes wrapped); accept both.
    static func followUpId(_ json: MyWorkJSON?) -> String? {
        switch json {
        case .string(let id)?: return MyWorkFormat.nonBlank(id)
        case .number(let n)?: return MyWorkField.numberText(n)
        case .object(let o)?: return MyWorkField.str(o, "id") ?? MyWorkField.str(o, "_id") ?? MyWorkField.str(o, "followupId")
        default: return nil
        }
    }

    static func receipt(_ json: MyWorkJSON?) -> OutcomeReceipt {
        let o = json?.object
        return OutcomeReceipt(
            applied: o.flatMap { MyWorkField.bool($0, "applied") } ?? true,
            result: o.flatMap { MyWorkField.str($0, "result") },
            workItemAlreadyClosed: o.flatMap { MyWorkField.str($0, "workItemAlreadyClosed") }
        )
    }
}

// MARK: - Saver

/// Core calls the outcome sheet needs; a fake in tests.
nonisolated protocol OutcomeSource: Sendable {
    /// Staff id core uses for own-scope slot reads.
    func staffId() async -> String?
    /// eb1ecc5: the signed-in session the save started with (token); a change mid-save stops it.
    func sessionIdentity() async -> String?
    func availableSlots(_ request: FollowUpSlotsRequest) async throws -> [FollowUpSlot]
    func createFollowUp(_ request: FollowUpCreateRequest) async throws -> String
    func updateLeadStatus(_ request: LeadStatusUpdateRequest) async throws
    func saveOutcome(_ request: OutcomeSaveRequest, idempotencyKey: String) async throws -> OutcomeReceipt
    func rescheduleFollowUp(_ request: FollowUpRescheduleRequest) async throws
}

extension OutcomeSource {
    nonisolated func sessionIdentity() async -> String? { await staffId() }
}

/// The follow-up createRow answered without an id.
nonisolated struct OutcomeFollowUpNotCreated: LocalizedError {
    var errorDescription: String? { "The follow-up was not created. Try again." }
}

nonisolated enum OutcomeSaveResult: Sendable, Equatable {
    case saved(OutcomeReceipt)
    case invalid(String)
    /// `draft` carries the created follow-up id so a retry reuses it.
    case failed(String, OutcomeDraft)
}

/// The save, in the web's order:
/// Follow-up → createRow (once per draft) → outcomes/save(linkedFollowupId);
/// Not Interested / Complaint / Booking → leads/update → outcomes/save;
/// SV / CP → outcomes/save with the created visit (the visit is created first
/// in the app's own SV / CP screen); Invalid lead / Job enquiry → outcomes/save.
nonisolated struct OutcomeSaver: Sendable {
    let source: any OutcomeSource
    var clock: @Sendable () -> Int64 = { MyWorkFormat.nowMillis() }

    func save(_ target: OutcomeTarget, _ input: OutcomeDraft) async -> OutcomeSaveResult {
        if let message = OutcomeRules.validate(input, nowMs: clock()) { return .invalid(message) }
        // eb1ecc5: every step runs as the session it started with.
        guard let session = await source.sessionIdentity(), let actor = await source.staffId(),
              input.actorKey == nil || input.actorKey == actor else { return .invalid(OutcomeRules.sessionChanged) }
        func requireCurrent() async throws {
            try Task.checkCancellation()
            guard await source.sessionIdentity() == session else { throw CancellationError() }
        }
        var draft = input
        draft.actorKey = actor
        do {
            try await requireCurrent()
            var linked: String?
            if draft.flow == .followUp {
                if let existing = draft.createdFollowupId {
                    linked = existing
                } else {
                    try await requireCurrent()
                    linked = try await source.createFollowUp(OutcomeRules.followUpRequest(target, draft))
                }
                draft.createdFollowupId = linked
            }
            if let update = OutcomeRules.leadStatusRequest(target, draft) {
                try await requireCurrent()
                try await source.updateLeadStatus(update)
            }
            let request = OutcomeRules.saveRequest(target, draft, linkedFollowupId: linked)
            try await requireCurrent()
            let key = OutcomeRules.idempotencyKey(request, staffId: actor, nowMs: clock())
            let receipt = try await source.saveOutcome(request, idempotencyKey: key)
            return .saved(receipt)
        } catch {
            let described = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            let message = MyWorkFormat.nonBlank(described) ?? "The outcome was not saved. Try again."
            if draft.createdFollowupId != nil && draft.flow == .followUp {
                return .failed(
                    "The follow-up is created, but the call outcome was not saved (\(message)). Press Save again to retry.",
                    draft
                )
            }
            if draft.createdVisitId != nil && draft.flow == .cpVisit {
                return .failed(
                    "The CP visit is created, but the call outcome was not saved (\(message)). Press Save again to retry.",
                    draft
                )
            }
            if (draft.createdSiteVisitId != nil || draft.createdHandoffId != nil) && draft.flow == .sv {
                return .failed(
                    "The site visit is created, but the call outcome was not saved (\(message)). Press Save again to retry.",
                    draft
                )
            }
            return .failed(message, draft)
        }
    }
}

// MARK: - Not connected (AX-159/174, web my-work-retry.ts)

nonisolated struct NotConnectedQuickResult: Sendable, Equatable {
    let item: MissionItem
    let attemptResult: String
    let retryFollowupId: String?
    let retryDueAt: Int64?
}

nonisolated enum NotConnected {
    static let retryResults: Set<String> = ["no_answer", "busy", "switched_off", "zero_talk", "failed"]

    static func attemptLabel(_ result: String?) -> String {
        switch result {
        case "answered": return "Answered"
        case "no_answer": return "No answer"
        case "busy": return "Busy"
        case "switched_off": return "Switched off"
        case "zero_talk": return "No conversation"
        case "failed": return "Call failed"
        default: return "Not connected"
        }
    }

    private static func last10(_ phone: String?) -> String? {
        let digits = (phone ?? "").filter { ("0"..."9").contains($0) }
        guard digits.count >= 10 else { return nil }
        return String(digits.suffix(10))
    }

    /// The 10-digit search query for a phone, nil when it has fewer digits.
    static func searchQuery(_ phone: String?) -> String? { last10(phone) }

    /// The newest attempt on this lead / phone since the call started (2 min
    /// slack), shown only when it settled as not connected.
    static func quickResult(_ items: [MissionItem], leadId: String?, phone: String?, startedAt: Int64) -> NotConnectedQuickResult? {
        let phone10 = last10(phone)
        func matchesLead(_ i: MissionItem, _ lead: String?) -> Bool {
            guard let lead else { return false }
            return i.leadId == lead || i.coreLeadId == lead
        }
        let mine = items.filter { i in
            matchesLead(i, leadId) || (phone10 != nil && last10(i.phone) == phone10)
        }
        let recent = mine.filter { ($0.lastAttemptAt ?? 0) >= startedAt - 120_000 }
        guard let attempt = recent.max(by: { ($0.lastAttemptAt ?? 0) < ($1.lastAttemptAt ?? 0) }),
              let result = attempt.lastAttemptResult, retryResults.contains(result) else { return nil }
        // The retry row may carry only the lead id (no phone): match it on the attempt's lead too.
        let attemptLead = attempt.leadId ?? attempt.coreLeadId
        var seen = Set<String>()
        let related = (mine + items.filter { matchesLead($0, attemptLead) }).filter { seen.insert($0.id).inserted }
        let retry = related.first { $0.autoRetryFollowupId != nil }
            ?? related.first { $0.isAutomaticRetry && $0.workState == "call_due" }
        return NotConnectedQuickResult(
            item: attempt,
            attemptResult: result,
            retryFollowupId: retry?.autoRetryFollowupId ?? (retry?.isAutomaticRetry == true ? retry?.coreFollowupId : nil),
            retryDueAt: retry?.autoRetryDueAt ?? (retry?.isAutomaticRetry == true ? retry?.dueAt : nil)
        )
    }

    /// "No answer · retry at 14:20" / "… automatic retry at 10:00 tomorrow" /
    /// "… no automatic retry scheduled".
    static func line(_ q: NotConnectedQuickResult, nowMs: Int64) -> String {
        let label = attemptLabel(q.attemptResult)
        guard let due = q.retryDueAt else { return "\(label) · no automatic retry scheduled" }
        switch MyWorkFormat.dayKey(due) {
        case MyWorkFormat.dayKey(nowMs):
            return "\(label) · retry at \(MyWorkFormat.timeOnly(due))"
        case MyWorkFormat.dayKey(nowMs + MyWorkFormat.dayMs):
            return "\(label) · automatic retry at \(MyWorkFormat.timeOnly(due)) tomorrow"
        default:
            let f = OutcomeRules.formatter("EEE dd MMM, HH:mm", timeZone: MyWorkFormat.ist)
            return "\(label) · retry \(f.string(from: Date(timeIntervalSince1970: TimeInterval(due) / 1000)))"
        }
    }

    static func title(_ q: NotConnectedQuickResult) -> String {
        "Call not connected · \(MyWorkFormat.displayName(q.item))"
    }
}
