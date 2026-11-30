import Foundation
import Observation

// AX-277 (ported to MMS from Airix eb1ecc5): My Work telecaller + organization-type filters like the web
// (organization types stay hidden on MMS: MyWorkOptions.showsOrgTypeFilter).
// (features/telecaller/workspace/my-work-page.tsx, my-work-org-type-filter.ts).
//
// Server permissions are the source of truth: the telecaller list comes from
// core `mywork/getMyMissionStaffDirectory` (scoped from the JWT), the picker
// is only offered when the last My Work reply says `canViewTeam`, and the
// app never filters anyone's rows itself; it only sends `selectedStaffId` /
// `organizationType` (MyWorkFormat). Organization types are a fixed list of
// core's built-in codes. The request params themselves are built in
// MyWorkFormat.swift (compiled with MyWorkStore everywhere).
//
// Foundation + Observation only: tests/MyWorkFiltersTests.swift compiles it.

// MARK: - Organization type

nonisolated struct MyWorkOrgTypeOption: Sendable, Hashable, Identifiable {
    let value: String
    let label: String
    var id: String { value }
}

/// A FIXED list (Android AX-276 WORK_ORG_TYPES, same codes, labels and
/// order): core's built-in codes (telecaller-core internal/mywork/orgtype.go)
/// with the web labels (lib/client-types.ts CLIENT_TYPE_LABELS), "All"
/// (param omitted) first and "Others" (= `other`) last. Not the Other-topic
/// org-types route: that returns free-text labels core My Work refuses.
/// Company `custom_<slug>` types are a known gap (no mobile route serves
/// the `aivida.organizationTypes` setting).
nonisolated enum MyWorkOrgTypes {
    static let all = "all"
    static let other = "other"
    static let allLabel = "All organization types"
    static let otherLabel = "Others"

    static let options: [MyWorkOrgTypeOption] = [
        MyWorkOrgTypeOption(value: all, label: allLabel),
        MyWorkOrgTypeOption(value: "hospital", label: "Hospital"),
        MyWorkOrgTypeOption(value: "clinic", label: "Clinic"),
        MyWorkOrgTypeOption(value: "pharmacy", label: "Pharmacy / Medical store"),
        MyWorkOrgTypeOption(value: "lab", label: "Lab"),
        MyWorkOrgTypeOption(value: "diagnostic_center", label: "Diagnostic centre"),
        MyWorkOrgTypeOption(value: "gym", label: "Gym"),
        MyWorkOrgTypeOption(value: "wellness_center", label: "Wellness centre"),
        MyWorkOrgTypeOption(value: "nursing_home", label: "Nursing home"),
        MyWorkOrgTypeOption(value: "physiotherapy", label: "Physiotherapy"),
        MyWorkOrgTypeOption(value: "dental_clinic", label: "Dental clinic"),
        MyWorkOrgTypeOption(value: "ayush", label: "AYUSH"),
        MyWorkOrgTypeOption(value: "individual_doctor", label: "Individual doctor"),
        MyWorkOrgTypeOption(value: "corporate", label: "Corporate"),
        MyWorkOrgTypeOption(value: "ybe", label: "YBE"),
        MyWorkOrgTypeOption(value: other, label: otherLabel),
    ]

    /// Display label for a filter value ("all" / invalid → All).
    static func label(_ value: String?) -> String {
        guard let code = MyWorkFormat.orgTypeFilter(value) else { return allLabel }
        if let label = options.first(where: { $0.value == code })?.label { return label }
        let words = String(code.dropFirst("custom_".count)).replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}

// MARK: - Telecaller

nonisolated struct MyWorkStaffDirectory: Sendable, Equatable {
    var scope = "own"
    var canViewTeam = false
    var options: [MyWorkStaffOption] = []

    static let allTelecallersLabel = "All telecallers"
    /// The picker's "All telecallers" row id (= omit `selectedStaffId`).
    static let allTelecallersId = ""

    /// `getMyMissionStaffDirectory` data; nil when it is not an object.
    static func parse(_ json: MyWorkJSON?) -> MyWorkStaffDirectory? {
        guard let o = json?.object else { return nil }
        return MyWorkStaffDirectory(
            scope: MyWorkField.str(o, "scope") ?? "own",
            canViewTeam: MyWorkField.bool(o, "canViewTeam") ?? false,
            options: MissionParser.staffOptions(o["staffOptions"])
        )
    }

    /// The visibility rule: the picker only when core's last My Work reply
    /// says this viewer can see a team (web shows it on the same flag).
    static func showsPicker(_ counts: MissionPage?) -> Bool {
        counts?.canViewTeam == true
    }

    /// Picker rows: All telecallers, the directory, and the current pick
    /// when the directory doesn't list it (so the field never goes blank).
    static func pickerOptions(_ staff: [MyWorkStaffOption], filters: WorkFilters) -> [MyWorkStaffOption] {
        var rows = [MyWorkStaffOption(staffId: allTelecallersId, name: allTelecallersLabel)]
        rows += staff.filter { $0.staffId != allTelecallersId }
        if let id = MyWorkFormat.staffFilter(filters), !staff.contains(where: { $0.staffId == id }) {
            rows.append(MyWorkStaffOption(staffId: id, name: label(filters)))
        }
        return rows
    }

    /// Applies a picked row to the filters.
    static func picking(_ option: MyWorkStaffOption, in filters: WorkFilters) -> WorkFilters {
        var next = filters
        if option.staffId == allTelecallersId {
            next.staffId = nil
            next.staffName = nil
        } else {
            next.staffId = option.staffId
            next.staffName = option.name
        }
        return next
    }

    static func label(_ filters: WorkFilters) -> String {
        guard MyWorkFormat.staffFilter(filters) != nil else { return allTelecallersLabel }
        return MyWorkFormat.nonBlank(filters.staffName) ?? "Selected telecaller"
    }
}

// MARK: - Active filter chips

nonisolated enum MyWorkFilterKind: String, CaseIterable, Sendable, Hashable {
    case staff, orgType, date, sort, leadStatus, outcome
}

nonisolated struct MyWorkActiveFilter: Sendable, Hashable, Identifiable {
    let kind: MyWorkFilterKind
    let text: String
    var id: String { kind.rawValue }
}

nonisolated enum MyWorkActiveFilters {
    /// One chip per active sheet filter (same rules as
    /// WorkFilters.activeSheetFilters, so chips.count == the badge).
    static func chips(_ f: WorkFilters, nowMs: Int64) -> [MyWorkActiveFilter] {
        var chips: [MyWorkActiveFilter] = []
        if MyWorkFormat.staffFilter(f) != nil {
            chips.append(MyWorkActiveFilter(kind: .staff, text: MyWorkStaffDirectory.label(f)))
        }
        if MyWorkFormat.orgTypeFilter(f.orgType) != nil {
            chips.append(MyWorkActiveFilter(kind: .orgType, text: f.orgTypeLabel ?? MyWorkOrgTypes.label(f.orgType)))
        }
        if f.datePreset != .today {
            chips.append(MyWorkActiveFilter(kind: .date, text: MyWorkFormat.rangeLabel(f, nowMs: nowMs)))
        }
        if f.sort != .round {
            chips.append(MyWorkActiveFilter(kind: .sort, text: f.sort.label))
        }
        if f.leadStatus != "all" {
            chips.append(MyWorkActiveFilter(kind: .leadStatus, text: MyWorkFormat.leadStatusLabel(f.leadStatus)))
        }
        if f.stage == .completed && f.outcome != "all" {
            let label = MyWorkOptions.outcomes.first { $0.value == f.outcome }?.label ?? f.outcome
            chips.append(MyWorkActiveFilter(kind: .outcome, text: label))
        }
        return chips
    }

    /// The filters with one chip's filter back at its default.
    static func clearing(_ kind: MyWorkFilterKind, in f: WorkFilters) -> WorkFilters {
        var next = f
        switch kind {
        case .staff:
            next.staffId = nil
            next.staffName = nil
        case .orgType:
            next.orgType = MyWorkOrgTypes.all
            next.orgTypeLabel = nil
        case .date:
            next.datePreset = .today
            next.customStart = nil
            next.customEnd = nil
        case .sort:
            next.sort = .round
        case .leadStatus:
            next.leadStatus = "all"
        case .outcome:
            next.outcome = "all"
        }
        return next
    }

    /// Sheet "Clear all": the defaults, keeping only the stage tab and the
    /// work type (they have their own controls), like the old Reset.
    static func clearedAll(_ f: WorkFilters) -> WorkFilters {
        WorkFilters(stage: f.stage, queue: f.queue)
    }
}

// MARK: - Catalogue (loaded when the sheet opens)

/// The telecallers for the filters sheet, loaded lazily once per My Work
/// screen (only when the picker is shown). A failed read is retried the
/// next time the sheet opens; meanwhile the list falls back to the reply's
/// staffOptions.
@MainActor
@Observable
final class MyWorkFilterCatalog {
    /// nil until the directory (or a fallback) is known.
    private(set) var staff: [MyWorkStaffOption]? = nil
    private(set) var loadingStaff = false
    /// The directory's own answer (eb1ecc5): nil until it is known.
    private(set) var canViewTeam: Bool? = nil

    @ObservationIgnored private let source: any MyWorkSource
    @ObservationIgnored private var staffLoaded = false

    init(source: any MyWorkSource) {
        self.source = source
    }

    /// Only call when the picker is shown (canViewTeam).
    func loadStaff(fallback: [MyWorkStaffOption]) async {
        guard !loadingStaff else { return }
        canViewTeam = nil
        loadingStaff = true
        defer { loadingStaff = false }
        let raw = try? await source.staffDirectory()
        if let directory = MyWorkStaffDirectory.parse(raw) {
            canViewTeam = directory.canViewTeam
            staffLoaded = true
            staff = directory.canViewTeam && directory.options.isEmpty ? fallback : directory.options
            return
        }
        if staff?.isEmpty ?? true { staff = fallback }
    }
}
