import Foundation

// AX-236: the My Work lead pane, read from core `leads/getPhoneTimeline`
// (the same read the web My Work lead pane polls every 15 s; Android
// telecaller/mywork/LeadTimeline.kt). Foundation-only
// (tests/MyWorkLogicTests.swift). Times are epoch ms.

nonisolated struct TimelineLead: Sendable, Equatable {
    var id: String
    var coreLeadId: String? = nil
    var leadCode: String? = nil
    var contactName: String? = nil
    var mobileNumber: String? = nil
    var email: String? = nil
    var source: String? = nil
    var followUpStatus: String? = nil
    var followUpRemarks: String? = nil
    var temperature: String? = nil
    var assignedToStaffName: String? = nil
    var organizationName: String? = nil
    var organizationType: String? = nil
    var designation: String? = nil
    var location: String? = nil
    var whatsappNumber: String? = nil
    var interestedProduct: String? = nil
    var requirementNotes: String? = nil

    init(id: String) { self.id = id }
}

nonisolated struct TimelineCall: Sendable, Equatable {
    var callId: String?
    var coreCallId: String? = nil
    var callAt: Int64? = nil
    var status: String? = nil
    var asterCallStatus: String? = nil
    var callType: String? = nil
    /// Ring / total duration in seconds (callDuration, durationSeconds, talkTime, duration).
    var durationSec: Int? = nil
    var talkTimeSec: Int? = nil
    var recordingUrl: String? = nil
    var transcriptionStatus: String? = nil
    var agentName: String? = nil
    var summary: String? = nil
    var aiAction: String? = nil
    var aiTemperature: String? = nil
    var agentScore: Double? = nil
    var analysisStatus: String? = nil
    var transcriptId: String? = nil
    var callEntryId: String? = nil
    var callEntryStatus: String? = nil
    var confirmedOutcome: String? = nil
    var confirmedRemarks: String? = nil
    var confirmedByName: String? = nil
    var confirmedAt: Int64? = nil

    init(callId: String?) { self.callId = callId }
}

nonisolated struct LeadTimelineData: Sendable, Equatable {
    var lead: TimelineLead
    var calls: [TimelineCall]
    var totalCalls: Int
    var summary: String? = nil
    /// MMS read-only profile (manual / AI / suggested values).
    var profile: LeadProfileSnapshot? = nil

    /// The latest call that has an AI summary (the web's "AI brief").
    var latestAnalysed: TimelineCall? {
        calls.first { MyWorkFormat.nonBlank($0.summary) != nil }
    }
}

