import Foundation

// MMS-328: ported from Aivida Airix eb1ecc5 tests and adapted to the MMS layers.

private actor LookupTransport {
    struct Sent: Sendable { let request: MissionSearchRequest; let session: MyWorkSessionIdentity }
    private(set) var sent: [Sent] = []
    private var pending: [Int: CheckedContinuation<MyWorkJSON, Error>] = [:]
    func fetch(_ request: MissionSearchRequest, _ session: MyWorkSessionIdentity) async throws -> MyWorkJSON {
        let id = sent.count
        sent.append(Sent(request: request, session: session))
        // Intentionally non-cooperative: the real coordinator must reject stale completions.
        return try await withCheckedThrowingContinuation { pending[id] = $0 }
    }
    func resolve(_ id: Int, _ value: MyWorkJSON) { pending.removeValue(forKey: id)?.resume(returning: value) }
    func reject(_ id: Int, _ error: Error) { pending.removeValue(forKey: id)?.resume(throwing: error) }
}

private actor LookupDelay {
    private(set) var durations: [UInt64] = []
    private var waiting: CheckedContinuation<Void, Error>?
    func wait(_ duration: UInt64) async throws {
        durations.append(duration)
        try await withCheckedThrowingContinuation { waiting = $0 }
    }
    func release() { waiting?.resume(); waiting = nil }
}

