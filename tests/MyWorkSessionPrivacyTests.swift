import Foundation

// MMS-328: ported from Aivida Airix eb1ecc5 tests and adapted to the MMS layers.

private actor SessionWorkSource: MyWorkSource {
    struct Call: Sendable { let id: Int; let kind: String; let session: MyWorkSessionIdentity? }
    private(set) var calls: [Call] = []
    private var pending: [Int: CheckedContinuation<MyWorkJSON, Error>] = [:]
    private func request(_ kind: String, _ session: MyWorkSessionIdentity?) async throws -> MyWorkJSON {
        let id = calls.count
        calls.append(Call(id: id, kind: kind, session: session))
        // Deliberately ignores cancellation: the Store must reject stale replies itself.
        return try await withCheckedThrowingContinuation { pending[id] = $0 }
    }
    func mission(_ request: MissionRequest) async throws -> MyWorkJSON { preconditionFailure("Store must use captured session overload") }
    func search(_ request: MissionSearchRequest) async throws -> MyWorkJSON { preconditionFailure("Store must use captured session overload") }
    func timeline(_ request: LeadTimelineRequest) async throws -> MyWorkJSON { .null }
    func mission(_ request: MissionRequest, session: MyWorkSessionIdentity?) async throws -> MyWorkJSON { try await self.request("mission", session) }
    func search(_ request: MissionSearchRequest, session: MyWorkSessionIdentity?) async throws -> MyWorkJSON { try await self.request("search", session) }
    func dayStats(_ request: DayStatsRequest, session: MyWorkSessionIdentity?) async throws -> MyWorkJSON { try await self.request("day", session) }
    func resolve(token: String, kind: String, value: MyWorkJSON) {
        for call in calls where call.session?.token == token && call.kind == kind {
            pending.removeValue(forKey: call.id)?.resume(returning: value)
        }
    }
    func fail(token: String, kind: String, forbidden: Bool = false) {
        for call in calls where call.session?.token == token && call.kind == kind {
            let error: MyWorkCoreError = forbidden ? .noTelecallerAccess("Denied") : .transient("old failure")
            pending.removeValue(forKey: call.id)?.resume(throwing: error)
        }
    }
    func clear() {
        let values = Array(pending.values); pending.removeAll()
        for value in values { value.resume(returning: .null) }
    }
}

private actor SessionWorkSleep {
    private(set) var waits: [Int64] = []
    private var held: [CheckedContinuation<Void, Never>] = []
    func sleep(_ ms: Int64) async {
        waits.append(ms)
        if ms == MyWorkStore.searchDebounceMs { await Task.yield(); return }
        await withCheckedContinuation { held.append($0) }
    }
    func release() { let values = held; held.removeAll(); for value in values { value.resume() } }
}

@MainActor private final class WorkSessionBox {
    var current: MyWorkSessionIdentity?
    var cache: [String: MyWorkJSON] = [:]
    var reads: [String] = []
    var writes: [(String, MyWorkJSON)] = []
}

