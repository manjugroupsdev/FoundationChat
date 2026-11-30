import Foundation
import Observation

// MMS-328: My Work state, ported from Airix eb1ecc5 (AX-236/AX-296 lead
// workspace) and the MMS Android port (ui/telecaller/mywork/MyWorkViewModel.kt).
// Mirrors the web page: one `getMyMission` read per page (30 rows) with
// counts on every reply, cache-first paint of page 1, a 30 s poll while
// visible (driven by the view), refresh after a call ends (0 / 5 / 15 s),
// search across all dates with a 300 ms debounce.
//
// Foundation + Observation only: the source, cache, clock and sleep are
// injected, so tests/MyWorkLogicTests.swift (MMS) drives it with fakes.

/// What the My Work screens need from core. Replies are the raw `data`
/// JSON; the stores parse it leniently (and the cache keeps it as is).
nonisolated protocol MyWorkSource: Sendable {
    func mission(_ request: MissionRequest) async throws -> MyWorkJSON
    func search(_ request: MissionSearchRequest) async throws -> MyWorkJSON
    func timeline(_ request: LeadTimelineRequest) async throws -> MyWorkJSON
    func timeline(_ request: LeadTimelineRequest, session: MyWorkSessionIdentity?) async throws -> MyWorkJSON
    func verification(_ request: LeadVerificationRequest, session: MyWorkSessionIdentity?) async throws -> MyWorkJSON
    /// AX-244: today's numbers (dashboard/overview, own scope).
    func dayStats(_ request: DayStatsRequest) async throws -> MyWorkJSON
    /// AX-277: the telecallers the viewer may pick
    /// (`mywork/getMyMissionStaffDirectory`, empty body).
    func staffDirectory() async throws -> MyWorkJSON
    func mission(_ request: MissionRequest, session: MyWorkSessionIdentity?) async throws -> MyWorkJSON
    func search(_ request: MissionSearchRequest, session: MyWorkSessionIdentity?) async throws -> MyWorkJSON
    func dayStats(_ request: DayStatsRequest, session: MyWorkSessionIdentity?) async throws -> MyWorkJSON
}

extension MyWorkSource {
    nonisolated func verification(_ request: LeadVerificationRequest, session: MyWorkSessionIdentity?) async throws -> MyWorkJSON { throw LeadWorkspaceError.unavailable }
    nonisolated func timeline(_ request: LeadTimelineRequest, session: MyWorkSessionIdentity?) async throws -> MyWorkJSON { try await timeline(request) }
    nonisolated func mission(_ request: MissionRequest, session: MyWorkSessionIdentity?) async throws -> MyWorkJSON { try await mission(request) }
    nonisolated func search(_ request: MissionSearchRequest, session: MyWorkSessionIdentity?) async throws -> MyWorkJSON { try await search(request) }
    nonisolated func dayStats(_ request: DayStatsRequest, session: MyWorkSessionIdentity?) async throws -> MyWorkJSON { try await dayStats(request) }
    /// Sources without a dashboard read (test fakes) report nothing.
    nonisolated func dayStats(_ request: DayStatsRequest) async throws -> MyWorkJSON { .null }
    nonisolated func staffDirectory() async throws -> MyWorkJSON { .null }
}

/// Last good page 1 per view, for an instant first paint (read on the main
/// actor before the live read, like Android's LocalCache).
@MainActor
protocol MyWorkCache {
    func load(_ viewKey: String) -> MyWorkJSON?
    func save(_ viewKey: String, _ page: MyWorkJSON)
    func load(_ viewKey: String, session: MyWorkSessionIdentity?) -> MyWorkJSON?
    func save(_ viewKey: String, _ page: MyWorkJSON, session: MyWorkSessionIdentity?)
}

extension MyWorkCache {
    func load(_ viewKey: String, session: MyWorkSessionIdentity?) -> MyWorkJSON? { load(viewKey) }
    func save(_ viewKey: String, _ page: MyWorkJSON, session: MyWorkSessionIdentity?) { save(viewKey, page) }
}

