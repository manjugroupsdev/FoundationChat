import Foundation

// MMS-328 (ported from Airix eb1ecc5) AX-277: My Work telecaller + organization-type filters — request params
// (sent only when set, so the default body is unchanged), the active count,
// the selectionAdjusted reset, the fixed org-type list (= Android AX-276
// WORK_ORG_TYPES), chips, and the lazy telecaller catalogue. No network, no real data.
// Compiled with FoundationChat/Services/TelecallerCoreModels.swift,
// MyWorkModels.swift, MyWorkFormat.swift, MyWorkLeadTimeline.swift,
// MyWorkStore.swift, OutcomeLogic.swift, DayStats.swift and
// MyWorkFilterOptions.swift.

/// Scripted core: replies by request, records what was asked.
final class FilterSource: MyWorkSource, @unchecked Sendable {
    private let lock = NSLock()
    private var _missions: [MissionRequest] = []
    private var _searches: [MissionSearchRequest] = []
    private var _directoryReads = 0
    private var _organizationReads = 0
    var missionHandler: @Sendable (MissionRequest) async throws -> MyWorkJSON = { _ in .null }
    var searchHandler: @Sendable (MissionSearchRequest) async throws -> MyWorkJSON = { _ in .array([]) }
    var directoryHandler: @Sendable () async throws -> MyWorkJSON = { .null }
    var organizationHandler: @Sendable () async throws -> MyWorkJSON = { .null }
    var organizationReads: Int { lock.withLock { _organizationReads } }

    var missions: [MissionRequest] { lock.lock(); defer { lock.unlock() }; return _missions }
    var searches: [MissionSearchRequest] { lock.lock(); defer { lock.unlock() }; return _searches }
    var directoryReads: Int { lock.lock(); defer { lock.unlock() }; return _directoryReads }

    func mission(_ request: MissionRequest) async throws -> MyWorkJSON {
        lock.withLock { _missions.append(request) }
        return try await missionHandler(request)
    }

    func search(_ request: MissionSearchRequest) async throws -> MyWorkJSON {
        lock.withLock { _searches.append(request) }
        return try await searchHandler(request)
    }

    func timeline(_ request: LeadTimelineRequest) async throws -> MyWorkJSON { .null }

    func staffDirectory() async throws -> MyWorkJSON {
        lock.withLock { _directoryReads += 1 }
        return try await directoryHandler()
    }
}

struct Offline: Error {}

func json(_ text: String) -> MyWorkJSON { MyWorkJSON.parse(text)! }