nonisolated enum LeadTimelineParser {
    static func parse(_ json: MyWorkJSON?) -> LeadTimelineData? {
        guard let root = json?.object, let main = root["mainLead"]?.object else { return nil }
        let agg = root["aggregatedProfile"]?.object
        let manual = main["manualProfile"]?.object
        guard let id = s(main, "_id") ?? s(main, "coreLeadId") else { return nil }
        var lead = TimelineLead(id: id)
        lead.coreLeadId = s(main, "coreLeadId")
        lead.leadCode = s(main, "leadCode")
        lead.contactName = s(main, "contactName") ?? agg.flatMap { s($0, "clientName") }
        lead.mobileNumber = s(main, "mobileNumber")
        lead.email = s(main, "emailId")
        lead.source = s(main, "source")
        lead.followUpStatus = s(main, "followUpStatus")
        lead.followUpRemarks = s(main, "followUpRemarks")
        lead.temperature = s(main, "temperature") ?? s(main, "aiLeadStatus")
        lead.assignedToStaffName = s(main, "assignedToStaffName") ?? main["assignedStaff"]?.object.flatMap { s($0, "name") }
        lead.organizationName = manual.flatMap { s($0, "organizationName") } ?? agg.flatMap { s($0, "organizationName") }
        lead.organizationType = manual.flatMap { s($0, "organizationType") } ?? agg.flatMap { s($0, "organizationType") }
        lead.designation = agg.flatMap { s($0, "designation") }
        lead.location = s(main, "locationPreferred") ?? manual.flatMap { s($0, "city") ?? s($0, "location") }
        lead.whatsappNumber = agg.flatMap { s($0, "whatsappNumber") }
        lead.interestedProduct = agg.flatMap { s($0, "interestedProduct") }
        lead.requirementNotes = agg.flatMap { s($0, "requirementNotes") }

        let calls = root["calls"]?.array?.compactMap { $0.object.map(call) } ?? []
        return LeadTimelineData(
            lead: lead,
            calls: calls,
            totalCalls: MyWorkField.int(root, "totalCalls") ?? calls.count,
            summary: agg.flatMap { s($0, "summary") },
            profile: LeadProfileSnapshot.parse(json)
        )
    }

    private static func call(_ o: [String: MyWorkJSON]) -> TimelineCall {
        let analysis = o["analysis"]?.object
        let decision = analysis?["leadDecision"]?.object
        let transcript = o["transcript"]?.object
        var call = TimelineCall(callId: s(o, "callId"))
        call.coreCallId = s(o, "coreCallId")
        call.callAt = MyWorkField.long(o, "callAt") ?? MyWorkField.long(o, "creationTime")
        call.status = s(o, "status")
        call.asterCallStatus = s(o, "asterCallStatus")
        call.callType = s(o, "callType")
        call.durationSec = ["callDuration", "durationSeconds", "talkTime", "duration"]
            .lazy.compactMap { CallTalkTime.parseSeconds(o[$0]).flatMap { $0 > 0 ? $0 : nil } }.first
        call.talkTimeSec = ["talkTime", "talkTimeSeconds"]
            .lazy.compactMap { CallTalkTime.parseSeconds(o[$0]).flatMap { $0 > 0 ? $0 : nil } }.first
        call.recordingUrl = s(o, "recordingUrl")
        call.transcriptionStatus = s(o, "transcriptionStatus") ?? transcript.flatMap { s($0, "status") }
        call.agentName = s(o, "agentName") ?? s(o, "assignedToStaffName") ?? s(o, "agent")
        call.summary = analysis.flatMap { s($0, "summary") }
        call.aiAction = decision.flatMap { s($0, "action") }
        call.aiTemperature = decision.flatMap { s($0, "temperature") }
        call.agentScore = analysis.flatMap { MyWorkField.double($0, "agentScore") }
        call.analysisStatus = analysis.flatMap { s($0, "status") }
        call.transcriptId = transcript.flatMap { s($0, "_id") }
        call.callEntryId = s(o, "callEntryId")
        call.callEntryStatus = s(o, "callEntryStatus")
        call.confirmedOutcome = s(o, "confirmedOutcome")
        call.confirmedRemarks = s(o, "confirmedRemarks")
        call.confirmedByName = s(o, "confirmedByName")
        call.confirmedAt = MyWorkField.long(o, "confirmedAt")
        return call
    }

    private static func s(_ o: [String: MyWorkJSON], _ key: String) -> String? {
        MyWorkField.str(o, key)
    }
}