@MainActor
struct MyWorkNoCache: MyWorkCache {
    func load(_ viewKey: String) -> MyWorkJSON? { nil }
    func save(_ viewKey: String, _ page: MyWorkJSON) {}
}

nonisolated struct MyWorkUiState: Sendable, Equatable {
    var filters = WorkFilters()
    /// Counters of the latest page (tabs, work types, progress).
    var counts: MissionPage? = nil
    var items: [MissionItem] = []
    var loadedPages = 0
    var totalPages = 0
    /// First load with nothing on screen: show the skeleton.
    var loading = false
    var refreshing = false
    var loadingMore = false
    var error: String? = nil
    /// Core refused My Work for this staff member (no viewOwn).
    var noAccess = false
    /// The list on screen is the saved copy; the live read hasn't answered yet / failed.
    var fromCache = false
    var searchQuery = ""
    /// Non-nil while searching (≥ 2 chars): results replace the list, tabs hide.
    var searchResults: [MissionItem]? = nil
    var searching = false
    var nowMs: Int64 = 0
    /// AX-238: "Call not connected" card after an unanswered call from My Work.
    var notConnected: NotConnectedQuickResult? = nil
    /// AX-244: today's calls / follow-ups (dashboard/overview).
    var day: DayStats? = nil

    var hasMore: Bool { searchResults == nil && loadedPages >= 1 && loadedPages < totalPages }
    var isSearching: Bool { searchResults != nil || searching }
    var visibleItems: [MissionItem] { searchResults ?? items }

    /// Skeleton: first load with nothing to show, or a search's first answer pending.
    var showsSkeleton: Bool {
        (loading && items.isEmpty && !isSearching) || (searching && searchResults == nil)
    }

    /// A one-line notice above the list (saved copy / refresh failure).
    var notice: String? {
        if fromCache, let error { return "Showing saved work · \(error)" }
        if let error, !items.isEmpty { return error }
        return nil
    }
}

