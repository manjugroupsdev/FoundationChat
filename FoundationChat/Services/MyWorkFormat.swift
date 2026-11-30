import Foundation

// MMS-328 (ported from Airix AX-236): pure helpers for My Work — IST day keys, the core requests and the
// row labels (web my-work-page.tsx; Android telecaller/mywork/MyWorkFormat.kt).
// Foundation-only (tests/MmsMyWorkLogicTests.swift). Times are epoch ms.

/// `mywork/getMyMission` data for one page. Optionals left nil are omitted.
nonisolated struct MissionRequest: Encodable, Sendable, Equatable {
    let now: Int64
    let startDayKey: String
    let endDayKey: String
    let page: Int
    let pageSize: Int
    let stage: String
    let queueFilter: String
    let leadStatus: String
    /// Always sent: core defaults to `desc`, the web to `round`.
    let dateSort: String
    let outcome: String?
    let includeStaffOptions: Bool
    /// AX-277: one telecaller (in the viewer's scope); omitted = All.
    var selectedStaffId: String? = nil
    /// AX-277: one of core's built-in org-type codes; omitted = All.
    var organizationType: String? = nil
}

/// `mywork/searchMyMission` data.
nonisolated struct MissionSearchRequest: Encodable, Sendable, Equatable {
    let now: Int64
    let query: String
    let limit: Int
    /// AX-277: as on MissionRequest; omitted when unset.
    var selectedStaffId: String? = nil
    var organizationType: String? = nil
}

/// `leads/getPhoneTimeline` data.
nonisolated struct LeadTimelineRequest: Encodable, Sendable, Equatable {
    let leadId: String
    let includeCallDetails: Bool
}

nonisolated enum MyWorkTone: Sendable, Hashable {
    case neutral, info, success, warning, error
}

nonisolated struct MyWorkChip: Sendable, Hashable {
    let text: String
    let tone: MyWorkTone

    init(_ text: String, _ tone: MyWorkTone) {
        self.text = text
        self.tone = tone
    }
}

/// Where an outcome for a row is filed (web outcome-source.ts), for outcomes/save.
nonisolated struct MyWorkOutcomeSource: Sendable, Equatable {
    var workItemId: String? = nil
    var callEntryId: String? = nil
    var sourceAbandonedCallId: String? = nil
    var sourceFollowupId: String? = nil
}