/// AX-219 (web call-talk-time.ts): talk time when there was talk, else
/// "0:35 ring" for a call that rang.
nonisolated enum CallTalkTime {
    /// web normalizeAsterUiStatus: `status` first, then `asterCallStatus`.
    static func uiStatus(_ call: TimelineCall) -> String {
        let status = call.status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: " ", with: "_")
        switch status {
        case "abandon", "abandoned": return "abandoned"
        case "no_answer", "noanswer", "not_answered": return "no_response"
        case "busy": return "busy"
        case "failed": return "failed"
        case "answered", "completed", "connected": return "connected"
        default: break
        }
        let aster = call.asterCallStatus?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            .replacingOccurrences(of: " ", with: "_")
        switch aster {
        case "NOT_ANSWERED", "NO_ANSWER", "NOANSWER": return "no_response"
        case "ANSWERED": return "connected"
        case "BUSY": return "busy"
        case "FAILED": return "failed"
        default: return "unknown"
        }
    }

    static func isAnswered(_ call: TimelineCall) -> Bool { uiStatus(call) == "connected" }

    /// Seconds from 35, "35", "00:00:35", "1:05" or "1m 5s".
    static func parseSeconds(_ value: MyWorkJSON?) -> Int? {
        switch value {
        case .number(let n)?:
            return MyWorkField.truncated(n).map { Int($0) }
        case .string(let text)?:
            let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return nil }
            if let n = Double(raw) { return MyWorkField.truncated(n).map { Int($0) } }
            if raw.contains(":") {
                var total = 0
                for part in raw.split(separator: ":", omittingEmptySubsequences: false) {
                    guard let n = Int(part.trimmingCharacters(in: .whitespaces)) else { return nil }
                    total = total * 60 + n
                }
                return total
            }
            return parseUnits(raw.lowercased())
        default:
            return nil
        }
    }

    /// "1h 2m 3s" / "2m" / "45s" (Kotlin's matchEntire on the same pattern).
    private static func parseUnits(_ raw: String) -> Int? {
        let pattern = #"^(?:(\d+)\s*h)?\s*(?:(\d+)\s*m)?\s*(?:(\d+)\s*s)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) else { return nil }
        func group(_ i: Int) -> Int? {
            let range = match.range(at: i)
            guard range.location != NSNotFound, let r = Range(range, in: raw) else { return nil }
            return Int(raw[r])
        }
        let h = group(1), m = group(2), s = group(3)
        if h == nil && m == nil && s == nil { return nil }
        return (h ?? 0) * 3600 + (m ?? 0) * 60 + (s ?? 0)
    }

    static func label(_ call: TimelineCall) -> String? {
        let talk = call.talkTimeSec ?? 0
        if talk > 0 { return mmss(talk) }
        let ring = call.durationSec ?? 0
        if !isAnswered(call) && ring > 0 { return "\(mmss(ring)) ring" }
        return isAnswered(call) && ring > 0 ? mmss(ring) : nil
    }

    static func mmss(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    static func statusLabel(_ call: TimelineCall) -> String {
        switch uiStatus(call) {
        case "connected": return "Answered"
        case "no_response": return "No answer"
        case "abandoned": return "Abandoned"
        case "busy": return "Busy"
        case "failed": return "Failed"
        default: return "Call"
        }
    }

    static func directionLabel(_ call: TimelineCall) -> String {
        switch call.callType?.uppercased() {
        case "INBOUND", "IN": return "Incoming"
        case "OUTBOUND", "OUT": return "Outgoing"
        default: return "Call"
        }
    }

    /// "Outgoing · 26 Nov 10:05".
    static func title(_ call: TimelineCall) -> String {
        [directionLabel(call), call.callAt.map(MyWorkFormat.clock)].compactMap { $0 }.joined(separator: " · ")
    }

    /// "Answered · 1:05 · Agent".
    static func meta(_ call: TimelineCall) -> String {
        [statusLabel(call), label(call), call.agentName].compactMap { $0 }.joined(separator: " · ")
    }

    /// Outcome / pending / AI-processing chips under a call.
    static func chips(_ call: TimelineCall) -> [MyWorkChip] {
        var chips: [MyWorkChip] = []
        if let outcome = MyWorkFormat.outcomeLabel(call.confirmedOutcome) { chips.append(MyWorkChip(outcome, .success)) }
        if call.confirmedOutcome == nil && call.callEntryStatus == "agent_review" {
            chips.append(MyWorkChip("Outcome pending", .warning))
        }
        if let status = call.analysisStatus, status != "completed", call.summary == nil {
            chips.append(MyWorkChip("AI processing", .info))
        }
        return chips
    }
}

