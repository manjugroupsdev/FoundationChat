import SwiftUI

/// MMS-328: the My Work Filters sheet (Android MyWorkFiltersSheet; Airix eb1ecc5). Date chips
/// (Today / Yesterday / Last 7 days / Custom with two IST date pickers),
/// order chips and lead status; Telecaller only when core says canViewTeam.
/// The MMS web has no organization-type or saved-outcome filter, so both stay
/// hidden (MyWorkOptions.shows*Filter). Changes apply only on Apply; Clear all
/// keeps the stage and work type.
struct MyWorkFiltersSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var draft: WorkFilters
    @State private var picker: FilterPicker?
    private let showsTelecaller: Bool
    private let fallbackStaff: [MyWorkStaffOption]
    private let catalog: MyWorkFilterCatalog
    private let onApply: (WorkFilters) -> Void

    private enum FilterPicker: String, Identifiable {
        case leadStatus, outcome, telecaller, orgType
        var id: String { rawValue }
    }

    init(
        initial: WorkFilters,
        showsTelecaller: Bool = false,
        fallbackStaff: [MyWorkStaffOption] = [],
        catalog: MyWorkFilterCatalog,
        onApply: @escaping (WorkFilters) -> Void
    ) {
        _draft = State(initialValue: initial)
        self.showsTelecaller = showsTelecaller
        self.fallbackStaff = fallbackStaff
        self.catalog = catalog
        self.onApply = onApply
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    // eb1ecc5: the directory's own canViewTeam decides once it is known.
                    if catalog.canViewTeam ?? showsTelecaller {
                        section("Telecaller") {
                            MyWorkSelectField(value: MyWorkStaffDirectory.label(draft)) { picker = .telecaller }
                            if catalog.loadingStaff && catalog.staff == nil {
                                Text("Loading telecallers…")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Color.appSecondaryText)
                            }
                        }
                    }
                    section("Date") {
                        MyWorkFlowLayout(spacing: 8) {
                            ForEach(WorkDatePreset.allCases, id: \.self) { preset in
                                MyWorkChoicePill(title: preset.label, isActive: draft.datePreset == preset) {
                                    pickPreset(preset)
                                }
                            }
                        }
                        if draft.datePreset == .custom {
                            customRange
                        }
                    }
                    section("Order") {
                        MyWorkFlowLayout(spacing: 8) {
                            ForEach(WorkSort.allCases, id: \.self) { sort in
                                MyWorkChoicePill(title: sort.label, isActive: draft.sort == sort) {
                                    draft.sort = sort
                                }
                            }
                        }
                    }
                    if MyWorkOptions.showsOrgTypeFilter {
                        section("Organization type") {
                            MyWorkSelectField(value: MyWorkOrgTypes.label(draft.orgType)) { picker = .orgType }
                        }
                    }
                    section("Lead status") {
                        MyWorkSelectField(value: label(MyWorkOptions.leadStatuses, draft.leadStatus)) { picker = .leadStatus }
                    }
                    if MyWorkOptions.showsOutcomeFilter && draft.stage == .completed {
                        section("Outcome saved") {
                            MyWorkSelectField(value: label(MyWorkOptions.outcomes, draft.outcome)) { picker = .outcome }
                        }
                    }
                }
                .padding(16)
            }
            .background(Color.appScreenBackground.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 12) {
                    Button("Clear all") {
                        draft = MyWorkActiveFilters.clearedAll(draft)
                    }
                    .buttonStyle(.mconnect(.secondary))
                    Button("Apply") {
                        onApply(normalized(draft))
                        dismiss()
                    }
                    .buttonStyle(.mconnect(.cta))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Color.appElevatedSurface)
            }
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task {
            // Loaded lazily, once per My Work screen (retried if a read failed).
            await catalog.loadStaff(fallback: fallbackStaff)
        }
        .sheet(item: $picker) { which in
            switch which {
            case .leadStatus, .outcome:
                optionPicker(which)
            case .telecaller:
                telecallerPicker
            case .orgType:
                orgTypePicker
            }
        }
    }

    // MARK: - Pickers

    private func optionPicker(_ which: FilterPicker) -> some View {
        let options = which == .leadStatus ? MyWorkOptions.leadStatuses : MyWorkOptions.outcomes
        return NativeSearchableSelectionSheet(
            title: which == .leadStatus ? "Lead status" : "Outcome saved",
            items: options,
            selectedId: which == .leadStatus ? draft.leadStatus : draft.outcome,
            searchText: \.label
        ) { option, selected in
            pickerRow(option.label, subtitle: nil, selected: selected)
        } onSelect: { option in
            if which == .leadStatus { draft.leadStatus = option.value } else { draft.outcome = option.value }
        }
    }

    private var telecallerPicker: some View {
        NativeSearchableSelectionSheet(
            title: "Telecaller",
            prompt: "Search name or employee ID",
            items: MyWorkStaffDirectory.pickerOptions(catalog.staff ?? fallbackStaff, filters: draft),
            selectedId: MyWorkFormat.staffFilter(draft) ?? MyWorkStaffDirectory.allTelecallersId,
            searchText: { [$0.name, $0.employeeId ?? "", $0.designation ?? ""].joined(separator: " ") }
        ) { option, selected in
            pickerRow(option.name, subtitle: option.subtitle, selected: selected)
        } onSelect: { option in
            draft = MyWorkStaffDirectory.picking(option, in: draft)
        }
    }

    private var orgTypePicker: some View {
        NativeSearchableSelectionSheet(
            title: "Organization type",
            items: MyWorkOrgTypes.options,
            selectedId: MyWorkFormat.orgTypeFilter(draft.orgType) ?? MyWorkOrgTypes.all,
            searchText: \.label
        ) { option, selected in
            pickerRow(option.label, subtitle: nil, selected: selected)
        } onSelect: { option in
            draft.orgType = option.value
            draft.orgTypeLabel = option.label
        }
    }

    private func pickerRow(_ title: String, subtitle: String?, selected: Bool) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 15))
                    .foregroundStyle(Color.appPrimaryText)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.appSecondaryText)
                        .lineLimit(2)
                }
            }
            Spacer()
            if selected {
                Image(systemName: "checkmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(MyWorkPalette.brand)
            }
        }
    }

    // MARK: - Pieces

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            MyWorkSectionTitle(title: title)
            content()
        }
    }

    private var customRange: some View {
        HStack(spacing: 12) {
            dayPicker("From", key: draft.customStart) { draft.customStart = $0 }
            dayPicker("To", key: draft.customEnd ?? draft.customStart) { draft.customEnd = $0 }
        }
        .padding(.top, 4)
    }

    /// A compact IST date picker for one day key, up to today.
    private func dayPicker(_ title: String, key: String?, onPick: @escaping (String) -> Void) -> some View {
        let selection = Binding<Date>(
            get: { MyWorkFormat.dayDate(key) ?? Date() },
            set: { onPick(MyWorkFormat.dayKey(of: $0)) }
        )
        return VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.appSecondaryText)
            DatePicker(title, selection: selection, in: ...Date(), displayedComponents: .date)
                .labelsHidden()
                .datePickerStyle(.compact)
                .environment(\.timeZone, MyWorkFormat.ist)
                .accessibilityValue(key.map(MyWorkFormat.prettyDay) ?? "")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Logic

    private func label(_ options: [WorkOption], _ value: String) -> String {
        options.first { $0.value == value }?.label ?? value
    }

    private func pickPreset(_ preset: WorkDatePreset) {
        if preset == .custom && draft.customStart == nil {
            let today = MyWorkFormat.dayKey(MyWorkFormat.nowMillis())
            draft.customStart = today
            draft.customEnd = today
        }
        draft.datePreset = preset
    }

    private func normalized(_ f: WorkFilters) -> WorkFilters {
        var result = f
        // Never keep a value core would refuse; a stale pick = All. MMS has
        // no org-type / saved-outcome filter, so both always go back to All.
        result.orgType = MyWorkOptions.showsOrgTypeFilter ? (MyWorkFormat.orgTypeFilter(f.orgType) ?? MyWorkOrgTypes.all) : MyWorkOrgTypes.all
        if result.orgType == MyWorkOrgTypes.all { result.orgTypeLabel = nil }
        if !MyWorkOptions.showsOutcomeFilter { result.outcome = "all" }
        if MyWorkFormat.staffFilter(f) == nil {
            result.staffId = nil
            result.staffName = nil
        }
        guard f.datePreset == .custom else {
            result.customStart = nil
            result.customEnd = nil
            return result
        }
        let range = MyWorkFormat.dayRange(f, nowMs: MyWorkFormat.nowMillis())
        result.customStart = range.start
        result.customEnd = range.end
        return result
    }
}