@main struct MyWorkSessionPrivacyTests {
    @MainActor static func main() async {
        var checks = 0
        func check(_ condition: Bool, _ message: String) { precondition(condition, message); checks += 1 }
        func settle() async { for _ in 0..<40 { await Task.yield() } }
        func until(_ condition: () async -> Bool) async {
            for _ in 0..<2_000 { if await condition() { return }; await Task.yield() }
            preconditionFailure("fixture did not reach expected request boundary")
        }
        func json(_ value: String) -> MyWorkJSON { MyWorkJSON.parse(value)! }
        func page(_ id: String) -> MyWorkJSON {
            json("{\"items\":[{\"id\":\"\(id)\",\"kind\":\"followup\"}],\"page\":1,\"totalPages\":1}")
        }
        func search(_ id: String) -> MyWorkJSON { json("[{\"id\":\"\(id)\",\"kind\":\"followup\"}]") }
        func day(_ count: Int) -> MyWorkJSON { json("{\"calls\":{\"total\":\(count)}}") }
        let a = MyWorkSessionIdentity.create(token: "token-a", staffID: "staff-a", authority: "https://AIRIX.example")!
        let b = MyWorkSessionIdentity.create(token: "token-b", staffID: "staff-b", authority: "https://airix.example:443")!
        let renewed = MyWorkSessionIdentity.create(token: "token-b2", staffID: "staff-b", authority: "https://airix.example")!
        let otherHost = MyWorkSessionIdentity.create(token: "token-b2", staffID: "staff-b", authority: "https://other.example")!
        check(b.owner == renewed.owner && b != renewed, "token renew retains durable owner only")
        check(b.owner != otherHost.owner, "origin is part of cache/state owner")
        check(MyWorkSessionIdentity.create(token: "t", staffID: nil, authority: "https://airix.example") == nil, "missing real staff ID cannot use me fallback")
        check(MyWorkSessionIdentity.create(token: "t", staffID: " ", authority: "https://airix.example") == nil, "blank staff denied")
        check(MyWorkSessionIdentity.create(token: "t", staffID: "staff", authority: "https://user@airix.example") == nil, "userinfo authority denied")
        check(MyWorkSessionIdentity.create(token: nil, staffID: "staff", authority: "https://airix.example") == nil, "missing primary token denied")

        let box = WorkSessionBox(); box.current = a
        let source = SessionWorkSource(), sleeper = SessionWorkSleep()
        let legacyKey = "mywork_staff-a_\(MyWorkStore.viewKey(WorkFilters()))"
        box.cache[legacyKey] = page("legacy-unknown")
        let cache = ScopedMyWorkCache(current: { box.current }, read: { key in
            box.reads.append(key); return box.cache[key]
        }, write: { key, value in box.writes.append((key, value)); box.cache[key] = value })
        let now: Int64 = 1_795_755_600_000
        let store = MyWorkStore(source: source, cache: cache, clock: { now }, sleep: { await sleeper.sleep($0) }, session: { box.current })
        check(store.bindSession(a) == .ownerChanged, "initial explicit owner bind")
        let beforeStart = await source.calls.count
        await settle()
        check(await source.calls.count == beforeStart, "bind itself starts no queue/day reads")
        store.start()
        await until { await source.calls.count == 2 }
        await source.resolve(token: a.token, kind: "mission", value: page("a-painted"))
        await source.resolve(token: a.token, kind: "day", value: day(99))
        await store.loadTask?.value; await store.dayTask?.value
        check(store.state.items.first?.id == "a-painted" && store.state.day?.calls == 99, "A actual Store paint control")
        check(box.reads.allSatisfy { $0.hasPrefix("mywork_v2_") } && box.cache[legacyKey] == page("legacy-unknown"), "legacy keys never read, migrated or deleted")
        let aKey = a.owner.cacheKey(MyWorkStore.viewKey(WorkFilters()))
        check(box.cache[aKey] == page("a-painted"), "A success caches under immutable A origin/staff")

        box.cache[a.owner.cacheKey(MyWorkStore.viewKey(WorkFilters(stage: .completed)))] = page("a-cached")
        store.setStage(.completed)
        await until { await source.calls.filter { $0.kind == "mission" }.count == 2 }
        let oldLoad = store.loadTask
        await source.fail(token: a.token, kind: "mission", forbidden: true)
        await oldLoad?.value
        check(store.state.fromCache && store.state.error != nil && store.state.noAccess && store.state.items.first?.id == "a-cached", "A cached rows/refusal are painted before reset")
        store.setSearch("same-query")
        await until { await source.calls.filter { $0.kind == "search" }.count == 1 }
        let oldSearch = store.searchTask
        store.refresh(userInitiated: true)
        await until {
            let calls = await source.calls
            return calls.filter { $0.kind == "day" }.count == 2 && calls.filter { $0.kind == "mission" }.count == 3
        }
        await until { await source.calls.filter { $0.kind == "search" }.count == 2 }
        let oldRefresh = store.loadTask, oldDay = store.dayTask, oldSearchRefresh = store.searchTask
        store.onCallEnded()
        let oldAfterCall = store.afterCallTask
        await until { await sleeper.waits.contains(5_000) }
        let countBeforeBind = await source.calls.count
        box.current = b
        check(store.bindSession(b) == .ownerChanged, "A to B actual owner reset")
        check(store.state == MyWorkUiState(nowMs: now), "owner reset clears rows/counts/search/day/card/errors/cache flags and filters")
        await settle()
        check(await source.calls.count == countBeforeBind, "reset does not start hidden queue/day/aftercall work")

        store.start()
        await until { await source.calls.filter { $0.session == b }.count == 2 }
        store.setStage(.completed)
        await until { await source.calls.filter { $0.session == b && $0.kind == "mission" }.count == 2 }
        store.setSearch("same-query")
        await until { await source.calls.filter { $0.session == b && $0.kind == "search" }.count == 1 }
        await source.resolve(token: b.token, kind: "mission", value: page("b-painted"))
        await source.resolve(token: b.token, kind: "day", value: day(7))
        await source.resolve(token: b.token, kind: "search", value: search("b-search"))
        await store.loadTask?.value; await store.dayTask?.value; await store.searchTask?.value
        let bState = store.state
        check(bState.items.first?.id == "b-painted" && bState.searchResults?.first?.id == "b-search" && bState.day?.calls == 7, "B same-filter/query control paints only B")
        await source.resolve(token: a.token, kind: "mission", value: page("late-a"))
        await source.fail(token: a.token, kind: "search")
        await source.resolve(token: a.token, kind: "day", value: day(999))
        await oldLoad?.value; await oldRefresh?.value; await oldSearch?.value; await oldSearchRefresh?.value; await oldDay?.value
        check(store.state == bState, "noncooperative A page/error/same-query search/day cannot repaint B")
        let bWrites = box.writes.filter { $0.0.hasPrefix(b.owner.cacheKey("")) }
        check(!bWrites.isEmpty && bWrites.allSatisfy { $0.1 == page("b-painted") }, "zero A payload writes under B owner key")
        let beforeOldWake = await source.calls.count
        await sleeper.release(); await oldAfterCall?.value; await settle()
        check(await source.calls.count == beforeOldWake, "A 5-second after-call wake starts zero requests under B")

        // Same-owner renewal keeps painted/scroll-driving state and filters, but old receipts are unusable.
        store.refresh(userInitiated: true)
        await until { await source.calls.filter { $0.session == b && $0.kind == "mission" }.count == 3 }
        await until { await source.calls.filter { $0.session == b && $0.kind == "search" }.count == 2 }
        await until { await source.calls.filter { $0.session == b && $0.kind == "day" }.count == 2 }
        let renewalLoad = store.loadTask, renewalSearch = store.searchTask, renewalDay = store.dayTask
        let retained = store.state
        box.current = renewed
        check(store.bindSession(renewed) == .renewed, "same real staff/origin token renewal")
        check(store.state.items == retained.items && store.state.counts == retained.counts && store.state.filters == retained.filters && store.state.day == retained.day && store.state.searchResults == retained.searchResults, "authorized rows/filter/scroll inputs survive renewal")
        let beforeRepeatedBind = await source.calls.count
        check(store.bindSession(renewed) == .unchanged, "same-owner modal dismissal bind is inert")
        store.start(); await settle()
        check(await source.calls.count == beforeRepeatedBind, "renewal/modal cycles never restart queue/day")
        store.refresh(userInitiated: true)
        await until { await source.calls.filter { $0.session == renewed }.count == 3 }
        await source.fail(token: b.token, kind: "mission")
        await source.resolve(token: b.token, kind: "search", value: search("old-renewal-search"))
        await source.resolve(token: b.token, kind: "day", value: day(888))
        await renewalLoad?.value; await renewalSearch?.value; await renewalDay?.value
        check(store.state.error == nil && store.state.items == retained.items, "old token error cannot overwrite newer loading/data")
        await source.resolve(token: renewed.token, kind: "mission", value: page("renewed-painted"))
        await source.resolve(token: renewed.token, kind: "search", value: search("renewed-search"))
        await source.resolve(token: renewed.token, kind: "day", value: day(8))
        await store.loadTask?.value; await store.searchTask?.value; await store.dayTask?.value
        check(store.state.items.first?.id == "renewed-painted" && store.state.searchResults?.first?.id == "renewed-search" && store.state.day?.calls == 8, "visible current-token refresh succeeds once")
        check(renewed.owner.cacheKey("view") == b.owner.cacheKey("view") && !b.owner.cacheKey("view").contains(b.token), "cache is durable owner-only and excludes token")
        check(cache.load("view", session: b) == nil, "old token cache receipt rejected after renewal")

        let beforeOrigin = await source.calls.count
        box.current = otherHost
        check(store.bindSession(otherHost) == .ownerChanged && store.state == MyWorkUiState(nowMs: now), "origin change clears painted data and filters")
        check(cache.load(MyWorkStore.viewKey(WorkFilters(stage: .completed)), session: otherHost) == nil, "different authority cannot replay old host cache")
        box.current = nil
        check(store.bindSession(nil) == .ownerChanged && store.bindSession(nil) == .unchanged, "logout clears once; repeated reset is inert")
        store.start(); store.refresh(); store.setSearch("same-query"); store.loadMore(); store.onCallEnded()
        await settle()
        check(await source.calls.count == beforeOrigin && store.state == MyWorkUiState(nowMs: now), "missing primary identity starts zero reads or cache paint")
        let writesBefore = box.writes.count
        cache.save("view", page("denied"), session: renewed)
        check(box.writes.count == writesBefore && cache.load("view", session: nil) == nil, "logout blocks captured cache write/read")
        let readsBefore = box.reads.count
        check(cache.load("view") == nil && box.reads.count == readsBefore, "unscoped production adapter never reads legacy/global data")
        check(box.cache[legacyKey] == page("legacy-unknown"), "legacy cache remains byte-logically untouched")
        await source.clear(); await sleeper.release()

        // Actual unanswered-call lookup/card plus a pending 5-second callback are also owner-bound.
        let cardBox = WorkSessionBox(); cardBox.current = a
        let cardSource = SessionWorkSource(), cardSleep = SessionWorkSleep()
        let cardStore = MyWorkStore(source: cardSource, clock: { now }, sleep: { await cardSleep.sleep($0) }, session: { cardBox.current })
        cardStore.start()
        await until { await cardSource.calls.count == 2 }
        await cardSource.resolve(token: a.token, kind: "mission", value: page("card-a"))
        await cardSource.resolve(token: a.token, kind: "day", value: day(2))
        await cardStore.loadTask?.value; await cardStore.dayTask?.value
        cardStore.onCallEnded(notConnectedLeadId: "lead-a", notConnectedPhone: "9000001234", startedAt: now - 10_000)
        let cardAfterCall = cardStore.afterCallTask
        await until { await cardSource.calls.contains { $0.kind == "search" } }
        let attempt = json("[{\"id\":\"attempt-a\",\"kind\":\"followup\",\"leadId\":\"lead-a\",\"phone\":\"9000001234\",\"lastAttemptAt\":\(now),\"lastAttemptResult\":\"busy\"}]")
        await cardSource.resolve(token: a.token, kind: "search", value: attempt)
        await until { cardStore.state.notConnected != nil }
        await until { await cardSleep.waits.contains(5_000) }
        check(cardStore.state.notConnected?.attemptResult == "busy", "A not-connected card fixture is genuinely populated")
        let cardRequests = await cardSource.calls.count
        cardBox.current = b; _ = cardStore.bindSession(b)
        check(cardStore.state.notConnected == nil && cardStore.state.day == nil && cardStore.state.items.isEmpty, "B clears A not-connected card and day/rows")
        await cardSleep.release(); await cardAfterCall?.value
        await cardSource.resolve(token: a.token, kind: "mission", value: page("late-card-a"))
        await settle()
        check(await cardSource.calls.count == cardRequests && cardStore.state.notConnected == nil, "late old card timer/mission cannot restore A under B")
        cardBox.current = a; _ = cardStore.bindSession(a)
        let beforeCardRestart = await cardSource.calls.count
        cardStore.start()
        await until { await cardSource.calls.count == beforeCardRestart + 2 }
        await cardSource.resolve(token: a.token, kind: "mission", value: page("card-a-again"))
        await cardSource.resolve(token: a.token, kind: "day", value: day(2))
        await cardStore.loadTask?.value; await cardStore.dayTask?.value
        cardStore.onCallEnded(notConnectedLeadId: "lead-a", notConnectedPhone: "9000001234", startedAt: now - 10_000)
        let lateLookup = cardStore.afterCallTask
        await until { await cardSource.calls.filter { $0.kind == "search" }.count == 2 }
        cardBox.current = b; _ = cardStore.bindSession(b)
        await cardSource.resolve(token: a.token, kind: "search", value: attempt)
        await lateLookup?.value
        check(cardStore.state.notConnected == nil && cardStore.state.items.isEmpty, "noncooperative late A not-connected lookup cannot publish a card under B")
        cardBox.current = nil; _ = cardStore.bindSession(nil); await cardSource.clear()
        print("MyWorkSessionPrivacyTests: \(checks) checks passed")
    }
}
