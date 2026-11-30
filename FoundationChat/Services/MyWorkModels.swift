import Foundation

// MMS-328 (iOS half of MMS-327/328): My Work, the telecaller's queue, read
// from telecaller-core `mywork/getMyMission` / `mywork/searchMyMission`
// exactly as the MMS web My Work page and the MMS Android port
// (telecaller/mywork/MyWorkModels.kt) read it. Ported from Aivida Airix iOS.
//
// Foundation-only, no app singletons: tests/MmsMyWorkLogicTests.swift compiles
// this file with swiftc. Every type is `nonisolated` so the app target
// (default MainActor isolation) can use it from any context.

// MARK: - Raw JSON

/// Any JSON value. Core replies are read into this and then field by field
/// (`MissionParser`), so one odd field costs only that field and never the
/// whole list (see the Gson parse traps note: the same rule on iOS).
nonisolated enum MyWorkJSON: Codable, Sendable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([MyWorkJSON])
    case object([String: MyWorkJSON])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([MyWorkJSON].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: MyWorkJSON].self) {
            self = .object(value)
        } else {
            self = .null
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value.isFinite ? value : 0)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    /// Parses JSON text; nil when it is not JSON.
    static func parse(_ data: Data) -> MyWorkJSON? {
        try? JSONDecoder().decode(MyWorkJSON.self, from: data)
    }

    static func parse(_ text: String) -> MyWorkJSON? {
        parse(Data(text.utf8))
    }

    var object: [String: MyWorkJSON]? {
        if case .object(let value) = self { return value }
        return nil
    }

    var array: [MyWorkJSON]? {
        if case .array(let value) = self { return value }
        return nil
    }

    subscript(key: String) -> MyWorkJSON? {
        object?[key]
    }
}

