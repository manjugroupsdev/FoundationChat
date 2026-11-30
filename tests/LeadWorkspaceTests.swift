import Foundation

// MMS-328: ported from Aivida Airix eb1ecc5 tests and adapted to the MMS layers.

private actor WorkspaceSource: MyWorkSource {
    var reads = 0
    private var pending: CheckedContinuation<MyWorkJSON, Error>?
    func mission(_ r: MissionRequest) async throws -> MyWorkJSON { preconditionFailure("No queue reads") }
    func search(_ r: MissionSearchRequest) async throws -> MyWorkJSON { preconditionFailure("No phone search") }
    func timeline(_ r: LeadTimelineRequest) async throws -> MyWorkJSON { preconditionFailure("No extra timeline reads") }
    func verification(_ r: LeadVerificationRequest, session: MyWorkSessionIdentity?) async throws -> MyWorkJSON {
        reads += 1
        return try await withCheckedThrowingContinuation { pending = $0 }
    }
    func finish(_ value: MyWorkJSON) { pending?.resume(returning: value); pending = nil }
}
private actor WorkspaceRefreshSource: MyWorkSource {
    var timelineReads = 0
    var verificationReads = 0
    private var holdNext = false
    private var pendingTimeline: CheckedContinuation<Void, Never>?
    func holdNextTimeline() { holdNext = true }
    func releaseTimeline() { pendingTimeline?.resume(); pendingTimeline = nil }
    func mission(_ r: MissionRequest) async throws -> MyWorkJSON { preconditionFailure("No queue read") }
    func search(_ r: MissionSearchRequest) async throws -> MyWorkJSON { preconditionFailure("No phone search") }
    func timeline(_ r: LeadTimelineRequest) async throws -> MyWorkJSON {
        timelineReads += 1
        if holdNext {
            holdNext = false
            await withCheckedContinuation { pendingTimeline = $0 }
        }
        return MyWorkJSON.parse(#"{"mainLead":{"_id":"lead-a"},"calls":[]}"#)!
    }
    func verification(_ r: LeadVerificationRequest, session: MyWorkSessionIdentity?) async throws -> MyWorkJSON {
        verificationReads += 1
        return MyWorkJSON.parse(#"{"lead":{"_id":"lead-a"},"calls":[],"legacyFollowups":[]}"#)!
    }
}
@main struct LeadWorkspaceTests {
    @MainActor static func main() async throws {
        var count = 0
        func check(_ b: Bool, _ message: String) { precondition(b, message); count += 1 }
        func json(_ s: String) -> MyWorkJSON { MyWorkJSON.parse(s)! }
        let empty = json(#"{"lead":{"_id":"lead-a"},"calls":[],"legacyFollowups":[]}"#)
        check(LeadWorkspaceSection.allCases.map(\.rawValue) == ["Summary", "Profile", "Calls", "Call verification", "History"], "Explicit native sections")
        var suggested = TimelineCall(callId: "a"); suggested.summary = "AI suggestion"; suggested.aiAction = "follow_up"
        check(LeadOutcomeHistory.rows([suggested]).isEmpty, "AI suggestion is not a saved outcome")
        suggested.confirmedOutcome = "  "
        check(LeadOutcomeHistory.rows([suggested]).isEmpty, "Blank saved outcome is not history")
        var first = TimelineCall(callId: "a"); first.callAt = 50; first.confirmedOutcome = "follow_up"
        first.confirmedRemarks = "Saved note"; first.confirmedByName = "Example staff"; first.confirmedAt = 100
        var second = TimelineCall(callId: "b"); second.callAt = 200; second.confirmedOutcome = "not_interested"
        let history = LeadOutcomeHistory.rows([first, second])
        check(history.map(\.outcome) == ["not_interested", "follow_up"], "History sorted by saved time or call time")
        check(history[1].notes == "Saved note" && history[1].savedBy == "Example staff" && history[1].savedAt == 100, "Only persisted attribution")
        var unknownCall = TimelineCall(callId: nil); unknownCall.confirmedOutcome = "custom_outcome"
        let unknown = LeadOutcomeHistory.rows([unknownCall])[0]
        check(unknown.savedAt == nil && unknown.callAt == nil && unknown.savedBy == nil && unknown.notes == nil, "Missing history facts stay unknown")
        check(LeadOutcomeHistory.fieldVisitNotice.contains("not available"), "Missing field visit transport is not fake empty")
        check(try LeadVerification.parse(empty, leadID: "lead-a")?.calls.isEmpty == true, "Real empty response")
        check(try LeadVerification.parse(.null, leadID: "lead-a") == nil, "Null unavailable")
        for raw in ["{}", #"{"lead":{"_id":"other"},"calls":[],"legacyFollowups":[]}"#,
                    #"{"lead":{"_id":"lead-a"},"calls":[{}],"legacyFollowups":[]}"#,
                    #"{"lead":{"_id":"lead-a"},"calls":[{"callId":"c"},{"callId":"c"}],"legacyFollowups":[]}"#] {
            check((try? LeadVerification.parse(json(raw), leadID: "lead-a")) == nil, "Malformed or foreign verification cannot become empty success")
        }
        let full = json(#"{"lead":{"_id":"legacy","coreLeadId":"lead-a"},"calls":[{"callId":"c","summary":"AI suggestion","confirmedOutcome":"follow_up","confirmedRemarks":"Staff decision","objections":["Budget"],"talkTime":"32"}],"legacyFollowups":[{"_id":"old","notes":"Imported note","status":"open"}]}"#)
        let parsed = try LeadVerification.parse(full, leadID: "lead-a")!
        check(parsed.calls[0].feedback == "AI suggestion" && parsed.calls[0].confirmedNotes == "Staff decision", "AI is separate from saved decision")
        check(parsed.calls[0].talkSeconds == 32 && parsed.legacy[0].notes == "Imported note", "Talk time and legacy rows retained")
        check(LeadWorkspaceReview.banner("agent_review", call: TimelineCall(callId: "c"))?.title == "AI summary unavailable", "Missing AI is not ready")
        let a = MyWorkSessionIdentity.create(token: "a", staffID: "a", authority: "https://example.test/")!
        let b = MyWorkSessionIdentity.create(token: "b", staffID: "b", authority: "https://example.test/")!
        var current: MyWorkSessionIdentity? = a
        var allowed = true
        let source = WorkspaceSource()
        let store = LeadVerificationStore(source: source, leadID: "lead-a", session: { current }, allowed: { allowed })
        check(await source.reads == 0, "Default section has no verification read")
        store.activate(); store.activate()
        while await source.reads < 1 { await Task.yield() }
        await source.finish(empty); await store.task?.value
        check(store.state.status == .ready && store.state.data?.calls.isEmpty == true, "Actual store paints valid empty")
        store.deactivate(); store.activate(); await Task.yield()
        check(await source.reads == 1, "Section cycles do not fan out")
        store.deactivate()
        current = MyWorkSessionIdentity.create(token: "renewed", staffID: "a", authority: "https://example.test/")!
        store.sessionChanged()
        store.resumeIfVisible(); await Task.yield()
        check(await source.reads == 1, "Queued idle notification after hide cannot reopen a hidden read")
        store.activate(force: true)
        while await source.reads < 2 { await Task.yield() }
        let old = store.task
        current = b; allowed = false; store.sessionChanged()
        await source.finish(full); await old?.value
        check(store.state.data == nil, "Late A response cannot paint B")
        store.activate(force: true); await Task.yield()
        check(await source.reads == 2, "Retired pane cannot read")
        let refreshSource = WorkspaceRefreshSource()
        let parent = MyWorkLeadStore(source: refreshSource, leadId: "lead-a", session: { a })
        await parent.loadAndWait()
        parent.selectSection(.verification)
        await parent.verification.task?.value
        await parent.refreshVisibleSection()
        let timelineReads = await refreshSource.timelineReads
        let verificationReads = await refreshSource.verificationReads
        check(timelineReads == 2 && verificationReads == 2, "Explicit refresh reads current section once and refreshes existing lead header once")
        await refreshSource.holdNextTimeline()
        let delayedRefresh = Task { await parent.refreshVisibleSection() }
        while await refreshSource.timelineReads < 3 { await Task.yield() }
        parent.pauseSection()
        await refreshSource.releaseTimeline()
        await delayedRefresh.value
        check(await refreshSource.verificationReads == 2, "Late header refresh after hide cannot start a hidden verification request")
        parent.selectSection(.history)
        parent.pauseSection(); parent.selectSection(.history)
        check(parent.section == .history, "History is a real native section")
        let historyTimelineReads = await refreshSource.timelineReads
        let historyVerificationReads = await refreshSource.verificationReads
        check(historyTimelineReads == 3 && historyVerificationReads == 2, "A legacy-only fixture with no canonical Core identity adds no history RPC")
        let actionSource = WorkspaceSource()
        let actions = LeadVerificationStore(source: actionSource, leadID: "lead-a", session: { a }, allowed: { true })
        actions.activate()
        while await actionSource.reads < 1 { await Task.yield() }
        await actionSource.finish(full); await actions.task?.value
        check(actions.canOpenCall("c") && !actions.canOpenCall("unknown"), "Only a current visible server-returned call can open review")
        actions.deactivate()
        check(!actions.canOpenCall("c"), "Retired row callbacks cannot navigate from a hidden section")
        // MMS read-only profile: core real-estate keys, saved staff value vs AI suggestion.
        let timeline = json(#"{"mainLead":{"_id":"lead-m","contactName":"Synthetic name","manualProfile":{"propertyType":"Villa"}},"aggregatedProfile":{"propertyType":"Villa","fundingPlan":"Loan","propertyInterest":{"location":"Kovai"}},"aiProfile":{"fundingPlan":"Loan","profession":"Unknown"},"calls":[]}"#)
        let profile = LeadProfileSnapshot.parse(timeline)
        check(profile?.leadId == "lead-m", "profile keeps the lead id")
        check(profile?.value("propertyType") == ProfileValue(text: "Villa", origin: .manual), "saved staff value wins")
        check(profile?.value("fundingPlan") == ProfileValue(text: "Loan", origin: .ai), "AI value is labelled AI")
        check(profile?.value("propertyInterest.location") == ProfileValue(text: "Kovai", origin: .suggested), "nested interest read")
        check(profile?.value("clientName") == ProfileValue(text: "Synthetic name", origin: .lead), "lead name fallback")
        check(profile?.value("profession").origin == .empty, "Unknown is not a value")
        check(LeadProfileSnapshot.parse(json(#"{"mainLead":{"_id":"x","manualProfile":"bad"}}"#)) == nil, "malformed profile unavailable")
        check(LeadTimelineParser.parse(timeline)?.profile == profile, "timeline carries the profile")
        print("LeadWorkspaceTests: \(count) checks passed; synthetic reads only")
    }
}