nonisolated enum MyWorkFormat {
    static let ist = TimeZone(identifier: "Asia/Kolkata") ?? TimeZone(secondsFromGMT: 19_800)!
    static let pageSize = 30
    static let dayMs: Int64 = 24 * 60 * 60_000
    private static let nowBucketMs: Int64 = 2 * 60_000

    static func nowMillis(_ date: Date = Date()) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded(.down))
    }

    /// `now` bucketed down to 2 minutes, like the web, so repeated reads agree.
    static func bucketedNow(_ nowMs: Int64) -> Int64 {
        nowMs - (nowMs % nowBucketMs)
    }

    static func dayKey(_ ms: Int64) -> String {
        formatter("yyyy-MM-dd").string(from: date(ms))
    }

    static func isDayKey(_ value: String) -> Bool {
        value.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil
    }

    /// Inclusive IST day range for the filters; a custom range is ordered.
    static func dayRange(_ filters: WorkFilters, nowMs: Int64) -> (start: String, end: String) {
        let today = dayKey(nowMs)
        switch filters.datePreset {
        case .today:
            return (today, today)
        case .yesterday:
            let key = dayKey(nowMs - dayMs)
            return (key, key)
        case .last7Days:
            return (dayKey(nowMs - 6 * dayMs), today)
        case .custom:
            let start = filters.customStart.flatMap { isDayKey($0) ? $0 : nil } ?? today
            let end = filters.customEnd.flatMap { isDayKey($0) ? $0 : nil } ?? start
            return start <= end ? (start, end) : (end, start)
        }
    }

    /// `mywork/getMyMission` data for one page (counts come back on it too).
    static func missionRequest(_ filters: WorkFilters, page: Int, nowMs: Int64) -> MissionRequest {
        let range = dayRange(filters, nowMs: nowMs)
        return MissionRequest(
            now: bucketedNow(nowMs),
            startDayKey: range.start,
            endDayKey: range.end,
            page: max(page, 1),
            pageSize: pageSize,
            stage: filters.stage.wire,
            queueFilter: filters.queue.wire,
            leadStatus: filters.leadStatus,
            dateSort: filters.sort.wire,
            outcome: filters.stage == .completed && filters.outcome != "all" ? filters.outcome : nil,
            includeStaffOptions: false,
            selectedStaffId: staffFilter(filters),
            organizationType: orgTypeFilter(filters.orgType)
        )
    }

    /// `mywork/searchMyMission` data; nil when the query is too short (core
    /// returns [] under 2 characters). `filters` adds the telecaller and
    /// org-type filters (AX-277); nil / defaults send exactly the old body.
    static func searchRequest(_ query: String, nowMs: Int64, filters: WorkFilters? = nil) -> MissionSearchRequest? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { return nil }
        return MissionSearchRequest(
            now: nowMs,
            query: q,
            limit: 50,
            selectedStaffId: filters.flatMap(staffFilter),
            organizationType: filters.flatMap { orgTypeFilter($0.orgType) }
        )
    }

    // MARK: Telecaller + organization type (AX-277)

    /// core mywork.OrganizationTypes (web lib/aivida-org-profile.ts
    /// ORGANIZATION_TYPES); the only values ever sent as organizationType.
    static let organizationTypes: Set<String> = [
        "hospital", "clinic", "pharmacy", "lab", "diagnostic_center", "gym", "wellness_center",
        "nursing_home", "physiotherapy", "dental_clinic", "ayush", "individual_doctor", "corporate", "ybe", "other",
    ]

    /// Floater text when core ignored an out-of-scope telecaller.
    static let selectionAdjustedNotice = "Showing your team's queue"

    /// `selectedStaffId` to send: the picked id, or nil (All telecallers).
    static func staffFilter(_ filters: WorkFilters) -> String? {
        nonBlank(filters.staffId)
    }

    /// `organizationType` to send: one of core's built-in codes, else nil
    /// (omitted). core refuses an invalid value with an error that would
    /// break My Work, so anything else (blank, "all", stale, a label, a
    /// company custom_<slug> type the app doesn't offer) is never sent.
    static func orgTypeFilter(_ raw: String?) -> String? {
        guard let value = nonBlank(raw)?.lowercased(),
              organizationTypes.contains(value) || value.range(of: "^custom_[a-z][a-z0-9_]{0,62}$", options: .regularExpression) != nil else { return nil }
        return value
    }

    /// After a reply: when core says the picked telecaller is outside the
    /// viewer's scope, the filters go back to All telecallers (web resets
    /// it the same way). nil = nothing to change.
    static func adjustedFilters(_ filters: WorkFilters, page: MissionPage) -> WorkFilters? {
        guard page.selectionAdjusted, staffFilter(filters) != nil else { return nil }
        var next = filters
        next.staffId = nil
        next.staffName = nil
        return next
    }

    static func rangeLabel(_ filters: WorkFilters, nowMs: Int64) -> String {
        switch filters.datePreset {
        case .today: return "Today"
        case .yesterday: return "Yesterday"
        case .last7Days: return "Last 7 days"
        case .custom:
            let range = dayRange(filters, nowMs: nowMs)
            return range.start == range.end
                ? shortDay(range.start)
                : "\(shortDay(range.start)) – \(shortDay(range.end))"
        }
    }

    private static func shortDay(_ key: String) -> String {
        guard let day = dayDate(key) else { return key }
        return formatter("dd MMM").string(from: day)
    }

    /// Midnight IST of a day key.
    static func dayDate(_ key: String?) -> Date? {
        guard let key, isDayKey(key) else { return nil }
        return formatter("yyyy-MM-dd").date(from: key)
    }

    /// The IST day key of a picked date (date pickers run in IST).
    static func dayKey(of day: Date) -> String {
        formatter("yyyy-MM-dd").string(from: day)
    }

    /// "26 Nov 2026" for the custom range fields.
    static func prettyDay(_ key: String) -> String {
        guard let day = dayDate(key) else { return key }
        return formatter("dd MMM yyyy").string(from: day)
    }

    // MARK: Rows

    /// web: first 2 + "••••" + last 4; "Phone unavailable" when empty.
    static func maskPhone(_ raw: String?) -> String {
        let digits = (raw ?? "").filter(\.isASCIIDigit)
        if digits.isEmpty { return "Phone unavailable" }
        if digits.count <= 6 { return digits }
        let local = digits.count > 10 ? String(digits.suffix(10)) : digits
        return String(local.prefix(2)) + "••••" + String(local.suffix(4))
    }

    static func displayName(_ item: MissionItem) -> String {
        nonBlank(item.clientName) ?? "Unnamed customer"
    }

    /// Line 2: organisation · cleaned title · lead code or masked phone.
    static func detailLine(_ item: MissionItem) -> String {
        let name = displayName(item)
        var parts: [String] = []
        if let org = nonBlank(item.organizationName), org.caseInsensitiveCompare(name) != .orderedSame {
            parts.append(org)
        }
        if let title = nonBlank(cleanTitle(item.title)) { parts.append(title) }
        parts.append(nonBlank(item.leadCode) ?? maskPhone(item.phone))
        return parts.joined(separator: " · ")
    }

    static func cleanTitle(_ title: String) -> String {
        maskPhonesInText(title.replacingOccurrences(
            of: #"^\s*follow[ -]?up\s*[-–:]\s*"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        ).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Indian mobile numbers inside free text (titles, notes) get the same
    /// mask as the phone field; lead codes (starting 1) stay readable.
    static func maskPhonesInText(_ text: String) -> String {
        let pattern = #"(?<!\d)(?:\+?91[ -]?)?([6-9]\d{4})[ -]?(\d{5})(?!\d)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        var result = text
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            let digits = ns.substring(with: match.range(at: 1)) + ns.substring(with: match.range(at: 2))
            guard let range = Range(match.range, in: result) else { continue }
            result.replaceSubrange(range, with: maskPhone(digits))
        }
        return result
    }

    /// Line 3 time label (web formatQueueTime + label rules), IST `dd MMM HH:mm`.
    static func timeLabel(_ item: MissionItem) -> String? {
        let prefix: String
        let at: Int64?
        if item.status == "completed" || item.workState == "completed" {
            prefix = "Completed"
            at = item.completedAt ?? item.callAt ?? item.dueAt
        } else if item.kind == "followup" {
            prefix = "Due"
            at = item.dueAt
        } else if item.kind == "first_contact" {
            prefix = "Due"
            at = item.callAt ?? item.dueAt
        } else {
            prefix = "Called"
            at = item.callAt ?? item.dueAt
        }
        return at.map { "\(prefix) \(clock($0))" }
    }

    static func clock(_ ms: Int64) -> String { formatter("dd MMM HH:mm").string(from: date(ms)) }
    static func timeOnly(_ ms: Int64) -> String { formatter("HH:mm").string(from: date(ms)) }

    static func directionLabel(_ item: MissionItem) -> String? {
        switch item.callDirection {
        case "inbound": return "Inbound"
        case "outbound": return "Outbound"
        default: return nil
        }
    }

    /// Line 3 in full: time · direction · agent (team view) · agent score (completed).
    static func timeLine(_ item: MissionItem, showAgent: Bool) -> String? {
        var parts: [String] = []
        if let time = timeLabel(item) { parts.append(time) }
        if let direction = directionLabel(item) { parts.append(direction) }
        if showAgent, let agent = item.agentName { parts.append(agent) }
        if item.workState == "completed", let score = item.agentScore {
            parts.append(String(format: "Agent %.1f", score))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Overdue badge for an urgent row still to call, else the state badge.
    static func stateChip(_ item: MissionItem, nowMs: Int64) -> MyWorkChip {
        if item.urgent && item.workState == "call_due" {
            if item.kind == "abandoned" || item.kind == "mobile_missed" { return MyWorkChip("Callback overdue", .error) }
            return MyWorkChip(overdueLabel(item.dueAt, nowMs: nowMs), .error)
        }
        switch item.workState {
        case "ai_processing": return MyWorkChip("AI processing", .info)
        case "outcome_pending": return MyWorkChip("Outcome pending", .warning)
        case "completed": return MyWorkChip("Completed", .success)
        default: return MyWorkChip("Call due", .neutral)
        }
    }

    /// web overdue-label.ts: "Overdue 2h 5m" / "Overdue 12m" / "Overdue".
    static func overdueLabel(_ dueAt: Int64?, nowMs: Int64) -> String {
        guard let dueAt else { return "Overdue" }
        let minutes = max((nowMs - dueAt) / 60_000, 0)
        if minutes <= 0 { return "Overdue" }
        let days = minutes / (24 * 60)
        let hours = (minutes % (24 * 60)) / 60
        let mins = minutes % 60
        if days > 0 { return "Overdue \(days)d \(hours)h" }
        if hours > 0 { return "Overdue \(hours)h \(mins)m" }
        return "Overdue \(mins)m"
    }

    /// web my-work-retry.ts badge: "Automatic retry · 14:20" (To call) or
    /// "No response · tried 11:05" (Completed).
    static func retryChip(_ item: MissionItem) -> MyWorkChip? {
        if item.workState == "call_due" && item.isAutomaticRetry {
            let at = item.autoRetryDueAt ?? item.dueAt
            return MyWorkChip(at.map { "Automatic retry · \(timeOnly($0))" } ?? "Automatic retry", .info)
        }
        if item.workState == "completed" && item.completionType == "no_response" {
            return MyWorkChip(item.lastAttemptAt.map { "No response · tried \(timeOnly($0))" } ?? "No response", .warning)
        }
        return nil
    }

    /// Lead status chip: follow-up for a pending follow-up, else the journey
    /// stage, else the status.
    static func statusChip(_ item: MissionItem) -> MyWorkChip? {
        if item.kind == "followup" && item.status == "pending" { return MyWorkChip("Follow-up", .info) }
        if let stage = nonBlank(item.customerStageLabel), !isHiddenStage(stage) { return MyWorkChip(stage, .success) }
        guard let status = normalizeStatus(item.leadStatus) else { return nil }
        switch status {
        case "hot": return MyWorkChip("Hot", .error)
        case "warm": return MyWorkChip("Warm", .warning)
        case "cold": return MyWorkChip("Cold", .info)
        default: return MyWorkChip(leadStatusLabel(status), .neutral)
        }
    }

    /// Temperature chip (Hot / Warm / Cold) for a raw status, if it is one.
    static func temperatureChip(_ raw: String?) -> MyWorkChip? {
        switch normalizeStatus(raw) {
        case "hot": return MyWorkChip("Hot", .error)
        case "warm": return MyWorkChip("Warm", .warning)
        case "cold": return MyWorkChip("Cold", .info)
        default: return nil
        }
    }

    // Kept as the MMS Android port has it (MyWorkFormat.kt isHiddenStage):
    // booking / CP journey labels fall back to the lead status chip.
    private static func isHiddenStage(_ label: String) -> Bool {
        label.range(of: "book", options: .caseInsensitive) != nil || label.contains("CP")
    }

    /// web canonical mapping: new/open → pending, rejected → not_interested.
    static func normalizeStatus(_ raw: String?) -> String? {
        guard let trimmed = nonBlank(raw) else { return nil }
        let s = trimmed.lowercased()
            .replacingOccurrences(of: " ", with: "_")
            .replacingOccurrences(of: "-", with: "_")
        switch s {
        case "new", "open": return "pending"
        case "rejected": return "not_interested"
        case "followup": return "follow_up"
        default: return s
        }
    }

    static func leadStatusLabel(_ status: String) -> String {
        if let option = MyWorkOptions.leadStatuses.first(where: { $0.value == status }) { return option.label }
        return capitalizedFirst(status.replacingOccurrences(of: "_", with: " "))
    }

    static func outcomeLabel(_ result: String?) -> String? {
        guard let r = result, !r.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        switch r {
        case "follow_up": return "Follow-up"
        case "client_place_visit": return "Field visit"
        case "other": return "Online meet / Other"
        default:
            return MyWorkOptions.outcomes.first(where: { $0.value == r })?.label ?? leadStatusLabel(r)
        }
    }

    /// Extra chips on line 4 after the state chip.
    static func extraChips(_ item: MissionItem) -> [MyWorkChip] {
        var chips: [MyWorkChip] = []
        if let retry = retryChip(item) { chips.append(retry) }
        if item.workState == "completed", let outcome = outcomeLabel(item.outcomeResult) {
            chips.append(MyWorkChip(outcome, .success))
        }
        if let repeats = item.repeatCount, repeats > 1 { chips.append(MyWorkChip("Called \(repeats) times", .neutral)) }
        if !item.missingDetails.isEmpty {
            let n = item.missingDetails.count
            chips.append(MyWorkChip("\(n) detail\(n == 1 ? "" : "s") missing", .warning))
        }
        if item.reassignedAt != nil { chips.append(MyWorkChip("Reassigned", .neutral)) }
        return chips
    }

    /// State chip + extra chips (line 4).
    static func rowChips(_ item: MissionItem, nowMs: Int64) -> [MyWorkChip] {
        [stateChip(item, nowMs: nowMs)] + extraChips(item)
    }

    /// web: the Call button is off for call-review rows and when there's
    /// nothing to dial.
    static func canCall(_ item: MissionItem) -> Bool {
        item.kind != "call_review" && (nonBlank(item.phone) != nil || nonBlank(item.leadId) != nil)
    }

    static func isFollowUp(_ item: MissionItem) -> Bool { item.kind == "followup" }

    /// The lead the row opens / calls (leadId, else coreLeadId).
    static func leadId(_ item: MissionItem) -> String? {
        nonBlank(item.leadId) ?? nonBlank(item.coreLeadId)
    }

    static func isFacebook(_ source: String?) -> Bool {
        source?.caseInsensitiveCompare("facebook") == .orderedSame
    }

    static func outcomeSource(_ item: MissionItem) -> MyWorkOutcomeSource {
        let id = item.id
        func after(_ prefix: String) -> String? {
            guard id.hasPrefix(prefix) else { return nil }
            let rest = String(id.dropFirst(prefix.count))
            return rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : rest
        }
        if let rest = after("work:") { return MyWorkOutcomeSource(workItemId: item.workItemId ?? rest) }
        if let rest = after("review:") { return MyWorkOutcomeSource(callEntryId: item.callEntryId ?? rest) }
        if let rest = after("abandoned:") { return MyWorkOutcomeSource(sourceAbandonedCallId: item.callId ?? rest) }
        if let rest = after("mobile_missed:") { return MyWorkOutcomeSource(sourceAbandonedCallId: item.callId ?? rest) }
        if let rest = after("followup:") { return MyWorkOutcomeSource(sourceFollowupId: item.followupId ?? rest) }
        return MyWorkOutcomeSource(workItemId: item.workItemId, callEntryId: item.callEntryId)
    }

    /// The web jumps to the first non-empty stage when the work type changes.
    static func firstNonEmptyStage(_ queue: WorkQueue, page: MissionPage, current: WorkStage) -> WorkStage {
        guard let counts = page.queueStageCounts[queue.wire] else { return current }
        let order: [WorkStage] = queue == .callReview
            ? [.outcome, .aiReview, .completed, .toCall]
            : [.toCall, .outcome, .aiReview, .completed]
        return order.first { (counts[$0.wire] ?? 0) > 0 } ?? current
    }

    static func emptyTitle(_ stage: WorkStage) -> String {
        switch stage {
        case .toCall: return "Nothing to call right now"
        case .aiReview: return "No calls being reviewed by AI"
        case .outcome: return "No outcomes pending"
        case .completed: return "Nothing completed yet"
        }
    }

    /// Header subtitle: "Today · 42 items".
    static func headerSubtitle(_ filters: WorkFilters, total: Int?, nowMs: Int64) -> String {
        var parts = [rangeLabel(filters, nowMs: nowMs)]
        if let total { parts.append("\(total) item\(total == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    static func progressTitle(_ filters: WorkFilters, nowMs: Int64) -> String {
        filters.datePreset == .today ? "Today's progress" : "Progress · \(rangeLabel(filters, nowMs: nowMs))"
    }

    // MARK: Helpers

    static func nonBlank(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func capitalizedFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }

    private static func date(_ ms: Int64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
    }

    private static func formatter(_ pattern: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = ist
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = pattern
        return f
    }
}

private extension Character {
    nonisolated var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}