/// Every way an MMS telecaller-core call from My Work / the outcome sheet can
/// fail (Android telecaller/core/TelecallerCoreErrors.kt), typed so the
/// screens react without parsing strings. Built from TelecallerCoreService's
/// error by `MyWorkCore` (app file).
nonisolated enum MyWorkCoreError: Error, Equatable, Sendable, LocalizedError {
    /// No signed-in MMS session on the phone.
    case notSignedIn
    /// 403: signed in, but no Telecaller access (or an impersonated session).
    case noTelecallerAccess(String)
    /// 503: telecaller-core is switched off on the server.
    case notConfigured
    /// Core still said unauthorized after a fresh session exchange.
    case unauthorized
    /// Core answered an error envelope; `message` is the friendly text.
    case core(message: String, rawMessage: String)
    /// Network trouble, a non-200 reply or a body that could not be read.
    case transient(String)

    var errorDescription: String? {
        switch self {
        case .notSignedIn: return "Your session has expired. Please sign in again."
        case .noTelecallerAccess(let message): return message
        case .notConfigured: return "Telecaller is not available right now."
        case .unauthorized: return "Telecaller could not verify your sign-in. Please try again."
        case .core(let message, _): return message
        case .transient(let message): return message
        }
    }

    /// Android TelecallerCoreClient.map: HTTP status + core message → typed error.
    static func from(status: Int?, message: String?) -> MyWorkCoreError {
        let text = (message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if status == 403 { return .noTelecallerAccess(text.isEmpty ? "You do not have Telecaller access." : text) }
        if status == 503 { return .notConfigured }
        if status == 401 || text.caseInsensitiveCompare("unauthorized") == .orderedSame { return .unauthorized }
        if let status, (200..<300).contains(status), !text.isEmpty {
            return .core(message: friendlyCoreMessage(text), rawMessage: text)
        }
        if status == 429 { return .transient("Too many requests. Please wait a moment and try again.") }
        if text.isEmpty || text.hasPrefix("Insights is unavailable") {
            return .transient("Telecaller is unavailable right now. Please try again.")
        }
        return .transient(text)
    }

    /// web lib/telecaller-core/messages.ts (Android friendlyCoreMessage).
    static func friendlyCoreMessage(_ message: String) -> String {
        if message.range(of: #"^Work item is no longer active\b"#, options: .regularExpression) != nil {
            return "This customer's task was already closed by an outcome saved earlier, so this save was not applied. Refresh My Work to see what was saved."
        }
        return message
    }
}

/// Error text shared by both stores.
nonisolated enum MyWorkErrors {
    static func isForbidden(_ error: Error) -> Bool {
        switch error as? MyWorkCoreError {
        case .noTelecallerAccess?: return true
        case .core(_, let raw)?: return raw.hasPrefix("FORBIDDEN")
        default: return false
        }
    }

    static func message(_ error: Error) -> String {
        guard let core = error as? MyWorkCoreError else {
            return "Could not load My Work. Check your connection."
        }
        if case .core(let message, let raw) = core {
            return raw.hasPrefix("FORBIDDEN") ? "You don't have access to My Work." : message
        }
        return core.errorDescription ?? "Something went wrong"
    }

    static func leadMessage(_ error: Error) -> String {
        guard let core = error as? MyWorkCoreError else {
            return "Could not load this customer. Check your connection."
        }
        return core.errorDescription ?? "Something went wrong"
    }
}

@MainActor
@Observable
final class MyWorkStore {
    nonisolated static let pollMs: Int64 = 30_000
    nonisolated static let searchDebounceMs: Int64 = 300
    nonisolated static let afterCallRefreshMs: [Int64] = [0, 5_000, 15_000]

    private(set) var state: MyWorkUiState

    @ObservationIgnored private let source: any MyWorkSource
    @ObservationIgnored private let cache: any MyWorkCache
    @ObservationIgnored private let clock: @Sendable () -> Int64
    @ObservationIgnored private let sleep: @Sendable (Int64) async -> Void
    @ObservationIgnored private let sessionProvider: (() -> MyWorkSessionIdentity?)?
    @ObservationIgnored private var sessionRequired: Bool
    @ObservationIgnored private var bindingInitialized = false
    @ObservationIgnored private var sessionIdentity: MyWorkSessionIdentity?
    @ObservationIgnored private var sessionEpoch = 0
    @ObservationIgnored private var searchSeq = 0
    @ObservationIgnored private var daySeq = 0
    @ObservationIgnored private var afterCallSeq = 0
    private struct Receipt: Sendable {
        let session: MyWorkSessionIdentity?
        let epoch: Int
        let generation: Int
    }

    /// Bumped on every filter change so replies for an old view are dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private(set) var loadTask: Task<Void, Never>?
    @ObservationIgnored private var loadActive = false
    @ObservationIgnored private var loadSeq = 0
    @ObservationIgnored private(set) var searchTask: Task<Void, Never>?
    @ObservationIgnored private(set) var afterCallTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    /// The unanswered call the not-connected card is looked up for.
    @ObservationIgnored private var unanswered: UnansweredCall?
    @ObservationIgnored private var dayLoadedAt: Int64 = 0
    @ObservationIgnored private(set) var dayTask: Task<Void, Never>?
    /// AX-277: one-line notices (the view shows them in the Floater).
    @ObservationIgnored var notify: ((String) -> Void)?

    private struct UnansweredCall: Equatable {
        let leadId: String?
        let phone: String?
        let startedAt: Int64
        let endedAt: Int64
    }

    init(
        source: any MyWorkSource,
        cache: (any MyWorkCache)? = nil,
        clock: @escaping @Sendable () -> Int64 = { MyWorkFormat.nowMillis() },
        sleep: @escaping @Sendable (Int64) async -> Void = { ms in
            try? await Task.sleep(nanoseconds: UInt64(max(ms, 0)) * 1_000_000)
        },
        session: (() -> MyWorkSessionIdentity?)? = nil
    ) {
        self.source = source
        self.cache = cache ?? MyWorkNoCache()
        self.clock = clock
        self.sleep = sleep
        self.sessionProvider = session
        self.sessionRequired = session != nil
        state = MyWorkUiState(nowMs: clock())
    }

    /// No reads or engine work: the visible parent decides whether to start/refresh.
    @discardableResult func bindSession(_ identity: MyWorkSessionIdentity?) -> MyWorkSessionChange {
        sessionRequired = true
        if bindingInitialized && sessionIdentity == identity { return .unchanged }
        let sameOwner = bindingInitialized && identity != nil && sessionIdentity?.owner == identity?.owner
        generation += 1; sessionEpoch += 1 // Invalidate before cancellation (sources may ignore it).
        bindingInitialized = true; sessionIdentity = identity
        loadTask?.cancel(); searchTask?.cancel(); dayTask?.cancel(); afterCallTask?.cancel()
        loadTask = nil; searchTask = nil; dayTask = nil; afterCallTask = nil
        loadSeq += 1; searchSeq += 1; daySeq += 1; afterCallSeq += 1
        loadActive = false; dayLoadedAt = 0; unanswered = nil
        if sameOwner {
            state.loading = false; state.refreshing = false; state.loadingMore = false; state.searching = false
            if state.noAccess {
                let filters = state.filters
                state = MyWorkUiState(filters: filters, nowMs: clock())
                state.noAccess = true
            }
            return .renewed
        }
        started = false
        state = MyWorkUiState(nowMs: clock())
        return .ownerChanged
    }

    private func capture() -> Receipt? {
        if let sessionProvider { _ = bindSession(sessionProvider()) }
        guard !sessionRequired || sessionIdentity != nil else { return nil }
        return Receipt(session: sessionIdentity, epoch: sessionEpoch, generation: generation)
    }
    private func accepts(_ receipt: Receipt, view: Bool = true) -> Bool {
        guard receipt.epoch == sessionEpoch, receipt.session == sessionIdentity,
              !sessionRequired || receipt.session != nil,
              !view || receipt.generation == generation else { return false }
        return sessionProvider.map { $0() == receipt.session } ?? true
    }

    func start() {
        guard capture() != nil else { return }
        guard !started else { return }
        started = true
        reload(reset: true)
        maybeLoadDay(force: true)
    }

    /// web dashboard polls every 60 s; ride on the My Work refreshes.
    private func maybeLoadDay(force: Bool) {
        guard let receipt = capture() else { return }
        let now = clock()
        if !force && now - dayLoadedAt < DayStatsParser.pollMs { return }
        if dayTask != nil { return }
        dayLoadedAt = now
        let source = source
        let request = DayStatsRequest(dayKey: MyWorkFormat.dayKey(now))
        daySeq += 1
        let seq = daySeq
        dayTask = Task { [weak self] in
            guard let self, self.accepts(receipt, view: false), !Task.isCancelled else { return }
            let stats = DayStatsParser.parse(try? await source.dayStats(request, session: receipt.session))
            guard self.accepts(receipt, view: false), seq == self.daySeq, !Task.isCancelled else { return }
            self.dayTask = nil
            if let stats { self.state.day = stats }
        }
    }

    func setStage(_ stage: WorkStage) {
        updateFilters { $0.stage = stage }
    }

    func setQueue(_ queue: WorkQueue) {
        guard queue != state.filters.queue else { return }
        // The web jumps to the first stage that has work for the new type.
        let stage = state.counts.map { MyWorkFormat.firstNonEmptyStage(queue, page: $0, current: state.filters.stage) }
        updateFilters {
            $0.queue = queue
            if let stage { $0.stage = stage }
        }
    }

    func setFilters(_ filters: WorkFilters) {
        updateFilters { $0 = filters }
    }

    func resetFilters() {
        updateFilters { $0 = WorkFilters(stage: $0.stage, queue: $0.queue) }
    }

    private func updateFilters(_ change: (inout WorkFilters) -> Void) {
        guard capture() != nil else { return }
        var next = state.filters
        change(&next)
        guard next != state.filters else { return }
        let previous = state.filters
        state.filters = next
        reload(reset: true)
        // AX-277: search also takes the telecaller / org type; rerun an open
        // search when one of those changed (other filters don't touch it).
        if MyWorkFormat.staffFilter(previous) != MyWorkFormat.staffFilter(next)
            || MyWorkFormat.orgTypeFilter(previous.orgType) != MyWorkFormat.orgTypeFilter(next.orgType),
           state.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 {
            runSearch(state.searchQuery, debounce: false)
        }
    }

    /// AX-277: core ignored an out-of-scope telecaller and answered with the
    /// viewer's whole scope, so the rows on screen already match "All
    /// telecallers": drop the pick without another read and say so.
    private func applySelectionAdjusted(_ page: MissionPage, requested filters: WorkFilters) {
        guard state.filters == filters, let next = MyWorkFormat.adjustedFilters(filters, page: page) else { return }
        state.filters = next
        notify?(MyWorkFormat.selectionAdjustedNotice)
    }

    /// Pull to refresh, the poll and the after-call refresh. Keeps what's on screen.
    func refresh(userInitiated: Bool = false) {
        guard capture() != nil else { return }
        maybeLoadDay(force: userInitiated)
        if loadActive && !userInitiated { return }
        reload(reset: false, userInitiated: userInitiated)
        if state.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 {
            runSearch(state.searchQuery, debounce: false)
        }
    }

    /// Pull to refresh: waits until the reload answers.
    func refreshAndWait() async {
        refresh(userInitiated: true)
        await loadTask?.value
    }

    func loadMore() {
        guard let receipt = capture() else { return }
        let s = state
        guard s.hasMore, !s.loadingMore, !loadActive else { return }
        let gen = generation
        let nextPage = s.loadedPages + 1
        state.loadingMore = true
        let seq = beginLoad()
        loadTask = Task { [weak self] in
            guard let self else { return }
            defer { self.endLoad(seq) }
            let now = self.clock()
            do {
                guard self.accepts(receipt), seq == self.loadSeq, !Task.isCancelled else { return }
                let raw = try await self.source.mission(MyWorkFormat.missionRequest(s.filters, page: nextPage, nowMs: now), session: receipt.session)
                guard self.accepts(receipt), seq == self.loadSeq, gen == self.generation, !Task.isCancelled else { return }
                let page = MissionParser.page(raw) ?? MissionPage()
                let seen = Set(self.state.items.map(\.id))
                self.state.items += page.items.filter { !seen.contains($0.id) }
                self.state.loadedPages = nextPage
                self.state.totalPages = page.totalPages
                self.state.counts = page
                self.state.loadingMore = false
                self.state.nowMs = now
                self.applySelectionAdjusted(page, requested: s.filters)
            } catch {
                guard self.accepts(receipt), seq == self.loadSeq, gen == self.generation, !Task.isCancelled, !Self.isCancellation(error) else { return }
                self.state.loadingMore = false
                self.state.error = MyWorkErrors.message(error)
            }
        }
    }

    private func reload(reset: Bool, userInitiated: Bool = false) {
        guard capture() != nil else { return }
        let filters = state.filters
        loadTask?.cancel()
        if reset {
            generation += 1
            guard let receipt = capture() else { return }
            let cached = cache.load(Self.viewKey(filters), session: receipt.session).flatMap(MissionParser.page)
            guard accepts(receipt) else { return }
            state.items = cached?.items ?? []
            if let cached { state.counts = cached }
            state.loadedPages = cached != nil ? 1 : 0
            state.totalPages = cached?.totalPages ?? 0
            state.loading = cached == nil
            state.fromCache = cached != nil
            state.error = nil
            state.loadingMore = false
        } else {
            state.refreshing = userInitiated
        }
        let gen = generation
        guard let receipt = capture() else { return }
        let pages = reset ? 1 : max(state.loadedPages, 1)
        let seq = beginLoad()
        loadTask = Task { [weak self] in
            guard let self else { return }
            defer { self.endLoad(seq) }
            let now = self.clock()
            do {
                var collected: [MissionItem] = []
                var last: MissionPage?
                for p in 1...pages {
                    guard self.accepts(receipt), seq == self.loadSeq, !Task.isCancelled else { return }
                    let raw = try await self.source.mission(MyWorkFormat.missionRequest(filters, page: p, nowMs: now), session: receipt.session)
                    guard self.accepts(receipt), seq == self.loadSeq, gen == self.generation, !Task.isCancelled else { return }
                    if p == 1 { self.cache.save(Self.viewKey(filters), raw, session: receipt.session) }
                    let page = MissionParser.page(raw) ?? MissionPage()
                    let seen = Set(collected.map(\.id))
                    collected += page.items.filter { !seen.contains($0.id) }
                    last = page
                    if p >= page.totalPages { break }
                }
                guard self.accepts(receipt), seq == self.loadSeq, gen == self.generation, !Task.isCancelled else { return }
                let page = last ?? MissionPage()
                self.state.items = collected
                self.state.counts = page
                self.state.loadedPages = min(pages, max(page.totalPages, 1))
                self.state.totalPages = page.totalPages
                self.state.loading = false
                self.state.refreshing = false
                self.state.fromCache = false
                self.state.error = nil
                self.state.noAccess = false
                self.state.nowMs = now
                self.applySelectionAdjusted(page, requested: filters)
            } catch {
                guard self.accepts(receipt), seq == self.loadSeq, gen == self.generation, !Task.isCancelled, !Self.isCancellation(error) else { return }
                self.state.loading = false
                self.state.refreshing = false
                self.state.error = MyWorkErrors.message(error)
                self.state.noAccess = MyWorkErrors.isForbidden(error)
            }
        }
    }

    func setSearch(_ query: String) {
        guard capture() != nil else { return }
        guard query != state.searchQuery else { return }
        state.searchQuery = query
        if query.trimmingCharacters(in: .whitespacesAndNewlines).count < 2 {
            searchTask?.cancel()
            searchSeq += 1
            state.searchResults = nil
            state.searching = false
            return
        }
        runSearch(query, debounce: true)
    }

    private func runSearch(_ query: String, debounce: Bool) {
        guard let receipt = capture() else { return }
        searchTask?.cancel()
        searchSeq += 1
        let seq = searchSeq
        let filters = state.filters
        searchTask = Task { [weak self] in
            guard let self else { return }
            if debounce {
                await self.sleep(Self.searchDebounceMs)
                if Task.isCancelled { return }
            }
            guard self.accepts(receipt, view: false), seq == self.searchSeq, !Task.isCancelled else { return }
            self.state.searching = true
            let now = self.clock()
            guard let request = MyWorkFormat.searchRequest(query, nowMs: now, filters: filters) else {
                self.state.searching = false
                return
            }
            do {
                let raw = try await self.source.search(request, session: receipt.session)
                guard self.accepts(receipt, view: false), seq == self.searchSeq, self.state.searchQuery == query, !Task.isCancelled else { return }
                self.state.searchResults = MissionParser.items(raw)
                self.state.searching = false
                self.state.nowMs = now
            } catch {
                guard self.accepts(receipt, view: false), seq == self.searchSeq, self.state.searchQuery == query, !Task.isCancelled, !Self.isCancellation(error) else { return }
                self.state.searching = false
                self.state.searchResults = self.state.searchResults ?? []
                self.state.error = MyWorkErrors.message(error)
            }
        }
    }

    func clearError() {
        state.error = nil
    }

    /// web use-refresh-on-call-end: refetch at 0, 5 and 15 s after a call ends.
    /// For an outbound call from My Work that never connected, also look the
    /// customer up (searchMyMission by phone) for the not-connected card
    /// (AX-159/174; AX-238).
    func onCallEnded(notConnectedLeadId: String? = nil, notConnectedPhone: String? = nil, startedAt: Int64 = 0) {
        guard let receipt = capture() else { return }
        afterCallTask?.cancel()
        afterCallSeq += 1
        let seq = afterCallSeq
        if notConnectedLeadId != nil || notConnectedPhone != nil {
            unanswered = UnansweredCall(
                leadId: notConnectedLeadId, phone: notConnectedPhone, startedAt: startedAt, endedAt: clock()
            )
        } else {
            unanswered = nil
        }
        state.notConnected = nil
        afterCallTask = Task { [weak self] in
            var waited: Int64 = 0
            for at in Self.afterCallRefreshMs {
                guard let self, self.accepts(receipt, view: false), seq == self.afterCallSeq, !Task.isCancelled else { return }
                if at > waited { await self.sleep(at - waited) }
                waited = at
                guard self.accepts(receipt, view: false), seq == self.afterCallSeq, !Task.isCancelled else { return }
                self.refresh()
                await self.lookUpNotConnected(receipt, seq: seq)
            }
        }
    }

    private func lookUpNotConnected(_ receipt: Receipt, seq: Int) async {
        guard accepts(receipt, view: false), seq == afterCallSeq, !Task.isCancelled,
              let call = unanswered, state.notConnected == nil,
              let query = NotConnected.searchQuery(call.phone),
              let request = MyWorkFormat.searchRequest(query, nowMs: call.endedAt) else { return }
        guard let raw = try? await source.search(request, session: receipt.session),
              accepts(receipt, view: false), seq == afterCallSeq, !Task.isCancelled else { return }
        let rows = MissionParser.items(raw) + state.items
        guard let quick = NotConnected.quickResult(rows, leadId: call.leadId, phone: call.phone, startedAt: call.startedAt),
              unanswered == call else { return }
        state.notConnected = quick
    }

    /// The card's Done (and after a reschedule).
    func dismissNotConnected() {
        unanswered = nil
        state.notConnected = nil
    }

    private func beginLoad() -> Int {
        loadSeq += 1
        loadActive = true
        return loadSeq
    }

    private func endLoad(_ seq: Int) {
        if seq == loadSeq { loadActive = false }
    }

    nonisolated static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError
    }

    nonisolated static func viewKey(_ f: WorkFilters) -> String {
        let base = [f.stage.wire, f.queue.wire, f.datePreset.rawValue, f.customStart, f.customEnd, f.sort.wire, f.leadStatus, f.outcome]
            .map { $0 ?? "" }
            .joined(separator: "_")
        // AX-277: suffixes only when set, so the default view keeps its key
        // (and its saved page 1).
        var suffix = ""
        if let staff = MyWorkFormat.staffFilter(f) { suffix += "_staff-\(staff)" }
        if let org = MyWorkFormat.orgTypeFilter(f.orgType) { suffix += "_org-\(org)" }
        return base + suffix
    }
}