func page(adjusted: Bool = false, canViewTeam: Bool = true, rows: Int = 2) -> MyWorkJSON {
    let items = (0..<rows).map { #"{"id":"work:\#($0)","kind":"followup","title":"Row \#($0)"}"# }.joined(separator: ",")
    return json(#"""
    {"items":[\#(items)],"page":1,"totalPages":1,"totalItems":\#(rows),"canViewTeam":\#(canViewTeam),
     "scope":"team","selectionAdjusted":\#(adjusted),"selectedStaffId":null}
    """#)
}

func keys(_ value: some Encodable) throws -> Set<String> {
    let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as! [String: Any]
    return Set(object.keys)
}

func settle() async {
    for _ in 0..<20 { await Task.yield() }
}

@main
struct MyWorkFiltersTests {
    @MainActor
    static func main() async throws {
        var count = 0
        func check(_ condition: Bool, _ message: String) {
            precondition(condition, message)
            count += 1
        }

        // 26 Nov 2026 10:07:30 IST.
        let now: Int64 = 1_795_667_850_000

        // MARK: Requests — omitted unless set; default body unchanged.
        do {
            let base: Set<String> = [
                "now", "startDayKey", "endDayKey", "page", "pageSize", "stage",
                "queueFilter", "leadStatus", "dateSort", "includeStaffOptions",
            ]
            let plain = MyWorkFormat.missionRequest(WorkFilters(), page: 1, nowMs: now)
            check(plain.selectedStaffId == nil && plain.organizationType == nil, "default: no staff / org")
            check(try keys(plain) == base, "default body has exactly the old keys")
            check(plain.includeStaffOptions == false && plain.dateSort == "round", "includeStaffOptions false, dateSort sent")

            var f = WorkFilters()
            f.staffId = "staff_1"
            f.staffName = "Asha"
            f.orgType = " YBE "
            let picked = MyWorkFormat.missionRequest(f, page: 2, nowMs: now)
            check(picked.selectedStaffId == "staff_1" && picked.organizationType == "ybe", "staff + org sent as codes")
            check(try keys(picked) == base.union(["selectedStaffId", "organizationType"]), "both keys added")

            f.staffId = "   "
            check(MyWorkFormat.missionRequest(f, page: 1, nowMs: now).selectedStaffId == nil, "blank staff omitted")
            // Baseline core accepts bounded custom codes; free-text labels and
            // malformed/injection-like codes remain invalid.
            for bad in ["all", "", "bogus", "Government", "Vendor / Supplier", "Diagnostic centre", "custom_", "custom_1", "custom_bad/clinic", "custom_bad?x=1", "custom_é", "custom_a" + String(repeating: "b", count: 63)] {
                check(MyWorkFormat.orgTypeFilter(bad) == nil, "invalid org type omitted: \(bad)")
                let invalid = WorkFilters(orgType: bad)
                check(MyWorkFormat.missionRequest(invalid, page: 1, nowMs: now).organizationType == nil, "invalid code omitted from mission wire")
                check(MyWorkFormat.searchRequest("test", nowMs: now, filters: invalid)?.organizationType == nil, "invalid code omitted from search wire")
            }
            for good in ["hospital", "diagnostic_center", "other", "ybe", "YBE", " Clinic ", "custom_eye_care", " CUSTOM_A0 ", "custom_a" + String(repeating: "b", count: 62)] {
                check(MyWorkFormat.orgTypeFilter(good) == good.trimmingCharacters(in: .whitespaces).lowercased(), "valid org type sent: \(good)")
                let valid = WorkFilters(orgType: good)
                let normalized = MyWorkFormat.orgTypeFilter(good)
                check(MyWorkFormat.missionRequest(valid, page: 1, nowMs: now).organizationType == normalized, "valid code on mission wire")
                check(MyWorkFormat.searchRequest("test", nowMs: now, filters: valid)?.organizationType == normalized, "valid code on search wire")
            }
            check(MyWorkOrgTypes.label("custom_eye_care") == "Eye care", "removed custom option has meaningful fallback label")
            check(MyWorkFormat.orgTypeFilter(nil) == nil, "nil org type omitted")

            // Search: old call shape unchanged; filters add the two params.
            let oldSearch = MyWorkFormat.searchRequest(" ab ", nowMs: now)
            check(oldSearch == MissionSearchRequest(now: now, query: "ab", limit: 50), "search without filters unchanged")
            check(MyWorkFormat.searchRequest("ab", nowMs: now, filters: WorkFilters()) == oldSearch, "default filters = old search")
            check(try keys(oldSearch!) == ["now", "query", "limit"], "search body keys unchanged")
            var s = WorkFilters()
            s.staffId = "staff_2"
            s.orgType = "individual_doctor"
            let filtered = MyWorkFormat.searchRequest("ab", nowMs: now, filters: s)!
            check(filtered.selectedStaffId == "staff_2" && filtered.organizationType == "individual_doctor", "search carries staff + org")
            check(MyWorkFormat.searchRequest("a", nowMs: now, filters: s) == nil, "search still needs 2 chars")
        }

        // MARK: Active count + view key.
        do {
            var f = WorkFilters()
            check(f.activeSheetFilters == 0, "defaults: 0")
            f.staffName = "Name only"
            check(f.activeSheetFilters == 0, "a name without an id is not a filter")
            f.staffId = "s1"
            check(f.activeSheetFilters == 1, "telecaller counts")
            f.orgType = "clinic"
            check(f.activeSheetFilters == 2, "org type counts")
            f.orgType = "not a code"
            check(f.activeSheetFilters == 1, "invalid org type doesn't count")
            check(MyWorkStore.viewKey(WorkFilters()) == "yet_to_call_all_today___round_all_all", "default view key unchanged")
            f.orgType = "other"
            check(MyWorkStore.viewKey(f) == "yet_to_call_all_today___round_all_all_staff-s1_org-other", "keyed by staff + org")
        }

        // MARK: selectionAdjusted reset (pure).
        do {
            var f = WorkFilters(orgType: "clinic")
            f.staffId = "out_of_scope"
            f.staffName = "Someone"
            var adjusted = MissionPage()
            adjusted.selectionAdjusted = true
            let reset = MyWorkFormat.adjustedFilters(f, page: adjusted)
            check(reset?.staffId == nil && reset?.staffName == nil, "adjusted → All telecallers")
            check(reset?.orgType == "clinic", "other filters kept")
            check(MyWorkFormat.adjustedFilters(f, page: MissionPage()) == nil, "not adjusted → unchanged")
            check(MyWorkFormat.adjustedFilters(WorkFilters(), page: adjusted) == nil, "no pick → nothing to reset")
            check(MyWorkFormat.selectionAdjustedNotice == "Showing your team's queue", "notice text")
        }

        // MARK: Parser — selectionAdjusted, staffOptions, directory.
        do {
            let p = MissionParser.page(json(#"""
            {"items":[],"canViewTeam":true,"selectionAdjusted":true,"selectedStaffId":"s9",
             "staffOptions":[{"staffId":"s1","name":"Asha","employeeId":1042,"designation":"Telecaller"},
                             {"name":"no id"},{"staffId":"s1","name":"dup"},{"staffId":"s2"},"junk"]}
            """#))!
            check(p.canViewTeam && p.selectionAdjusted && p.selectedStaffId == "s9", "flags read")
            check(p.staffOptions.map(\.staffId) == ["s1", "s2"], "no-id and duplicate rows dropped")
            check(p.staffOptions[0].employeeId == "1042" && p.staffOptions[0].subtitle == "1042 · Telecaller", "subtitle")
            check(p.staffOptions[1].name == "s2" && p.staffOptions[1].subtitle == nil, "name falls back to id")
            let plain = MissionParser.page(json(#"{"items":[],"selectionAdjusted":"true"}"#))!
            check(!plain.selectionAdjusted && plain.staffOptions.isEmpty, "strict bool, missing options = []")

            let dir = MyWorkStaffDirectory.parse(json(#"{"scope":"team","canViewTeam":true,"staffOptions":[{"staffId":"a","name":"A"}]}"#))
            check(dir == MyWorkStaffDirectory(scope: "team", canViewTeam: true, options: [MyWorkStaffOption(staffId: "a", name: "A")]), "directory")
            check(MyWorkStaffDirectory.parse(.null) == nil && MyWorkStaffDirectory.parse(json("[]")) == nil, "non-object → nil")
            var team = MissionPage()
            check(!MyWorkStaffDirectory.showsPicker(nil) && !MyWorkStaffDirectory.showsPicker(team), "picker hidden without canViewTeam")
            team.canViewTeam = true
            check(MyWorkStaffDirectory.showsPicker(team), "picker shown when canViewTeam")
        }

        // MARK: Telecaller picker rows.
        do {
            let staff = [MyWorkStaffOption(staffId: "a", name: "Asha"), MyWorkStaffOption(staffId: "b", name: "Bala")]
            let rows = MyWorkStaffDirectory.pickerOptions(staff, filters: WorkFilters())
            check(rows.map(\.staffId) == ["", "a", "b"] && rows[0].name == "All telecallers", "All first")
            var f = MyWorkStaffDirectory.picking(staff[1], in: WorkFilters())
            check(f.staffId == "b" && f.staffName == "Bala" && MyWorkStaffDirectory.label(f) == "Bala", "pick one")
            f.staffId = "gone"
            f.staffName = "Old pick"
            check(MyWorkStaffDirectory.pickerOptions(staff, filters: f).last == MyWorkStaffOption(staffId: "gone", name: "Old pick"), "stale pick stays listed")
            f = MyWorkStaffDirectory.picking(rows[0], in: f)
            check(f.staffId == nil && f.staffName == nil && MyWorkStaffDirectory.label(f) == "All telecallers", "All clears")
        }

        // MARK: Organization types — fixed list, same as Android WORK_ORG_TYPES.
        do {
            let options = MyWorkOrgTypes.options
            check(options.map(\.value) == [
                "all", "hospital", "clinic", "pharmacy", "lab", "diagnostic_center", "gym", "wellness_center",
                "nursing_home", "physiotherapy", "dental_clinic", "ayush", "individual_doctor", "corporate", "ybe", "other",
            ], "codes and order = Android")
            check(options.map(\.label) == [
                "All organization types", "Hospital", "Clinic", "Pharmacy / Medical store", "Lab", "Diagnostic centre",
                "Gym", "Wellness centre", "Nursing home", "Physiotherapy", "Dental clinic", "AYUSH", "Individual doctor",
                "Corporate", "YBE", "Others",
            ], "labels = Android (web CLIENT_TYPE_LABELS, Others)")
            check(Set(options.dropFirst().map(\.value)) == MyWorkFormat.organizationTypes, "every option but All is a core code")
            check(options.allSatisfy { $0.value == "all" || MyWorkFormat.orgTypeFilter($0.value) == $0.value }, "every value is sent as is")
            check(MyWorkOrgTypes.label("pharmacy") == "Pharmacy / Medical store", "label lookup")
            check(MyWorkOrgTypes.label("ybe") == "YBE" && MyWorkOrgTypes.label("other") == "Others", "YBE / Others")
            check(MyWorkOrgTypes.label("all") == "All organization types" && MyWorkOrgTypes.label("junk") == "All organization types", "all / invalid")
        }

        // MARK: Chips — one per active filter, same count as the badge.
        do {
            check(MyWorkActiveFilters.chips(WorkFilters(), nowMs: now).isEmpty, "no chips by default")
            var f = WorkFilters(stage: .completed, queue: .followup, datePreset: .yesterday, sort: .newest,
                                leadStatus: "hot", outcome: "trash", staffId: "s1", staffName: "Asha", orgType: "dental_clinic")
            let chips = MyWorkActiveFilters.chips(f, nowMs: now)
            check(chips.map(\.kind) == [.staff, .orgType, .date, .sort, .leadStatus, .outcome], "chip order")
            check(chips.map(\.text) == ["Asha", "Dental clinic", "Yesterday", "Newest call first", "Hot", "Trash"], "chip text")
            check(chips.count == f.activeSheetFilters, "chips match the badge")
            for kind in MyWorkFilterKind.allCases {
                let cleared = MyWorkActiveFilters.clearing(kind, in: f)
                check(cleared.activeSheetFilters == f.activeSheetFilters - 1, "clearing \(kind) removes one")
                check(cleared.stage == .completed && cleared.queue == .followup, "clearing keeps stage / work type")
            }
            f.stage = .toCall
            check(MyWorkActiveFilters.chips(f, nowMs: now).count == f.activeSheetFilters, "outcome chip only on Completed")
            let all = MyWorkActiveFilters.clearedAll(f)
            check(all == WorkFilters(stage: .toCall, queue: .followup), "Clear all = defaults, stage / work type kept")
            check(all.activeSheetFilters == 0, "Clear all → 0 active")
        }

        // MARK: Store — default flow unchanged; picks sent; adjusted reset.
        do {
            let source = FilterSource()
            source.missionHandler = { _ in page() }
            var notices: [String] = []
            let store = MyWorkStore(source: source, clock: { now }, sleep: { _ in await Task.yield() })
            store.notify = { notices.append($0) }
            store.start()
            await store.loadTask?.value
            check(source.missions.count == 1 && source.missions[0].selectedStaffId == nil && source.missions[0].organizationType == nil, "default read has no new params")
            check(source.directoryReads == 0, "the list never reads the directory")

            store.setSearch("ab")
            await store.searchTask?.value
            check(source.searches.count == 1 && source.searches[0] == MissionSearchRequest(now: now, query: "ab", limit: 50), "default search unchanged")

            // A date change doesn't rerun the search (it is across all dates).
            var dated = store.state.filters
            dated.datePreset = .yesterday
            store.setFilters(dated)
            await store.loadTask?.value
            await store.searchTask?.value
            check(source.searches.count == 1, "date change: no extra search")

            var picked = store.state.filters
            picked.staffId = "s1"
            picked.staffName = "Asha"
            picked.orgType = "clinic"
            store.setFilters(picked)
            await store.loadTask?.value
            await store.searchTask?.value
            check(source.missions.last?.selectedStaffId == "s1" && source.missions.last?.organizationType == "clinic", "list read carries the picks")
            check(source.searches.count == 2 && source.searches.last?.selectedStaffId == "s1" && source.searches.last?.organizationType == "clinic", "open search reruns with the picks")
            check(notices.isEmpty && store.state.filters.staffId == "s1", "in scope: kept")

            // Core ignored an out-of-scope id: back to All, one notice, no extra read.
            source.missionHandler = { _ in page(adjusted: true) }
            let before = source.missions.count
            store.refresh()
            await store.loadTask?.value
            await settle()
            check(store.state.filters.staffId == nil && store.state.filters.staffName == nil, "adjusted → All telecallers")
            check(store.state.filters.orgType == "clinic" && store.state.filters.datePreset == .yesterday, "other filters kept")
            check(notices == ["Showing your team's queue"], "one Floater notice")
            check(source.missions.count == before + 1, "no extra read (the reply is already the whole scope)")
            check(store.state.items.count == 2, "rows kept")
            source.missionHandler = { _ in page() }
            store.refresh()
            await store.loadTask?.value
            check(source.missions.last?.selectedStaffId == nil, "next read without the dropped pick")
            check(notices.count == 1, "no repeat notice")

            // Adjusted flag with no pick (e.g. a stale reply) does nothing.
            source.missionHandler = { _ in page(adjusted: true) }
            store.refresh()
            await store.loadTask?.value
            check(notices.count == 1, "nothing to reset → no notice")

            store.resetFilters()
            await store.loadTask?.value
            check(store.state.filters == WorkFilters(), "reset = defaults")
        }

        // MARK: Catalogue — lazy, fallback, retry.
        do {
            let source = FilterSource()
            source.directoryHandler = { throw Offline() }
            let fallback = [MyWorkStaffOption(staffId: "f", name: "From reply")]
            let catalog = MyWorkFilterCatalog(source: source)
            check(catalog.staff == nil && source.directoryReads == 0, "nothing loaded up front")
            await catalog.loadStaff(fallback: fallback)
            check(catalog.staff == fallback && !catalog.loadingStaff, "directory failed → reply's staffOptions")
            source.directoryHandler = { json(#"{"scope":"team","canViewTeam":true,"staffOptions":[{"staffId":"a","name":"Asha"}]}"#) }
            await catalog.loadStaff(fallback: fallback)
            check(catalog.staff?.map(\.staffId) == ["a"] && source.directoryReads == 2, "retried on the next open")
            await catalog.loadStaff(fallback: fallback)
            check(source.directoryReads == 3, "explicit reopen refreshes scope without polling")

            let empty = FilterSource()
            empty.directoryHandler = { json(#"{"scope":"own","canViewTeam":false,"staffOptions":[]}"#) }
            let own = MyWorkFilterCatalog(source: empty)
            await own.loadStaff(fallback: [])
            check(own.staff == [], "own scope: no telecallers to pick")
        }
        // MMS: the Airix Convex organization-type catalogue tests are not ported;
        // MMS hides the organization-type filter (MyWorkOptions.showsOrgTypeFilter).
        print("MyWorkFiltersTests: \(count) checks passed")
    }
}