@main struct KeypadLeadLookupTests {
    @MainActor static func main() async {
        var checks = 0
        func check(_ value: Bool, _ message: String) { precondition(value, message); checks += 1 }
        func row(_ id: String, coreID: String = "core-a", name: String = "Synthetic lead", phone: String = "9876543210", masked: Bool = false) -> MyWorkJSON {
            .object(["id": .string(id), "kind": .string("followup"), "coreLeadId": .string(coreID),
                     "clientName": .string(name), "phone": .string(phone), "phoneMasked": .bool(masked)])
        }
        let canonical = KeypadLeadDecoder.canonical("+91 98765 43210")!
        let single = MyWorkJSON.array([row("card-a")])
        check((try! KeypadLeadDecoder.matches(single, number: canonical)).count == 1, "valid exact authorized projection")
        check((try! KeypadLeadDecoder.matches(.array([row("card-a"), row("card-b")]), number: canonical)).count == 1, "duplicate cards dedupe by core ID")
        check((try! KeypadLeadDecoder.matches(.array([row("card-a"), row("card-b", coreID: "core-b")]), number: canonical)).count == 2, "different core IDs remain choices")
        check((try! KeypadLeadDecoder.matches(.array([row("masked", masked: true)]), number: canonical)).isEmpty, "masked phone cannot match")
        check((try! KeypadLeadDecoder.matches(.array([row("blank", name: " ")]), number: canonical)).isEmpty, "blank client name cannot match")
        check((try! KeypadLeadDecoder.matches(.array([row("other", phone: "+1 9876543210")]), number: canonical)).isEmpty, "same last ten digits are not exact canonical equality")
        for malformed in [MyWorkJSON.null, .object(["items": .array([])]), .array([.null]),
                          .array([.object(["id": .number(1)])]),
                          .array([row("card-a"), row("card-b", masked: true)]),
                          .array([row("card-a"), row("card-b", name: "Conflicting synthetic name")])] {
            do { _ = try KeypadLeadDecoder.matches(malformed, number: canonical); preconditionFailure("malformed projection accepted") }
            catch { check(error as? KeypadLookupFailure == .malformed, "malformed reply is not empty success") }
        }
        let session = MyWorkSessionIdentity.create(token: "synthetic-a", staffID: "staff-a", authority: "https://primary.example/")!
        let other = MyWorkSessionIdentity.create(token: "synthetic-b", staffID: "staff-b", authority: "https://primary.example/")!
        let renewed = MyWorkSessionIdentity.create(token: "synthetic-a-new", staffID: "staff-a", authority: "https://primary.example/")!
        let host = MyWorkSessionIdentity.create(token: "synthetic-a", staffID: "staff-a", authority: "https://other.example/")!
        let sheet = UUID()
        let initial = KeypadLookupContext(session: session, sheetID: sheet, viewReceipt: 1, draft: "9876543210")
        var current: KeypadLookupContext? = initial
        let transport = LookupTransport()
        let lookup = KeypadLeadLookup()
        let fetch: @Sendable (MissionSearchRequest, MyWorkSessionIdentity) async throws -> MyWorkJSON = {
            try await transport.fetch($0, $1)
        }
        var panel = KeypadPanelState()
        check(panel.mode == .keypad && !panel.select(.keypad), "opening keypad performs zero recent reads")
        check(panel.select(.recents) && !panel.select(.recents), "one explicit recent transition requests one read")
        check(!panel.select(.keypad) && panel.mode == .keypad, "returning to keypad performs zero recent reads")
        let automatic = KeypadLeadLookup()
        let delayed = LookupDelay()
        let autoTransport = LookupTransport()
        var autoCurrent: KeypadLookupContext? = initial
        let autoReceipt = automatic.edited(context: initial, allowed: true, purposeful: false)!
        check(automatic.loading, "valid edit reserves busy state synchronously before debounce")
        let autoJob = Task {
            await automatic.performDebounced(autoReceipt, now: 8, current: { autoCurrent }, sleep: { try await delayed.wait($0) }, fetch: {
                try await autoTransport.fetch($0, $1)
            })
        }
        for _ in 0..<1000 { if await delayed.durations.count == 1 { break }; await Task.yield() }
        let scheduledDelays = await delayed.durations
        let beforeDebounceCount = await autoTransport.sent.count
        check(scheduledDelays == [450_000_000] && beforeDebounceCount == 0, "production scheduler waits 450ms before any request")
        let formatted = KeypadLookupContext(session: session, sheetID: sheet, viewReceipt: 1, draft: "+91 98765 43210")
        autoCurrent = formatted
        check(automatic.edited(context: formatted, allowed: true, purposeful: false) == nil && automatic.loading, "same canonical format rebind does not schedule another read")
        await delayed.release()
        for _ in 0..<1000 { if await autoTransport.sent.count == 1 { break }; await Task.yield() }
        await autoTransport.resolve(0, single); await autoJob.value
        let completedAutoCount = await autoTransport.sent.count
        check(automatic.snapshot(current: formatted)?.lead.coreLeadID == "core-a" && completedAutoCount == 1, "one canonical pending response binds current raw input locally")
        check(!automatic.retirePending() && automatic.status == .found, "showing recents retains a completed same-context projection")
        check(automatic.edited(context: formatted, allowed: true, purposeful: false) == nil && automatic.snapshot(current: formatted) != nil, "returning visibly to unchanged keypad reuses the completed projection without HTTP")
        let beforeFormat = automatic.snapshot(current: formatted)!
        autoCurrent = initial
        check(automatic.edited(context: initial, allowed: true, purposeful: false) == nil, "completed formatting edit needs no second HTTP request")
        check(!automatic.acceptsCall(beforeFormat, session: session, sheetID: sheet, draft: formatted.draft), "old prepared input revision cannot survive a formatting edit")
        autoCurrent = formatted
        _ = automatic.edited(context: formatted, allowed: true, purposeful: false)
        check(!automatic.acceptsCall(beforeFormat, session: session, sheetID: sheet, draft: formatted.draft), "format A-B-A cannot resurrect a captured call receipt")
        let unchangedEdit = automatic.edited(context: formatted, allowed: true, purposeful: false)
        let unchangedAutoCount = await autoTransport.sent.count
        check(unchangedEdit == nil && unchangedAutoCount == 1, "same input, caret and paint do not repeat HTTP")
        automatic.clear()
        let cancelledDelay = LookupDelay()
        autoCurrent = initial
        let cancelledReceipt = automatic.edited(context: initial, allowed: true, purposeful: false)!
        let cancelledJob = Task {
            await automatic.performDebounced(cancelledReceipt, now: 9, current: { autoCurrent }, sleep: { try await cancelledDelay.wait($0) }, fetch: {
                try await autoTransport.fetch($0, $1)
            })
        }
        for _ in 0..<1000 { if await cancelledDelay.durations.count == 1 { break }; await Task.yield() }
        autoCurrent = nil; automatic.clear()
        await cancelledDelay.release(); await cancelledJob.value
        check(await autoTransport.sent.count == 1 && automatic.status == .idle, "dispose during debounce prevents fetch even with noncooperative delay")
        autoCurrent = initial
        _ = automatic.edited(context: initial, allowed: true, purposeful: false)
        check(automatic.retirePending() && automatic.status == .idle, "recents retires only a still-pending lookup")
        check(automatic.edited(context: initial, allowed: true, purposeful: false) != nil && automatic.loading, "visible return of a valid retained draft reserves a fresh bounded lookup")
        automatic.clear()
        let renewedContext = KeypadLookupContext(session: renewed, sheetID: sheet, viewReceipt: 2, draft: initial.draft)
        check(automatic.edited(context: renewedContext, allowed: true, purposeful: false) != nil && automatic.loading, "renewed visible primary receipt can reserve one lookup for a retained valid draft")
        check(automatic.edited(context: renewedContext, allowed: true, purposeful: false) == nil, "duplicate visible lifecycle hooks coalesce under the current receipt")
        automatic.clear()
        check(automatic.edited(context: initial, allowed: false, purposeful: false) == nil, "call-only edit does not schedule")
        check(automatic.edited(context: initial, allowed: true, purposeful: true) == nil, "purposeful edit does not schedule")
        let shortInput = KeypadLookupContext(session: session, sheetID: sheet, viewReceipt: 1, draft: "123")
        check(automatic.edited(context: shortInput, allowed: true, purposeful: false) == nil && !automatic.loading, "incomplete edit does not schedule")
        for replacement in [
            KeypadLookupContext(session: other, sheetID: sheet, viewReceipt: 1, draft: initial.draft),
            KeypadLookupContext(session: host, sheetID: sheet, viewReceipt: 1, draft: initial.draft),
            KeypadLookupContext(session: session, sheetID: UUID(), viewReceipt: 1, draft: initial.draft),
            KeypadLookupContext(session: session, sheetID: sheet, viewReceipt: 1, draft: "9876543211")
        ] {
            automatic.clear(); autoCurrent = initial
            let oldDelay = LookupDelay()
            let oldReceipt = automatic.edited(context: initial, allowed: true, purposeful: false)!
            let oldJob = Task {
                await automatic.performDebounced(oldReceipt, now: 9, current: { autoCurrent }, sleep: { try await oldDelay.wait($0) }, fetch: {
                    try await autoTransport.fetch($0, $1)
                })
            }
            for _ in 0..<1000 { if await oldDelay.durations.count == 1 { break }; await Task.yield() }
            autoCurrent = replacement
            _ = automatic.edited(context: replacement, allowed: true, purposeful: false)
            autoCurrent = initial
            _ = automatic.edited(context: initial, allowed: true, purposeful: false)
            await oldDelay.release(); await oldJob.value
            check(await autoTransport.sent.count == 1 && automatic.loading, "old delayed actor/origin/sheet/number A-B-A cannot issue HTTP for the new generation")
        }
        automatic.clear()
        func waitForRequests(_ count: Int) async {
            for _ in 0..<1000 { if await transport.sent.count >= count { return }; await Task.yield() }
            preconditionFailure("synthetic lookup was not issued")
        }
        // Opening/editing never calls this explicit method. Denied/purposeful/invalid input stays zero-read.
        await lookup.search(context: initial, allowed: false, purposeful: false, now: 1, current: { current }, fetch: fetch)
        await lookup.search(context: initial, allowed: true, purposeful: true, now: 1, current: { current }, fetch: fetch)
        let invalid = KeypadLookupContext(session: session, sheetID: sheet, viewReceipt: 1, draft: "123")
        await lookup.search(context: invalid, allowed: true, purposeful: false, now: 1, current: { invalid }, fetch: fetch)
        check(await transport.sent.count == 0, "call-only, purpose and incomplete numbers issue zero lookups")
        let reserved = lookup.begin(context: initial, allowed: true, purposeful: false)!
        check(lookup.loading && lookup.snapshot(current: initial) == nil, "Search reserves busy state before its task can run")
        check(lookup.begin(context: initial, allowed: true, purposeful: false) == nil, "second synchronous Search cannot reserve another request")
        lookup.clear()
        await lookup.perform(reserved, now: 1, current: { current }, fetch: fetch)
        check(await transport.sent.count == 0, "retired reservation cannot issue HTTP later")

        let first = Task { await lookup.search(context: initial, allowed: true, purposeful: false, now: 7, current: { current }, fetch: fetch) }
        await waitForRequests(1)
        await lookup.search(context: initial, allowed: true, purposeful: false, now: 7, current: { current }, fetch: fetch)
        check(await transport.sent.count == 1 && lookup.loading, "double Search coalesces and blocks blind Call")
        let sent = await transport.sent[0]
        check(sent.request.query == canonical && sent.request.limit == 50 && sent.request.selectedStaffId == session.staffID && sent.request.organizationType == nil && sent.session == session, "query uses existing request and initiating owner only")
        await transport.resolve(0, single); await first.value
        check(lookup.status == .found && lookup.selected?.coreLeadID == "core-a", "unique match associates without originating")
        let selection = lookup.snapshot(current: initial)!
        check(lookup.acceptsCall(selection, session: session, sheetID: sheet, draft: initial.draft), "immutable call snapshot valid control")
        check(!lookup.acceptsCall(selection, session: other, sheetID: sheet, draft: initial.draft), "call snapshot cannot become staff B")
        check(!lookup.acceptsCall(selection, session: renewed, sheetID: sheet, draft: initial.draft), "old token receipt cannot revive on renewal")
        check(!lookup.acceptsCall(selection, session: session, sheetID: sheet, draft: "+91 9876543210"), "any raw text edit invalidates association")
        lookup.clear()
        check(!lookup.acceptsCall(selection, session: session, sheetID: sheet, draft: initial.draft), "clear invalidates old captured call association")

        let changes: [KeypadLookupContext?] = [nil,
            KeypadLookupContext(session: other, sheetID: sheet, viewReceipt: 1, draft: initial.draft),
            KeypadLookupContext(session: host, sheetID: sheet, viewReceipt: 1, draft: initial.draft),
            KeypadLookupContext(session: session, sheetID: UUID(), viewReceipt: 1, draft: initial.draft),
            KeypadLookupContext(session: session, sheetID: sheet, viewReceipt: 2, draft: initial.draft),
            KeypadLookupContext(session: session, sheetID: sheet, viewReceipt: 1, draft: "+91 9876543210")]
        for changed in changes {
            current = initial
            let id = await transport.sent.count
            let job = Task { await lookup.search(context: initial, allowed: true, purposeful: false, now: 1, current: { current }, fetch: fetch) }
            await waitForRequests(id + 1)
            current = changed; lookup.clear()
            await transport.resolve(id, single); await job.value
            check(lookup.status == .idle && lookup.selected == nil && lookup.candidates.isEmpty, "late actor/origin/sheet/view/text/dismiss reply cannot publish")
        }
        current = initial
        var retiredChoice: KeypadLeadLookup.ChoiceReceipt?
        for (reply, expected) in [(MyWorkJSON.array([]), KeypadLookupStatus.noMatch),
                                  (.array([row("one"), row("two", coreID: "core-b")]), .choose),
                                  (.object(["items": .array([])]), .failed(.malformed))] {
            lookup.clear()
            let id = await transport.sent.count
            let job = Task { await lookup.search(context: initial, allowed: true, purposeful: false, now: 1, current: { current }, fetch: fetch) }
            await waitForRequests(id + 1); await transport.resolve(id, reply); await job.value
            check(lookup.status == expected, "empty, ambiguous and malformed remain distinct")
            if expected == .choose {
                check(lookup.snapshot(current: initial) == nil && lookup.requiresChoice, "ambiguity cannot call arbitrary first")
                retiredChoice = lookup.choiceReceipt(current: initial)
                lookup.select("core-b", receipt: lookup.choiceReceipt(current: initial), current: initial)
                check(lookup.snapshot(current: initial)?.lead.coreLeadID == "core-b", "explicit authorized candidate selection")
            }
        }
        lookup.clear()
        let choiceID = await transport.sent.count
        let choiceJob = Task { await lookup.search(context: initial, allowed: true, purposeful: false, now: 1, current: { current }, fetch: fetch) }
        await waitForRequests(choiceID + 1)
        await transport.resolve(choiceID, .array([row("new-one"), row("new-two", coreID: "core-b")]))
        await choiceJob.value
        lookup.select("core-b", receipt: retiredChoice, current: initial)
        check(lookup.snapshot(current: initial) == nil && lookup.requiresChoice, "retired candidate tile cannot select a newer result generation")
        lookup.select("core-b", receipt: lookup.choiceReceipt(current: initial), current: initial)
        check(lookup.snapshot(current: initial)?.lead.coreLeadID == "core-b", "current candidate receipt still selects")
        for (error, expected) in [(MyWorkCoreError.noTelecallerAccess("Synthetic denied"), KeypadLookupFailure.forbidden),
                                  // MMS maps HTTP 403 to .noTelecallerAccess (MyWorkCoreError.from); no Airix 403 text.
                                  (.core(message: "forbidden", rawMessage: "forbidden"), .forbidden),
                                  (.transient("Synthetic offline"), .unavailable)] {
            lookup.clear()
            let id = await transport.sent.count
            let job = Task { await lookup.search(context: initial, allowed: true, purposeful: false, now: 1, current: { current }, fetch: fetch) }
            await waitForRequests(id + 1); await transport.reject(id, error); await job.value
            check(lookup.status == .failed(expected) && lookup.selected == nil, "failure never becomes no-match/selected identity")
            check(lookup.edited(context: initial, allowed: true, purposeful: false) == nil && lookup.status == .failed(expected), "unchanged failed canonical input never starts an automatic retry loop")
            check(await transport.sent.count == id + 1, "failure presentation issues no extra HTTP")
        }
        print("KeypadLeadLookupTests: \(checks) checks passed; synthetic transport only")
    }
}