/// The lead pane's header, AI brief and details (Android MyWorkLeadFragment).
nonisolated enum MyWorkLeadFormat {
    static let longValueChars = 180
    static let clampedLines = 4
    static let maxCalls = 30

    static func name(_ lead: TimelineLead?, item: MissionItem?) -> String {
        lead?.contactName ?? item?.clientName ?? "Unnamed customer"
    }

    static func initial(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).uppercased() } ?? "?"
    }

    /// "Org · Type" (distinct, non-blank), nil when neither.
    static func orgLine(_ lead: TimelineLead?, item: MissionItem?) -> String? {
        let type = lead?.organizationType.map {
            MyWorkFormat.capitalizedFirst($0.replacingOccurrences(of: "_", with: " "))
        }
        var parts: [String] = []
        for part in [lead?.organizationName ?? item?.organizationName, type] {
            guard let text = MyWorkFormat.nonBlank(part), !parts.contains(text) else { continue }
            parts.append(text)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "Lead code · masked phone".
    static func codeLine(_ lead: TimelineLead?, item: MissionItem?) -> String {
        [lead?.leadCode ?? item?.leadCode, MyWorkFormat.maskPhone(lead?.mobileNumber ?? item?.phone)]
            .compactMap { $0 }.joined(separator: " · ")
    }

    static func headerChips(_ lead: TimelineLead?, item: MissionItem?, nowMs: Int64) -> [MyWorkChip] {
        var chips: [MyWorkChip] = []
        if let temperature = MyWorkFormat.temperatureChip(lead?.temperature ?? item?.leadStatus) {
            chips.append(temperature)
        }
        if let status = MyWorkFormat.normalizeStatus(lead?.followUpStatus), !["hot", "warm", "cold"].contains(status) {
            chips.append(MyWorkChip(MyWorkFormat.leadStatusLabel(status), .neutral))
        }
        if MyWorkFormat.isFacebook(lead?.source ?? item?.leadSource) { chips.append(MyWorkChip("Facebook", .info)) }
        if let item { chips.append(MyWorkFormat.stateChip(item, nowMs: nowMs)) }
        return chips
    }

    static func canCall(_ lead: TimelineLead?, item: MissionItem?) -> Bool {
        if let item { return MyWorkFormat.canCall(item) }
        return MyWorkFormat.nonBlank(lead?.mobileNumber) != nil
    }

    /// AI brief text and "Suggested: …" line.
    static func aiBrief(_ data: LeadTimelineData) -> (summary: String, action: String?)? {
        let call = data.latestAnalysed
        guard let summary = MyWorkFormat.nonBlank(call?.summary ?? data.summary) else { return nil }
        let action = call?.aiAction.map {
            "Suggested: " + MyWorkFormat.capitalizedFirst($0.replacingOccurrences(of: "_", with: " ").lowercased())
        }
        return (summary, action)
    }

    nonisolated struct Detail: Sendable, Hashable {
        let label: String
        let value: String
        /// Long values start clamped to `clampedLines`; tap to expand.
        var isLong: Bool { value.count > MyWorkLeadFormat.longValueChars }
    }

    static func details(_ data: LeadTimelineData) -> [Detail] {
        let lead = data.lead
        var rows: [Detail] = []
        func add(_ label: String, _ value: String?) {
            if let value { rows.append(Detail(label: label, value: value)) }
        }
        add("Assigned to", lead.assignedToStaffName)
        if let latest = data.calls.first, let at = latest.callAt {
            add("Latest call", [MyWorkFormat.clock(at), CallTalkTime.label(latest)].compactMap { $0 }.joined(separator: " · "))
        }
        add("Next action", lead.followUpRemarks)
        add("Interested in", lead.interestedProduct)
        add("Requirement", lead.requirementNotes)
        add("Location", lead.location)
        add("Designation", lead.designation)
        add("Email", lead.email)
        return rows
    }
}