/// Lenient field readers shared by the My Work and timeline parsers
/// (Android MissionParser.str / double / long / int / bool).
nonisolated enum MyWorkField {
    /// A string or number, trimmed; nil when missing, blank or another type.
    static func str(_ o: [String: MyWorkJSON], _ key: String) -> String? {
        let raw: String
        switch o[key] {
        case .string(let value)?: raw = value
        case .number(let value)?: raw = numberText(value)
        default: return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// A finite number, or a string holding one.
    static func number(_ value: MyWorkJSON?) -> Double? {
        let parsed: Double?
        switch value {
        case .number(let n)?: parsed = n
        case .string(let s)?: parsed = Double(s.trimmingCharacters(in: .whitespacesAndNewlines))
        default: parsed = nil
        }
        guard let parsed, parsed.isFinite else { return nil }
        return parsed
    }

    static func double(_ o: [String: MyWorkJSON], _ key: String) -> Double? {
        number(o[key])
    }

    /// Truncated towards zero like Kotlin's toLong(); nil outside Int64.
    static func long(_ o: [String: MyWorkJSON], _ key: String) -> Int64? {
        double(o, key).flatMap(truncated)
    }

    static func int(_ o: [String: MyWorkJSON], _ key: String) -> Int? {
        long(o, key).map { Int($0) }
    }

    static func bool(_ o: [String: MyWorkJSON], _ key: String) -> Bool? {
        if case .bool(let value)? = o[key] { return value }
        return nil
    }

    static func truncated(_ value: Double) -> Int64? {
        guard value.isFinite, abs(value) < 9.0e18 else { return nil }
        return Int64(value.rounded(.towardZero))
    }

    /// `35` for 35.0, `1.5` for 1.5 (Gson's number-as-string).
    static func numberText(_ value: Double) -> String {
        if let whole = truncated(value), Double(whole) == value { return String(whole) }
        return String(value)
    }
}

// MARK: - Filters

/// The four stage tabs. `wire` is core's `stage`.
nonisolated enum WorkStage: String, CaseIterable, Sendable, Hashable {
    case toCall, aiReview, outcome, completed

    var wire: String {
        switch self {
        case .toCall: return "yet_to_call"
        case .aiReview: return "ai_processing"
        case .outcome: return "outcome_pending"
        case .completed: return "completed"
        }
    }

    var label: String {
        switch self {
        case .toCall: return "To call"
        case .aiReview: return "AI review"
        case .outcome: return "Outcome"
        case .completed: return "Completed"
        }
    }

    var workState: String {
        switch self {
        case .toCall: return "call_due"
        case .aiReview: return "ai_processing"
        case .outcome: return "outcome_pending"
        case .completed: return "completed"
        }
    }

    /// Short tab label (Android MyWorkFragment.stageLabels).
    var shortLabel: String {
        switch self {
        case .toCall: return "To call"
        case .aiReview: return "AI"
        case .outcome: return "Outcome"
        case .completed: return "Done"
        }
    }

    static func fromWire(_ value: String?) -> WorkStage? {
        allCases.first { $0.wire == value }
    }
}

/// Work type filter. `wire` is core's `queueFilter`.
nonisolated enum WorkQueue: String, CaseIterable, Sendable, Hashable {
    case all, followup, firstContact, facebook, abandoned, mobileMissed, callReview

    var wire: String {
        switch self {
        case .all: return "all"
        case .followup: return "followup"
        case .firstContact: return "first_contact"
        case .facebook: return "facebook"
        case .abandoned: return "abandoned"
        case .mobileMissed: return "mobile_missed"
        case .callReview: return "call_review"
        }
    }

    var label: String {
        switch self {
        case .all: return "All work"
        case .followup: return "Follow-ups"
        case .firstContact: return "Facebook new leads"
        case .facebook: return "All Facebook leads"
        case .abandoned: return "Abandoned calls"
        case .mobileMissed: return "Mobile missed calls"
        case .callReview: return "Call reviews"
        }
    }

    static func fromWire(_ value: String?) -> WorkQueue? {
        allCases.first { $0.wire == value }
    }
}

/// Order. Core defaults to `desc` when missing, so it is always sent.
nonisolated enum WorkSort: String, CaseIterable, Sendable, Hashable {
    case round, newest, oldest

    var wire: String {
        switch self {
        case .round: return "round"
        case .newest: return "desc"
        case .oldest: return "asc"
        }
    }

    var label: String {
        switch self {
        case .round: return "Round-robin order"
        case .newest: return "Newest call first"
        case .oldest: return "Oldest call first"
        }
    }
}

nonisolated enum WorkDatePreset: String, CaseIterable, Sendable, Hashable {
    case today, yesterday, last7Days, custom

    var label: String {
        switch self {
        case .today: return "Today"
        case .yesterday: return "Yesterday"
        case .last7Days: return "Last 7 days"
        case .custom: return "Custom"
        }
    }
}

nonisolated struct WorkOption: Sendable, Hashable, Identifiable {
    let value: String
    let label: String
    var id: String { value }
}

nonisolated enum MyWorkOptions {
    /// Lead status filter values (MMS web my-work-page.tsx queueStatusOptions;
    /// Android WORK_LEAD_STATUSES, same values, labels and order).
    static let leadStatuses: [WorkOption] = [
        WorkOption(value: "all", label: "All lead statuses"),
        WorkOption(value: "pending", label: "Pending"),
        WorkOption(value: "hot", label: "Hot"),
        WorkOption(value: "warm", label: "Warm"),
        WorkOption(value: "cold", label: "Cold"),
        WorkOption(value: "follow_up", label: "Follow-up"),
        WorkOption(value: "not_interested", label: "Not Interested"),
        WorkOption(value: "no_response", label: "No Response"),
        WorkOption(value: "abandoned", label: "Abandoned"),
        WorkOption(value: "complaint", label: "Complaint"),
        WorkOption(value: "job_enquiry", label: "Job Enquiry"),
        WorkOption(value: "sv_fixed", label: "SV Fixed"),
        WorkOption(value: "cp_fixed", label: "CP Fixed"),
        WorkOption(value: "booking", label: "Booking"),
        WorkOption(value: "trash", label: "Trash / Invalid"),
    ]

    /// The MMS web My Work page has no organisation-type or saved-outcome
    /// filter; the Filters sheet hides both (Android MMS_SHOW_*_FILTER).
    static let showsOrgTypeFilter = false
    static let showsOutcomeFilter = false

    /// Saved-outcome labels (web OUTCOME_FILTER_OPTIONS); on MMS only used to
    /// name a saved outcome, the filter itself is hidden.
    static let outcomes: [WorkOption] = [
        WorkOption(value: "all", label: "All outcomes"),
        WorkOption(value: "follow_up", label: "Follow-up / Online meet"),
        WorkOption(value: "client_place_visit", label: "Field visit"),
        WorkOption(value: "not_interested", label: "Not interested"),
        WorkOption(value: "complaint", label: "Complaint"),
        WorkOption(value: "support", label: "Support"),
        WorkOption(value: "other_topic", label: "Other topic"),
        WorkOption(value: "job_enquiry", label: "Job enquiry"),
        WorkOption(value: "invalid_lead", label: "Invalid lead"),
        WorkOption(value: "trash", label: "Trash"),
        WorkOption(value: "no_response", label: "No response"),
        WorkOption(value: "other", label: "Other"),
        WorkOption(value: "none", label: "No outcome saved"),
    ]
}

/// Everything the queue is filtered by. Defaults = the web's Reset.
nonisolated struct WorkFilters: Sendable, Hashable {
    var stage: WorkStage = .toCall
    var queue: WorkQueue = .all
    var datePreset: WorkDatePreset = .today
    /// IST `YYYY-MM-DD`; only read for `.custom`.
    var customStart: String? = nil
    var customEnd: String? = nil
    var sort: WorkSort = .round
    var leadStatus: String = "all"
    /// Completed tab only.
    var outcome: String = "all"
    /// AX-277: one telecaller's queue (core `selectedStaffId`); nil = All
    /// telecallers (param omitted). Only offered when core says canViewTeam;
    /// core scopes it, an out-of-scope id comes back `selectionAdjusted`.
    var staffId: String? = nil
    /// Display name of `staffId` for the chip (never sent).
    var staffName: String? = nil
    /// AX-277: core `organizationType`, one of the built-in codes
    /// (MyWorkOrgTypes, `other` = Others); "all" = param omitted.
    var orgType: String = "all"
    /// Display label of `orgType` for the chip (never sent).
    var orgTypeLabel: String? = nil

    init(
        stage: WorkStage = .toCall,
        queue: WorkQueue = .all,
        datePreset: WorkDatePreset = .today,
        customStart: String? = nil,
        customEnd: String? = nil,
        sort: WorkSort = .round,
        leadStatus: String = "all",
        outcome: String = "all",
        staffId: String? = nil,
        staffName: String? = nil,
        orgType: String = "all"
    ) {
        self.stage = stage
        self.queue = queue
        self.datePreset = datePreset
        self.customStart = customStart
        self.customEnd = customEnd
        self.sort = sort
        self.leadStatus = leadStatus
        self.outcome = outcome
        self.staffId = staffId
        self.staffName = staffName
        self.orgType = orgType
    }

    /// How many sheet filters differ from the defaults (stage/queue have
    /// their own controls).
    var activeSheetFilters: Int {
        [
            datePreset != .today,
            sort != .round,
            leadStatus != "all",
            stage == .completed && outcome != "all",
            MyWorkFormat.staffFilter(self) != nil,
            MyWorkFormat.orgTypeFilter(orgType) != nil,
        ].filter { $0 }.count
    }
}

/// AX-277: one telecaller the viewer may pick (core MissionStaffOption).
nonisolated struct MyWorkStaffOption: Sendable, Hashable, Identifiable {
    let staffId: String
    let name: String
    var employeeId: String? = nil
    var designation: String? = nil
    var id: String { staffId }

    /// "EMP012 · Senior telecaller"; nil when neither is known.
    var subtitle: String? {
        let parts = [employeeId, designation].compactMap { value -> String? in
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

// MARK: - Rows

/// One My Work row (core compat MissionItem). Only `id`, `kind`, `title` are
/// guaranteed. Times are epoch milliseconds.
nonisolated struct MissionItem: Sendable, Hashable, Identifiable {
    var id: String
    var kind: String
    var status: String = "pending"
    var workState: String = "call_due"
    var title: String = ""
    var subtitle: String? = nil
    var clientName: String? = nil
    var organizationName: String? = nil
    var leadCode: String? = nil
    var leadSource: String? = nil
    var agentName: String? = nil
    var assignedToStaffId: String? = nil
    var callAt: Int64? = nil
    var callDirection: String? = nil
    var missingDetails: [String] = []
    var agentScore: Double? = nil
    var aiSuggestedOutcome: String? = nil
    var aiConfidence: Double? = nil
    var outcomeResult: String? = nil
    var leadStatus: String? = nil
    var customerStageLabel: String? = nil
    var leadId: String? = nil
    var coreLeadId: String? = nil
    var workItemId: String? = nil
    var phone: String? = nil
    var followupId: String? = nil
    var coreFollowupId: String? = nil
    var callId: String? = nil
    var coreCallId: String? = nil
    var callEntryId: String? = nil
    var coreCallEntryId: String? = nil
    var reviewStatus: String? = nil
    var callStatus: String? = nil
    var priority: String? = nil
    var dueAt: Int64? = nil
    var queueEnteredAt: Int64? = nil
    var urgent: Bool = false
    var urgencyReason: String? = nil
    var completedAt: Int64? = nil
    var repeatCount: Int? = nil
    var reassignedAt: Int64? = nil
    var isAutomaticRetry: Bool = false
    var completionType: String? = nil
    var lastAttemptResult: String? = nil
    var lastAttemptAt: Int64? = nil
    var autoRetryFollowupId: String? = nil
    var autoRetryDueAt: Int64? = nil

    init(id: String, kind: String) {
        self.id = id
        self.kind = kind
    }
}

/// One `getMyMission` page with its counters.
nonisolated struct MissionPage: Sendable, Equatable {
    var items: [MissionItem] = []
    var totalItems = 0
    var totalPages = 0
    var page = 1
    var goal = 0
    var completed = 0
    var pending = 0
    var progressPercent = 0
    var urgentCount = 0
    var stageCounts: [String: Int] = [:]
    var queueCounts: [String: Int] = [:]
    var queueStageCounts: [String: [String: Int]] = [:]
    var summaryCounts: [String: Int] = [:]
    var outcomeCounts: [String: Int] = [:]
    var scope = "own"
    var canViewTeam = false
    /// AX-277: core ignored an out-of-scope `selectedStaffId` (the reply is
    /// the viewer's whole scope).
    var selectionAdjusted = false
    var selectedStaffId: String? = nil
    /// Only filled when `includeStaffOptions` was sent (the app sends false
    /// and reads `getMyMissionStaffDirectory`); kept as a fallback.
    var staffOptions: [MyWorkStaffOption] = []

    init() {}

    func stageCount(_ stage: WorkStage) -> Int { stageCounts[stage.wire] ?? 0 }
    func queueCount(_ queue: WorkQueue) -> Int { queueCounts[queue.wire] ?? 0 }
}

/// Field-by-field reader (never a Codable model), so one odd field costs
/// only that field and never the whole list.
nonisolated enum MissionParser {
    static func page(_ json: MyWorkJSON?) -> MissionPage? {
        guard let o = json?.object else { return nil }
        var page = MissionPage()
        page.items = items(o["items"])
        page.totalItems = MyWorkField.int(o, "totalItems") ?? 0
        page.totalPages = MyWorkField.int(o, "totalPages") ?? 0
        page.page = MyWorkField.int(o, "page") ?? 1
        page.goal = MyWorkField.int(o, "goal") ?? 0
        page.completed = MyWorkField.int(o, "completed") ?? 0
        page.pending = MyWorkField.int(o, "pending") ?? 0
        page.progressPercent = MyWorkField.int(o, "progressPercent") ?? 0
        page.urgentCount = MyWorkField.int(o, "urgentCount") ?? 0
        page.stageCounts = counts(o["stageCounts"])
        page.queueCounts = counts(o["queueCounts"])
        if let nested = o["queueStageCounts"]?.object {
            var result: [String: [String: Int]] = [:]
            for (key, value) in nested { result[key] = counts(value) }
            page.queueStageCounts = result
        }
        page.summaryCounts = counts(o["summaryCounts"])
        page.outcomeCounts = counts(o["outcomeCounts"])
        page.scope = MyWorkField.str(o, "scope") ?? "own"
        page.canViewTeam = MyWorkField.bool(o, "canViewTeam") ?? false
        page.selectionAdjusted = MyWorkField.bool(o, "selectionAdjusted") ?? false
        page.selectedStaffId = MyWorkField.str(o, "selectedStaffId")
        page.staffOptions = staffOptions(o["staffOptions"])
        return page
    }

    /// `staffOptions[]` (getMyMission / getMyMissionStaffDirectory): rows
    /// without a staffId are dropped, a missing name falls back to the id,
    /// duplicates keep the first.
    static func staffOptions(_ json: MyWorkJSON?) -> [MyWorkStaffOption] {
        var seen = Set<String>()
        return json?.array?.compactMap { element -> MyWorkStaffOption? in
            guard let o = element.object, let id = MyWorkField.str(o, "staffId"), seen.insert(id).inserted else { return nil }
            return MyWorkStaffOption(
                staffId: id,
                name: MyWorkField.str(o, "name") ?? id,
                employeeId: MyWorkField.str(o, "employeeId"),
                designation: MyWorkField.str(o, "designation")
            )
        } ?? []
    }

    /// A plain `MissionItem[]` (searchMyMission) or the `items` array of a page.
    static func items(_ json: MyWorkJSON?) -> [MissionItem] {
        json?.array?.compactMap(item) ?? []
    }

    static func item(_ json: MyWorkJSON?) -> MissionItem? {
        guard let o = json?.object, let id = MyWorkField.str(o, "id") else { return nil }
        let s = { (key: String) in MyWorkField.str(o, key) }
        let l = { (key: String) in MyWorkField.long(o, key) }
        var item = MissionItem(id: id, kind: s("kind") ?? "followup")
        item.status = s("status") ?? "pending"
        item.workState = s("workState") ?? "call_due"
        item.title = s("title") ?? ""
        item.subtitle = s("subtitle")
        item.clientName = s("clientName")
        item.organizationName = s("organizationName")
        item.leadCode = s("leadCode")
        item.leadSource = s("leadSource")
        item.agentName = s("agentName")
        item.assignedToStaffId = s("assignedToStaffId")
        item.callAt = l("callAt")
        item.callDirection = s("callDirection")
        item.missingDetails = o["missingDetails"]?.array?.compactMap { element -> String? in
            switch element {
            case .string(let text):
                return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
            case .number(let n):
                return MyWorkField.numberText(n)
            case .bool(let b):
                return b ? "true" : "false"
            default:
                return nil
            }
        } ?? []
        item.agentScore = MyWorkField.double(o, "agentScore")
        item.aiSuggestedOutcome = s("aiSuggestedOutcome")
        item.aiConfidence = MyWorkField.double(o, "aiConfidence")
        item.outcomeResult = s("outcomeResult")
        item.leadStatus = s("leadStatus")
        item.customerStageLabel = s("customerStageLabel")
        item.leadId = s("leadId")
        item.coreLeadId = s("coreLeadId")
        item.workItemId = s("workItemId")
        item.phone = s("phone")
        item.followupId = s("followupId")
        item.coreFollowupId = s("coreFollowupId")
        item.callId = s("callId")
        item.coreCallId = s("coreCallId")
        item.callEntryId = s("callEntryId")
        item.coreCallEntryId = s("coreCallEntryId")
        item.reviewStatus = s("reviewStatus")
        item.callStatus = s("callStatus")
        item.priority = s("priority")
        item.dueAt = l("dueAt")
        item.queueEnteredAt = l("queueEnteredAt")
        item.urgent = MyWorkField.bool(o, "urgent") ?? false
        item.urgencyReason = s("urgencyReason")
        item.completedAt = l("completedAt")
        item.repeatCount = MyWorkField.int(o, "repeatCount")
        item.reassignedAt = l("reassignedAt")
        item.isAutomaticRetry = MyWorkField.bool(o, "isAutomaticRetry") ?? false
        item.completionType = s("completionType")
        item.lastAttemptResult = s("lastAttemptResult")
        item.lastAttemptAt = l("lastAttemptAt")
        item.autoRetryFollowupId = s("autoRetryFollowupId")
        item.autoRetryDueAt = l("autoRetryDueAt")
        return item
    }

    private static func counts(_ json: MyWorkJSON?) -> [String: Int] {
        guard let o = json?.object else { return [:] }
        var result: [String: Int] = [:]
        for (key, value) in o {
            if let n = MyWorkField.number(value).flatMap(MyWorkField.truncated) { result[key] = Int(n) }
        }
        return result
    }
}