nonisolated struct MyWorkLeadUiState: Sendable, Equatable {
    var loading = true
    var refreshing = false
    var data: LeadTimelineData? = nil
    /// Core answered null: lead gone or outside the viewer's telecaller read access.
    var notFound = false
    var error: String? = nil
    var requiresReopen = false

    /// The line under the header (Android MyWorkLeadFragment.render).
    var errorText: String? {
        if notFound { return "This customer isn't available to you (moved, or outside your access)." }
        if let error, data != nil { return "Couldn't refresh · \(error)" }
        return error
    }
}

/// AX-236: the lead pane, polled every 15 s while visible like the web
/// (Android MyWorkLeadViewModel).
@MainActor
@Observable
final class MyWorkLeadStore {
    nonisolated static let pollMs: Int64 = 15_000
    /// Waits between the after-call reloads (0, 5, 15 s after the call).
    nonisolated static let afterCallWaitsMs: [Int64] = [0, 5_000, 10_000]

    private(set) var state = MyWorkLeadUiState()
    var section: LeadWorkspaceSection = .summary
    @ObservationIgnored lazy var verification = LeadVerificationStore(source: source, leadID: leadId, session: sessionProvider,
        allowed: { [weak self] in
            guard let self else { return false }
            return !self.retired && !self.state.notFound && (self.sessionProvider == nil || self.sessionProvider?() != nil)
        })
    func selectSection(_ next: LeadWorkspaceSection) {
        guard canUsePane() else { return }
        section = next
        if next == .verification { verification.activate() } else { verification.deactivate() }
    }
    func pauseSection() { verification.deactivate() }
    func refreshVisibleSection() async {
        await loadAndWait()
        guard canUsePane() else { return }
        if section == .verification {
            verification.refreshIfVisible()
            await verification.task?.value
        }
    }

