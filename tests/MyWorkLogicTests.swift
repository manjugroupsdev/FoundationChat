import Foundation

// MMS-328: ported from Aivida Airix eb1ecc5 tests and adapted to the MMS layers.

// AX-236: My Work pure logic — lenient parser, request building, labels,
// timeline (AX-219 talk vs ring), and the MyWorkStore / MyWorkLeadStore
// state machines driven by a fake source. No network, no real data.
// Compiled with FoundationChat/Services/TelecallerCoreModels.swift,
// MyWorkModels.swift, MyWorkFormat.swift, MyWorkLeadTimeline.swift and
// MyWorkStore.swift.

/// Scripted core: replies by request, records what was asked.
final class FakeSource: MyWorkSource, @unchecked Sendable {
    private let lock = NSLock()
    private var _missions: [MissionRequest] = []
    private var _searches: [MissionSearchRequest] = []
    private var _timelines: [LeadTimelineRequest] = []
    var missionHandler: @Sendable (MissionRequest) async throws -> MyWorkJSON = { _ in .null }
    var searchHandler: @Sendable (MissionSearchRequest) async throws -> MyWorkJSON = { _ in .array([]) }
    var timelineHandler: @Sendable (LeadTimelineRequest) async throws -> MyWorkJSON = { _ in .null }

    var missions: [MissionRequest] { lock.lock(); defer { lock.unlock() }; return _missions }
    var searches: [MissionSearchRequest] { lock.lock(); defer { lock.unlock() }; return _searches }
    var timelines: [LeadTimelineRequest] { lock.lock(); defer { lock.unlock() }; return _timelines }

    func mission(_ request: MissionRequest) async throws -> MyWorkJSON {
        lock.withLock { _missions.append(request) }
        return try await missionHandler(request)
    }

    func search(_ request: MissionSearchRequest) async throws -> MyWorkJSON {
        lock.withLock { _searches.append(request) }
        return try await searchHandler(request)
    }

    var dayRequests: [DayStatsRequest] = []
    var dayReply: MyWorkJSON = .null
    func dayStats(_ request: DayStatsRequest) async throws -> MyWorkJSON {
        lock.withLock { dayRequests.append(request) }
        return dayReply
    }

    func timeline(_ request: LeadTimelineRequest) async throws -> MyWorkJSON {
        lock.withLock { _timelines.append(request) }
        return try await timelineHandler(request)
    }
}

@MainActor
final class FakeCache: MyWorkCache {
    var store: [String: MyWorkJSON] = [:]
    func load(_ viewKey: String) -> MyWorkJSON? { store[viewKey] }
    func save(_ viewKey: String, _ page: MyWorkJSON) { store[viewKey] = page }
}

/// Sleeps recorded but instant, so timing rules are checked without waiting.
final class SleepLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _waits: [Int64] = []
    var waits: [Int64] { lock.lock(); defer { lock.unlock() }; return _waits }
    func sleep(_ ms: Int64) async {
        lock.withLock { _waits.append(ms) }
        await Task.yield()
    }
}

func json(_ text: String) -> MyWorkJSON { MyWorkJSON.parse(text)! }

/// A page reply with `count` rows starting at `start`.
func pageJSON(_ page: Int, totalPages: Int, rows: Range<Int>, extra: String = "") -> MyWorkJSON {
    let items = rows.map { #"{"id":"work:\#($0)","kind":"followup","title":"Row \#($0)","clientName":"Customer \#($0)"}"# }
        .joined(separator: ",")
    return json(#"""
    {"items":[\#(items)],"page":\#(page),"totalPages":\#(totalPages),"totalItems":\#(totalPages * 30),
     "goal":40,"completed":10,"progressPercent":25,"urgentCount":2,
     "stageCounts":{"yet_to_call":20,"ai_processing":3,"outcome_pending":9,"completed":8},
     "queueCounts":{"all":40,"followup":26,"call_review":12},
     "queueStageCounts":{"call_review":{"yet_to_call":0,"ai_processing":2,"outcome_pending":0,"completed":10},
                         "followup":{"yet_to_call":0,"outcome_pending":4}},
     "summaryCounts":{"pendingWork":20,"followup":14,"reviewPending":12}\#(extra)}
    """#)
}

func settle() async {
    for _ in 0..<20 { await Task.yield() }
}

@main
struct MyWorkLogicTests {
    @MainActor
    static func main() async throws {
        var count = 0
        func check(_ condition: Bool, _ message: String) {
            precondition(condition, message)
            count += 1
        }

        // 26 Nov 2026 10:07:30 IST = 04:37:30 UTC.
        let now: Int64 = 1_795_667_850_000

        // MARK: Parser — lenient, one bad field never kills the list.
        do {
            let page = MissionParser.page(json(#"""
            {"items":[
              {"id":"work:1","kind":"followup","title":"Follow up - Call back","clientName":"  A  ","phone":9876543210,
               "callAt":"1795600000000","urgent":"yes","repeatCount":3.0,"missingDetails":["email"," ",5],
               "agentScore":"4.25","dueAt":{"bad":1},"isAutomaticRetry":true},
              {"kind":"followup","title":"no id"},
              "garbage",
              {"id":42,"kind":"call_review"}
            ],"totalItems":"57","totalPages":2,"stageCounts":{"yet_to_call":"20","bad":"x","ai_processing":3.9},
              "queueStageCounts":{"all":{"completed":5},"weird":7},"canViewTeam":"true","scope":5}
            """#))!
            check(page.items.count == 2, "rows without id / non-objects dropped, others kept")
            let a = page.items[0]
            check(a.clientName == "A", "strings trimmed")
            check(a.phone == "9876543210", "numeric phone read as text")
            check(a.callAt == 1_795_600_000_000, "numeric string timestamp")
            check(a.urgent == false, "non-bool urgent → default false")
            check(a.repeatCount == 3, "3.0 → 3")
            check(a.missingDetails == ["email", "5"], "blank detail dropped")
            check(a.agentScore == 4.25, "numeric string double")
            check(a.dueAt == nil, "object dueAt → nil, row kept")
            check(a.isAutomaticRetry, "bool")
            check(a.status == "pending" && a.workState == "call_due", "defaults")
            check(page.items[1].id == "42" && page.items[1].kind == "call_review", "numeric id read as text")
            check(page.totalItems == 57 && page.totalPages == 2 && page.page == 1, "page counters")
            check(page.stageCounts == ["yet_to_call": 20, "ai_processing": 3], "counts: numeric strings, bad skipped")
            check(page.queueStageCounts["all"] == ["completed": 5] && page.queueStageCounts["weird"] == [:], "nested counts")
            check(page.canViewTeam == false && page.scope == "5", "bool strict, scope from number")
            check(MissionParser.page(json("[]")) == nil && MissionParser.page(nil) == nil, "non-object page → nil")
            check(MissionParser.items(json(#"[{"id":"x","kind":"abandoned"}]"#)).first?.kind == "abandoned", "search array")
            check(MissionParser.items(json(#"{"items":[]}"#)).isEmpty, "search non-array → []")
            // Round trip through the cache encoding.
            let raw = pageJSON(1, totalPages: 1, rows: 0..<2)
            let encoded = try JSONEncoder().encode(raw)
            check(MissionParser.page(MyWorkJSON.parse(encoded)) == MissionParser.page(raw), "cached JSON re-parses the same")
        }

        // MARK: Requests.
        do {
            var filters = WorkFilters()
            let req = MyWorkFormat.missionRequest(filters, page: 0, nowMs: now)
            check(req.now == now - (now % 120_000), "now bucketed to 2 min")
            check(req.startDayKey == "2026-11-26" && req.endDayKey == "2026-11-26", "today IST")
            check(req.page == 1 && req.pageSize == 30, "page clamped, 30 rows")
            check(req.stage == "yet_to_call" && req.queueFilter == "all" && req.leadStatus == "all", "defaults")
            check(req.dateSort == "round", "dateSort always sent (round)")
            check(req.outcome == nil && req.includeStaffOptions == false, "no outcome off Completed")
            let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(req)) as! [String: Any]
            check(body["dateSort"] as? String == "round" && body["outcome"] == nil, "encoded: dateSort present, outcome omitted")
            filters.stage = .completed
            filters.outcome = "follow_up"
            filters.sort = .oldest
            filters.datePreset = .last7Days
            let completed = MyWorkFormat.missionRequest(filters, page: 2, nowMs: now)
            check(completed.outcome == "follow_up" && completed.dateSort == "asc", "outcome on Completed, asc")
            check(completed.startDayKey == "2026-11-20" && completed.endDayKey == "2026-11-26", "last 7 days")
            filters.datePreset = .yesterday
            check(MyWorkFormat.dayRange(filters, nowMs: now) == ("2026-11-25", "2026-11-25"), "yesterday")
            filters.datePreset = .custom
            filters.customStart = "2026-11-24"
            filters.customEnd = "2026-11-02"
            check(MyWorkFormat.dayRange(filters, nowMs: now) == ("2026-11-02", "2026-11-24"), "custom ordered")
            check(MyWorkFormat.rangeLabel(filters, nowMs: now) == "02 Nov – 24 Nov", "custom range label")
            filters.customEnd = "bad"
            check(MyWorkFormat.dayRange(filters, nowMs: now) == ("2026-11-24", "2026-11-24"), "bad end → start")
            // Just before IST midnight vs just after (UTC 18:29 / 18:31).
            let lateUTC: Int64 = 1_795_631_340_000 // 25 Nov 18:29 UTC = 25 Nov 23:59 IST
            check(MyWorkFormat.dayKey(lateUTC) == "2026-11-25", "IST day before midnight")
            check(MyWorkFormat.dayKey(lateUTC + 120_000) == "2026-11-26", "IST day after midnight")
            check(MyWorkFormat.searchRequest(" a ", nowMs: now) == nil, "search needs 2 chars")
            check(MyWorkFormat.searchRequest(" ab ", nowMs: now) == MissionSearchRequest(now: now, query: "ab", limit: 50), "search request")
            var active = WorkFilters()
            check(active.activeSheetFilters == 0, "defaults: no active filters")
            active.outcome = "trash"
            check(active.activeSheetFilters == 0, "outcome counts only on Completed")
            active.stage = .completed
            active.sort = .newest
            active.leadStatus = "hot"
            active.datePreset = .yesterday
            check(active.activeSheetFilters == 4, "four active filters")
            check(MyWorkStore.viewKey(WorkFilters()) == "yet_to_call_all_today___round_all_all", "view key")
        }

        // MARK: Rows.
        do {
            check(MyWorkFormat.maskPhone("+91 98765 43210") == "98••••3210", "mask: last 10, first2 + last4")
            check(MyWorkFormat.maskPhone("12345") == "12345", "short kept")
            check(MyWorkFormat.maskPhone(nil) == "Phone unavailable" && MyWorkFormat.maskPhone("--") == "Phone unavailable", "empty")
            check(MyWorkFormat.maskPhone("0442345678") == "04••••5678", "10 digits")

            var item = MissionItem(id: "work:1", kind: "followup")
            item.title = "Follow-up: Discuss plan"
            item.organizationName = "Clinic"
            item.phone = "9876543210"
            check(MyWorkFormat.displayName(item) == "Unnamed customer", "unnamed")
            check(MyWorkFormat.detailLine(item) == "Clinic · Discuss plan · 98••••3210", "detail line")
            item.clientName = "clinic"
            item.leadCode = "AX-7"
            check(MyWorkFormat.detailLine(item) == "Discuss plan · AX-7", "org equal to name dropped, lead code wins")
            check(MyWorkFormat.cleanTitle("follow up – x") == "x" && MyWorkFormat.cleanTitle("FOLLOWUP:y") == "y", "clean title")
            // OPPO check: phones inside titles masked, lead codes readable.
            check(MyWorkFormat.cleanTitle("Call back 9876543210") == "Call back 98••••3210", "phone in title masked")
            check(MyWorkFormat.maskPhonesInText("Call +91 90000 01234 now") == "Call 90••••1234 now", "spaced +91 masked")
            check(MyWorkFormat.cleanTitle("Call back · 1000009865") == "Call back · 1000009865", "lead code kept")
            check(MyWorkFormat.maskPhonesInText("a 9876543210 b 9123456789") == "a 98••••3210 b 91••••6789", "two numbers")

            item.dueAt = now - (2 * 3600 + 5 * 60) * 1000
            check(MyWorkFormat.timeLabel(item)?.hasPrefix("Due 26 Nov") == true, "follow-up due label")
            check(MyWorkFormat.stateChip(item, nowMs: now) == MyWorkChip("Call due", .neutral), "call due")
            item.urgent = true
            check(MyWorkFormat.stateChip(item, nowMs: now) == MyWorkChip("Overdue 2h 5m", .error), "overdue h m")
            check(MyWorkFormat.overdueLabel(now - 12 * 60_000, nowMs: now) == "Overdue 12m", "overdue m")
            check(MyWorkFormat.overdueLabel(now - (26 * 60) * 60_000, nowMs: now) == "Overdue 1d 2h", "overdue d h")
            check(MyWorkFormat.overdueLabel(now + 60_000, nowMs: now) == "Overdue" && MyWorkFormat.overdueLabel(nil, nowMs: now) == "Overdue", "not yet / unknown")
            var missed = MissionItem(id: "abandoned:9", kind: "abandoned")
            missed.urgent = true
            check(MyWorkFormat.stateChip(missed, nowMs: now) == MyWorkChip("Callback overdue", .error), "callback overdue")
            missed.callAt = now
            check(MyWorkFormat.timeLabel(missed)?.hasPrefix("Called ") == true, "called label")
            missed.callDirection = "inbound"
            check(MyWorkFormat.timeLine(missed, showAgent: false)?.hasSuffix(" · Inbound") == true, "time line direction")
            missed.workState = "ai_processing"
            check(MyWorkFormat.stateChip(missed, nowMs: now) == MyWorkChip("AI processing", .info), "ai chip")

            check(MyWorkFormat.statusChip(item) == MyWorkChip("Follow-up", .info), "pending follow-up chip")
            var lead = MissionItem(id: "work:2", kind: "first_contact")
            lead.customerStageLabel = "Booking done"
            lead.leadStatus = "New"
            check(MyWorkFormat.statusChip(lead) == MyWorkChip("Pending", .neutral), "hidden stage → status, new → pending")
            lead.customerStageLabel = "CP visit"
            lead.leadStatus = "warm"
            check(MyWorkFormat.statusChip(lead) == MyWorkChip("Warm", .warning), "CP hidden, warm")
            lead.customerStageLabel = "Consultation"
            check(MyWorkFormat.statusChip(lead) == MyWorkChip("Consultation", .success), "stage label")
            check(MyWorkFormat.normalizeStatus("Not-Interested") == "not_interested" && MyWorkFormat.normalizeStatus("rejected") == "not_interested", "normalize")
            check(MyWorkFormat.leadStatusLabel("odd_status") == "Odd status", "fallback label")
            check(MyWorkFormat.outcomeLabel("other") == "Online meet / Other" && MyWorkFormat.outcomeLabel("invalid_lead") == "Invalid lead", "outcome labels")

            var done = MissionItem(id: "work:3", kind: "followup")
            done.workState = "completed"
            done.status = "completed"
            done.completionType = "no_response"
            done.outcomeResult = "follow_up"
            done.repeatCount = 2
            done.missingDetails = ["a"]
            done.reassignedAt = 1
            done.agentScore = 4.25
            done.completedAt = now
            let chips = MyWorkFormat.extraChips(done)
            check(chips.map(\.text) == ["No response", "Follow-up", "Called 2 times", "1 detail missing", "Reassigned"], "extra chips")
            check(MyWorkFormat.timeLine(done, showAgent: false)?.hasSuffix("Agent 4.2") == true
                  || MyWorkFormat.timeLine(done, showAgent: false)?.hasSuffix("Agent 4.3") == true, "agent score on completed")
            var retry = MissionItem(id: "work:4", kind: "followup")
            retry.isAutomaticRetry = true
            retry.autoRetryDueAt = now
            check(MyWorkFormat.retryChip(retry) == MyWorkChip("Automatic retry · 10:07", .info), "auto retry chip IST")

            var review = MissionItem(id: "review:5", kind: "call_review")
            review.phone = "9876543210"
            check(!MyWorkFormat.canCall(review), "call reviews have no call button")
            check(MyWorkFormat.canCall(item), "follow-up callable")
            check(!MyWorkFormat.canCall(MissionItem(id: "x", kind: "abandoned")), "nothing to dial")
            check(MyWorkFormat.isFollowUp(item) && !MyWorkFormat.isFollowUp(lead), "follow-up purpose only for follow-ups")

            check(MyWorkFormat.outcomeSource(review) == MyWorkOutcomeSource(callEntryId: "5"), "review: source")
            var ab = MissionItem(id: "abandoned:A1", kind: "abandoned")
            check(MyWorkFormat.outcomeSource(ab) == MyWorkOutcomeSource(sourceAbandonedCallId: "A1"), "abandoned: source")
            ab.callId = "C9"
            check(MyWorkFormat.outcomeSource(ab) == MyWorkOutcomeSource(sourceAbandonedCallId: "C9"), "callId preferred")
            check(MyWorkFormat.outcomeSource(MissionItem(id: "mobile_missed:M", kind: "mobile_missed")) == MyWorkOutcomeSource(sourceAbandonedCallId: "M"), "mobile missed")
            check(MyWorkFormat.outcomeSource(MissionItem(id: "followup:F", kind: "followup")) == MyWorkOutcomeSource(sourceFollowupId: "F"), "followup")
            check(MyWorkFormat.outcomeSource(MissionItem(id: "work:", kind: "x")) == MyWorkOutcomeSource(), "empty after prefix")

            let page = MissionParser.page(pageJSON(1, totalPages: 1, rows: 0..<1))!
            check(MyWorkFormat.firstNonEmptyStage(.callReview, page: page, current: .toCall) == .aiReview, "call review order")
            check(MyWorkFormat.firstNonEmptyStage(.followup, page: page, current: .completed) == .outcome, "followup order")
            check(MyWorkFormat.firstNonEmptyStage(.abandoned, page: page, current: .completed) == .completed, "no counts → current")
            check(MyWorkFormat.headerSubtitle(WorkFilters(), total: 1, nowMs: now) == "Today · 1 item", "subtitle")
        }

        // MARK: Timeline (AX-219).
        do {
            let data = LeadTimelineParser.parse(json(#"""
            {"mainLead":{"_id":"L1","leadCode":"AX-1","mobileNumber":"9876543210","source":"facebook",
                         "followUpStatus":"follow_up","aiLeadStatus":"hot","assignedStaff":{"name":"Agent A"},
                         "manualProfile":{"organizationType":"multi_specialty","city":"Chennai"}},
             "aggregatedProfile":{"clientName":"Customer","organizationName":"Org","summary":"profile summary"},
             "totalCalls":"7",
             "calls":[
               {"callId":"c1","callAt":1795600000000,"status":"NO ANSWER","callDuration":"00:00:35","callType":"OUTBOUND","agentName":"Agent A",
                "analysis":{"status":"processing"}},
               {"callId":"c2","creationTime":1795500000000,"asterCallStatus":"ANSWERED","talkTime":"1m 5s","duration":90,"callType":"in",
                "analysis":{"summary":"Interested","leadDecision":{"action":"SCHEDULE_CALLBACK"},"status":"completed"},
                "confirmedOutcome":"client_place_visit"},
               {"callId":"c3","status":"answered","callDuration":45,"callEntryStatus":"agent_review"},
               7
             ]}
            """#))!
            check(data.lead.id == "L1" && data.lead.contactName == "Customer", "name from aggregated profile")
            check(data.lead.temperature == "hot" && data.lead.assignedToStaffName == "Agent A", "fallback fields")
            check(data.lead.location == "Chennai" && data.lead.organizationName == "Org", "manual/agg")
            check(data.totalCalls == 7 && data.calls.count == 3, "calls parsed, junk dropped")
            let c1 = data.calls[0], c2 = data.calls[1], c3 = data.calls[2]
            check(CallTalkTime.label(c1) == "0:35 ring", "unanswered → ring time")
            check(CallTalkTime.statusLabel(c1) == "No answer" && CallTalkTime.directionLabel(c1) == "Outgoing", "status/direction")
            check(c2.callAt == 1_795_500_000_000 && c2.talkTimeSec == 65, "creationTime, 1m 5s")
            check(CallTalkTime.label(c2) == "1:05" && CallTalkTime.statusLabel(c2) == "Answered", "talk time")
            check(CallTalkTime.directionLabel(c2) == "Incoming", "in")
            check(CallTalkTime.label(c3) == "0:45", "answered without talk → duration")
            check(CallTalkTime.chips(c1) == [MyWorkChip("AI processing", .info)], "ai processing chip")
            check(CallTalkTime.chips(c2) == [MyWorkChip("Field visit", .success)], "outcome chip")
            check(CallTalkTime.chips(c3) == [MyWorkChip("Outcome pending", .warning)], "pending chip")
            check(data.latestAnalysed?.callId == "c2", "AI brief = latest analysed")
            let brief = MyWorkLeadFormat.aiBrief(data)!
            check(brief.summary == "Interested" && brief.action == "Suggested: Schedule callback", "AI brief")
            check(CallTalkTime.parseSeconds(json(#""1:05""#)) == 65 && CallTalkTime.parseSeconds(json(#""1h""#)) == 3600, "parse")
            check(CallTalkTime.parseSeconds(json(#""abc""#)) == nil && CallTalkTime.parseSeconds(json(#""1:x""#)) == nil, "bad")
            check(CallTalkTime.parseSeconds(json(#""nan""#)) == nil && CallTalkTime.parseSeconds(json("true")) == nil, "nan / bool")
            check(MyWorkLeadFormat.orgLine(data.lead, item: nil) == "Org · Multi specialty", "org line")
            check(MyWorkLeadFormat.codeLine(data.lead, item: nil) == "AX-1 · 98••••3210", "code line masked")
            let header = MyWorkLeadFormat.headerChips(data.lead, item: nil, nowMs: now)
            check(header == [MyWorkChip("Hot", .error), MyWorkChip("Follow-up", .neutral), MyWorkChip("Facebook", .info)], "header chips")
            let details = MyWorkLeadFormat.details(data)
            check(details.first?.label == "Assigned to" && details[1].label == "Latest call" && details[1].value.hasSuffix("0:35 ring"), "details")
            check(MyWorkLeadFormat.Detail(label: "x", value: String(repeating: "a", count: 181)).isLong, "long value clamps")
            check(LeadTimelineParser.parse(json(#"{"mainLead":{}}"#)) == nil && LeadTimelineParser.parse(.null) == nil, "no lead → nil")
            check(MyWorkLeadFormat.initial("  zed") == "Z" && MyWorkLeadFormat.initial(" ") == "?", "initial")
        }

        // MARK: Store — cache-first, paging, refresh, filters, errors.
        do {
            let source = FakeSource()
            let cache = FakeCache()
            let sleeps = SleepLog()
            source.missionHandler = { req in
                pageJSON(req.page, totalPages: 3, rows: ((req.page - 1) * 30)..<(req.page * 30))
            }
            cache.store[MyWorkStore.viewKey(WorkFilters())] = pageJSON(1, totalPages: 1, rows: 100..<102)
            let store = MyWorkStore(source: source, cache: cache, clock: { now }, sleep: { await sleeps.sleep($0) })
            store.start()
            check(store.state.items.count == 2 && store.state.fromCache && !store.state.loading, "cache painted first")
            await store.loadTask?.value
            check(store.state.items.count == 30 && !store.state.fromCache && store.state.loadedPages == 1, "live page 1")
            check(store.state.totalPages == 3 && store.state.hasMore, "more pages")
            check(cache.store[MyWorkStore.viewKey(WorkFilters())] != nil, "page 1 cached")
            store.start()
            await settle()
            check(source.missions.count == 1, "start once")

            store.loadMore()
            store.loadMore() // ignored while loading
            await store.loadTask?.value
            check(store.state.items.count == 60 && store.state.loadedPages == 2, "page 2 appended")
            check(source.missions.count == 2 && source.missions[1].page == 2, "one page-2 read")

            // Refresh reloads both loaded pages.
            store.refresh()
            await store.loadTask?.value
            check(source.missions.suffix(2).map(\.page) == [1, 2], "refresh re-reads loaded pages")
            check(store.state.items.count == 60 && store.state.loadedPages == 2, "kept 60 rows")

            store.loadMore()
            await store.loadTask?.value
            check(store.state.loadedPages == 3 && !store.state.hasMore, "last page")
            store.loadMore()
            await settle()
            check(source.missions.count == 5, "no read past the last page")

            // Filter change: new generation, cache miss → skeleton, page 1.
            store.setStage(.completed)
            check(store.state.loading && store.state.items.isEmpty && store.state.showsSkeleton, "skeleton on a new view")
            await store.loadTask?.value
            check(source.missions.last?.stage == "completed" && store.state.items.count == 30, "completed tab loaded")
            store.setStage(.completed)
            await settle()
            check(source.missions.count == 6, "same filter → no reload")

            // Work type jumps to the first non-empty stage.
            store.setQueue(.callReview)
            await store.loadTask?.value
            check(store.state.filters.stage == .aiReview && source.missions.last?.queueFilter == "call_review", "queue jump")

            // Reset keeps stage + queue.
            var custom = store.state.filters
            custom.sort = .newest
            custom.leadStatus = "hot"
            store.setFilters(custom)
            await store.loadTask?.value
            check(source.missions.last?.dateSort == "desc" && source.missions.last?.leadStatus == "hot", "filters sent")
            store.resetFilters()
            await store.loadTask?.value
            check(store.state.filters == WorkFilters(stage: .aiReview, queue: .callReview), "reset keeps stage/queue")

            // A stale reply (old generation) is dropped.
            let gate = Gate()
            source.missionHandler = { req in
                if req.stage == "outcome_pending" { await gate.wait() }
                return pageJSON(1, totalPages: 1, rows: req.stage == "outcome_pending" ? 500..<501 : 0..<3)
            }
            store.setStage(.outcome)
            let stale = store.loadTask
            store.setStage(.toCall)
            await store.loadTask?.value
            await gate.open()
            await stale?.value
            check(store.state.filters.stage == .toCall && store.state.items.count == 3, "stale page ignored")

            // Errors: keep rows + notice; FORBIDDEN → no access.
            source.missionHandler = { _ in throw MyWorkCoreError.transient("down") }
            store.refresh(userInitiated: true)
            await store.loadTask?.value
            check(store.state.items.count == 3 && store.state.error != nil && store.state.notice != nil, "failed refresh keeps rows")
            check(!store.state.noAccess && !store.state.refreshing, "transient is not no-access")
            source.missionHandler = { _ in
                throw MyWorkCoreError.core(message: "FORBIDDEN: missing telecaller mission permission",
                                               rawMessage: "FORBIDDEN: missing telecaller mission permission")
            }
            store.setStage(.completed)
            await store.loadTask?.value
            check(store.state.noAccess && store.state.error == "You don't have access to My Work.", "forbidden → no access")
            source.missionHandler = { _ in throw MyWorkCoreError.noTelecallerAccess("No access") }
            store.refresh(userInitiated: true)
            await store.loadTask?.value
            check(store.state.noAccess, "exchange 403 → no access")
            source.missionHandler = { _ in throw URLError(.timedOut) }
            store.refresh(userInitiated: true)
            await store.loadTask?.value
            check(store.state.error == "Could not load My Work. Check your connection." && !store.state.noAccess, "other error text")
        }

        // MARK: Store — search debounce, after-call refresh.
        do {
            let source = FakeSource()
            let sleeps = SleepLog()
            source.missionHandler = { _ in pageJSON(1, totalPages: 1, rows: 0..<2) }
            source.searchHandler = { req in
                json(#"[{"id":"s1","kind":"followup","clientName":"\#(req.query)"}]"#)
            }
            let store = MyWorkStore(source: source, clock: { now }, sleep: { await sleeps.sleep($0) })
            store.start()
            await store.loadTask?.value
            store.setSearch("a")
            check(store.state.searchResults == nil && !store.state.isSearching, "1 char: no search")
            store.setSearch("ab")
            store.setSearch("abc")
            await store.searchTask?.value
            check(source.searches.map(\.query) == ["abc"], "debounced: only the last query sent")
            check(sleeps.waits.filter { $0 == 300 }.count >= 1, "300 ms debounce")
            check(store.state.searchResults?.first?.clientName == "abc" && store.state.visibleItems.count == 1, "results replace list")
            check(!store.state.hasMore, "no paging while searching")
            store.refresh()
            await store.searchTask?.value
            check(source.searches.count == 2, "refresh re-runs the search")
            store.setSearch("")
            check(store.state.searchResults == nil && store.state.visibleItems.count == 2, "clearing search restores list")

            let before = source.missions.count
            store.onCallEnded()
            await store.afterCallTask?.value
            await store.loadTask?.value
            check(sleeps.waits.suffix(2) == [5_000, 10_000], "after-call waits: 0, +5 s, +10 s (0/5/15 s)")
            check(source.missions.count > before, "after-call refresh read core")
        }

        // MARK: Lead store.
        do {
            let source = FakeSource()
            let sleeps = SleepLog()
            source.timelineHandler = { _ in json(#"{"mainLead":{"_id":"L1"},"calls":[]}"#) }
            let lead = MyWorkLeadStore(source: source, leadId: "L1", sleep: { await sleeps.sleep($0) })
            check(lead.state.loading, "starts loading")
            lead.load()
            await lead.task?.value
            check(lead.state.data?.lead.id == "L1" && !lead.state.loading, "timeline loaded")
            check(source.timelines.first == LeadTimelineRequest(leadId: "L1", includeCallDetails: true), "timeline request")
            source.timelineHandler = { _ in throw MyWorkCoreError.transient("x") }
            lead.load()
            await lead.task?.value
            check(lead.state.data != nil && lead.state.errorText?.hasPrefix("Couldn't refresh · ") == true, "refresh error keeps data")
            source.timelineHandler = { _ in .null }
            lead.load()
            await lead.task?.value
            check(lead.state.data == nil && lead.state.notFound, "authoritative missing lead clears stale data")
            check(!lead.canUsePane(), "missing lead exposes no stale actions (MMS: no profile editor)")
            let gone = MyWorkLeadStore(source: source, leadId: "L2", sleep: { await sleeps.sleep($0) })
            gone.load()
            await gone.task?.value
            check(gone.state.notFound && gone.state.errorText?.contains("isn't available") == true, "null → not found")
            let unavailableReads = source.timelines.count
            let unavailableWaits = sleeps.waits.count
            gone.onCallEnded()
            await gone.afterCallTask?.value
            check(source.timelines.count == unavailableReads && sleeps.waits.count == unavailableWaits, "unavailable lead starts no after-call reads or waits")
            source.timelineHandler = { _ in json(#"{"mainLead":{"_id":"L1"},"calls":[]}"#) }
            lead.load()
            await lead.task?.value
            check(lead.canUsePane(), "fresh successful read restores valid lead actions")
            lead.onCallEnded()
            await lead.afterCallTask?.value
            check(sleeps.waits.suffix(2) == [5_000, 10_000], "available lead preserves after-call waits")
            check(MyWorkLeadStore.pollMs == 15_000 && MyWorkStore.pollMs == 30_000, "poll intervals")
        }

        // MARK: Store — "Your day" (AX-244): on start, then at most every 60 s.
        do {
            let source = FakeSource()
            source.missionHandler = { _ in pageJSON(1, totalPages: 1, rows: 0..<1) }
            source.dayReply = json(#"{"calls":{"total":4,"answered":3},"followups":{"pendingOverdue":2}}"#)
            let store = MyWorkStore(source: source, clock: { now }, sleep: { _ in await Task.yield() })
            store.start()
            await store.dayTask?.value
            await settle()
            check(store.state.day?.calls == 4 && store.state.day?.answerRate == 75 && store.state.day?.followupsOverdue == 2, "day loaded")
            check(source.dayRequests.first == DayStatsRequest(dayKey: "2026-11-26"), "today IST, own scope")
            store.refresh()
            await settle()
            check(source.dayRequests.count == 1, "not again within 60 s")
            store.refresh(userInitiated: true)
            await store.dayTask?.value
            await settle()
            check(source.dayRequests.count == 2, "pull to refresh reloads it")
        }

        print("MyWorkLogicTests: \(count) checks passed")
    }
}

/// Holds a reply until opened.
actor Gate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        opened = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}