    @ObservationIgnored private let source: any MyWorkSource
    @ObservationIgnored let leadId: String
    @ObservationIgnored private let sleep: @Sendable (Int64) async -> Void
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    @ObservationIgnored private var active = false
    @ObservationIgnored private var seq = 0
    @ObservationIgnored private(set) var afterCallTask: Task<Void, Never>?
    @ObservationIgnored private let sessionProvider: (() -> MyWorkSessionIdentity?)?
    @ObservationIgnored private var sessionIdentity: MyWorkSessionIdentity?
    @ObservationIgnored private var originalOwner: MyWorkSessionOwner?
    @ObservationIgnored private var retired = false

    init(
        source: any MyWorkSource,
        leadId: String,
        sleep: @escaping @Sendable (Int64) async -> Void = { ms in
            try? await Task.sleep(nanoseconds: UInt64(max(ms, 0)) * 1_000_000)
        },
        session: (() -> MyWorkSessionIdentity?)? = nil
    ) {
        self.source = source
        self.leadId = leadId
        self.sleep = sleep
        self.sessionProvider = session
    }

    /// Retire only this pane when its originating account changes. No call or primary-auth effects.
    func bindSession() {
        guard let sessionProvider else { return }
        let next = sessionProvider()
        guard next != sessionIdentity else { return }
        let sameOwner = next != nil && next?.owner == sessionIdentity?.owner
        if let originalOwner, next?.owner != originalOwner { retired = true }
        if originalOwner == nil { originalOwner = next?.owner }
        seq += 1
        task?.cancel(); task = nil
        afterCallTask?.cancel(); afterCallTask = nil
        active = false
        sessionIdentity = next
        if retired {
            state = MyWorkLeadUiState(loading: false, error: "Account changed. Open this customer again from My Work.", requiresReopen: true)
        } else if sameOwner {
            state.loading = false; state.refreshing = false; state.error = nil
        } else { state = MyWorkLeadUiState(loading: next != nil) }
        verification.sessionChanged()
    }
    func canUsePane() -> Bool {
        bindSession()
        return !retired && !state.notFound && (sessionProvider == nil || sessionIdentity != nil)
    }
    private func current(_ generation: Int, _ actor: MyWorkSessionIdentity?) -> Bool {
        !retired && generation == seq && (sessionProvider == nil || (actor != nil && sessionProvider?() == actor))
    }

    func load(userInitiated: Bool = false) {
        bindSession()
        guard !retired, sessionProvider == nil || sessionIdentity != nil else { return }
        if active && !userInitiated { return }
        task?.cancel()
        state.refreshing = userInitiated
        state.loading = state.data == nil
        seq += 1
        let current = seq
        let actor = sessionIdentity
        active = true
        let request = LeadTimelineRequest(leadId: leadId, includeCallDetails: true)
        task = Task { [weak self] in
            guard let self else { return }
            defer { if current == self.seq { self.active = false } }
            do {
                let data = LeadTimelineParser.parse(try await self.source.timeline(request, session: actor))
                guard self.current(current, actor), !Task.isCancelled else { self.bindSession(); return }
                self.state.loading = false
                self.state.refreshing = false
                self.state.notFound = data == nil
                self.state.data = data
                self.state.error = nil
                if data == nil { self.verification.sessionChanged() }
            } catch {
                guard self.current(current, actor), !MyWorkStore.isCancellation(error) else { self.bindSession(); return }
                self.state.loading = false
                self.state.refreshing = false
                self.state.error = MyWorkErrors.leadMessage(error)
                if MyWorkErrors.isForbidden(error) {
                    self.state.data = nil; self.state.notFound = true
                    self.verification.sessionChanged()
                }
            }
        }
    }

    func loadAndWait() async {
        load(userInitiated: true)
        await task?.value
    }

    /// web: reload at 0, 5 and 15 s after a call ends.
    func onCallEnded() {
        guard canUsePane() else { return }
        afterCallTask = Task { [weak self] in
            for wait in Self.afterCallWaitsMs {
                if wait > 0, let self { await self.sleep(wait) }
                guard let self, !Task.isCancelled else { return }
                self.load()
            }
        }
    }
}
