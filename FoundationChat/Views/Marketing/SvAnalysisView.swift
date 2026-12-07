import SwiftUI

/// Marketing > SV Analysis: one day's site visits by status, in total and per
/// AVP, and the SVs behind any count (web /marketing/site-visits/analysis,
/// adapted to a phone). Read-only; who sees what is decided by the server.
///
/// Requests: the counts are one summary call per day/project (plus the
/// project list once, in parallel). The SV list is read only when a count is
/// tapped. No polling or prefetching. The last summary per (staff, day,
/// project) stays in memory, so re-opening shows counts at once and refreshes
/// quietly; changing a filter cancels the read in flight.
struct SvAnalysisView: View {
    @Environment(AuthStore.self) private var authStore

    @State private var date = SvAnalysisRules.ymd(Date())
    /// nil = All projects.
    @State private var projectId: String?
    @State private var summary: SvAnalysisSummary?
    @State private var projects: [SvAnalysisProjectOption] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var fetchingKey: String?
    @State private var selection: SvAnalysisSelection?
    @State private var showingDayPicker = false

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    private var owner: String { authStore.currentSession?.user._id ?? "" }
    private var filterKey: String { SvAnalysisRules.cacheKey(owner: owner, date: date, projectId: projectId) }
    private var projectLabel: String { SvAnalysisRules.projectLabel(projectId: projectId, options: projects) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                filters
                if let errorMessage {
                    notice(errorMessage, systemImage: "exclamationmark.triangle.fill", ink: 0xB42318, tint: 0xFEF3F2)
                }
                if summary?.truncated == true {
                    notice("Counts may be partial", systemImage: "info.circle.fill", ink: 0xB54708, tint: 0xFFFAEB)
                }
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(SvAnalysisBucket.allCases) { bucket in
                        countCard(
                            title: bucket.label,
                            dot: bucket.dotColor,
                            count: summary?.counts[bucket],
                            opens: summary.map { SvAnalysisSelection(bucket: bucket, count: $0.counts[bucket]) }
                        )
                    }
                    countCard(
                        title: "Total SVs",
                        dot: Color.appPrimaryText,
                        count: summary?.total,
                        opens: summary.map { SvAnalysisSelection(bucket: nil, count: $0.total) }
                    )
                }
                avpSection
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .refreshable { await load(force: true) }
        .background(Color.appScreenBackground.ignoresSafeArea())
        .navigationTitle("SV Analysis")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.appElevatedSurface, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("SV Analysis")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Color.appPrimaryText)
            }
        }
        // Runs on open and on every day/project change; SwiftUI cancels the
        // previous read when the key changes.
        .task(id: filterKey) { await load(force: false) }
        .sheet(item: $selection) { selection in
            SvAnalysisListSheet(
                token: authStore.currentSession?.token ?? "",
                date: date,
                projectId: projectId,
                subtitle: "\(SvAnalysisRules.displayDate(date)) · \(projectLabel)",
                selection: selection
            )
            .appLibraryNativeSheet([.medium, .large])
        }
        .sheet(isPresented: $showingDayPicker) {
            SvAnalysisDayPickerSheet(day: $date)
                .appLibraryNativeSheet([.height(520), .large])
        }
    }

    // MARK: Filters

    private var filters: some View {
        HStack(spacing: 10) {
            Button { showingDayPicker = true } label: {
                filterLabel(systemImage: "calendar", text: SvAnalysisRules.displayDate(date))
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("Day, \(SvAnalysisRules.displayDate(date))")

            Menu {
                Picker("Project", selection: $projectId) {
                    Text(SvAnalysisRules.allProjectsLabel).tag(String?.none)
                    ForEach(projects) { project in
                        Text(project.name).tag(Optional(project.id))
                    }
                }
            } label: {
                filterLabel(systemImage: "building.2", text: projectLabel)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityLabel("Project, \(projectLabel)")

            if isLoading {
                ProgressView()
                    .controlSize(.small)
            }
        }
    }

    private func filterLabel(systemImage: String, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(hex: 0x0B61CA))
            Text(text)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.appPrimaryText)
                .lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "chevron.down")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.appSecondaryText)
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(Capsule().fill(Color.appSurface))
        .overlay(Capsule().stroke(Color.appSeparator.opacity(0.35)))
        .contentShape(Capsule())
    }

    private func notice(_ text: String, systemImage: String, ink: UInt, tint: UInt) -> some View {
        Label(text, systemImage: systemImage)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Color.adaptiveInk(ink))
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.adaptiveTint(tint)))
    }

    // MARK: Counts

    /// A status (or Total) card. Disabled while loading and at 0: an empty
    /// count has no list to read.
    private func countCard(title: String, dot: Color, count: Int?, opens: SvAnalysisSelection?) -> some View {
        Button {
            if let opens { selection = opens }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 6) {
                    Circle()
                        .fill(dot)
                        .frame(width: 8, height: 8)
                        .padding(.top, 4)
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.appSecondaryText)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 0)
                Text(count.map(String.init) ?? "–")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color.appPrimaryText)
            }
            .padding(14)
            // Tall enough for a two-line label, so the cards line up.
            .frame(maxWidth: .infinity, minHeight: 100, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.appSurface))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled((count ?? 0) == 0 || opens == nil)
        .accessibilityLabel("\(title), \(count.map(String.init) ?? "loading")")
    }

    @ViewBuilder
    private var avpSection: some View {
        if let summary {
            VStack(alignment: .leading, spacing: 10) {
                Text("AVP-wise")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Color.appPrimaryText)
                if summary.total == 0 {
                    Text("No SVs for this day")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.appSecondaryText)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.appSurface))
                } else {
                    Text("Tap a count to see those SVs.")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.appSecondaryText)
                    LazyVStack(spacing: 10) {
                        ForEach(summary.avps) { avp in
                            avpCard(avp)
                        }
                    }
                }
            }
            .padding(.top, 8)
        }
    }

    private func avpCard(_ avp: SvAnalysisAvp) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Text(avp.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(avp.avpStaffId == nil ? Color.appSecondaryText : Color.appPrimaryText)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button {
                    selection = SvAnalysisSelection(bucket: nil, avpKey: avp.avpKey, avpName: avp.name, count: avp.total)
                } label: {
                    Text("Total \(avp.total)")
                        .font(.system(size: 13, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color(hex: 0x0B61CA))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color.adaptiveTint(0xEAF4FF)))
                }
                .buttonStyle(.plain)
                .disabled(avp.total == 0)
                .accessibilityLabel("\(avp.name), all SVs: \(avp.total)")
            }
            let chips = SvAnalysisRules.chips(avp.counts)
            if !chips.isEmpty {
                MyWorkFlowLayout(spacing: 8) {
                    ForEach(chips) { chip in
                        Button {
                            selection = SvAnalysisSelection(
                                bucket: chip.bucket, avpKey: avp.avpKey, avpName: avp.name, count: chip.count
                            )
                        } label: {
                            SvAnalysisPill(bucket: chip.bucket, text: chip.title, verticalPadding: 7)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(avp.name), \(chip.bucket.label): \(chip.count)")
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.appSurface))
    }

    // MARK: Loading

    /// `force`: pull to refresh. Otherwise (open, filter change) a remembered
    /// summary for the key shows at once and is refreshed quietly.
    @MainActor
    private func load(force: Bool) async {
        guard let token = authStore.currentSession?.token, !token.isEmpty else {
            errorMessage = SvAnalysisFailure.sessionExpired.message
            return
        }
        let key = filterKey
        let requestDate = date
        let requestProject = projectId
        let requestOwner = owner
        if projects.isEmpty, let remembered = SvAnalysisMemory.projects(owner: requestOwner) {
            projects = remembered
        }
        if !force {
            summary = SvAnalysisMemory.summaries.value(for: key)
            errorMessage = nil
        } else if fetchingKey == key {
            // The same read is already running (opened a moment ago): use it.
            return
        }
        fetchingKey = key
        defer { if fetchingKey == key { fetchingKey = nil } }
        isLoading = summary == nil
        let needsProjects = projects.isEmpty

        // In parallel; the counts show as soon as they arrive.
        async let summaryResult = Self.fetchSummary(token: token, date: requestDate, projectId: requestProject)
        async let projectResult = Self.fetchProjects(token: token, needed: needsProjects)

        let result = await summaryResult
        if case .success(let fresh) = result {
            SvAnalysisMemory.summaries.store(fresh, for: key)
        }
        if !Task.isCancelled && key == filterKey {
            switch result {
            case .success(let fresh):
                summary = fresh
                errorMessage = nil
            case .failure(let error):
                if let message = SvAnalysisRules.message(for: error) { errorMessage = message }
            }
            isLoading = false
        }

        if let options = await projectResult, !options.isEmpty {
            SvAnalysisMemory.storeProjects(options, owner: requestOwner)
            if requestOwner == owner { projects = options }
        }
    }

    private static func fetchSummary(token: String, date: String, projectId: String?) async -> Result<SvAnalysisSummary, Error> {
        do {
            return .success(try await MarketingConvexAPIService.getSvAnalysisSummary(token: token, date: date, projectId: projectId))
        } catch {
            return .failure(error)
        }
    }

    /// The same project list the app's other pickers read; once per staff
    /// per app run. A failure leaves "All projects" and is retried next load.
    private static func fetchProjects(token: String, needed: Bool) async -> [SvAnalysisProjectOption]? {
        guard needed, let projects = try? await MarketingConvexAPIService.getMarketingProjects(token: token) else {
            return nil
        }
        return SvAnalysisRules.projectOptions(projects.map { (id: $0.id, name: $0.name) })
    }
}

/// In-memory only (this app run): summaries per (staff, day, project) and the
/// project list per staff.
@MainActor
private enum SvAnalysisMemory {
    static var summaries = SvAnalysisMemoryCache<SvAnalysisSummary>(capacity: SvAnalysisRules.summaryCacheCapacity)
    private static var projectList: (owner: String, options: [SvAnalysisProjectOption])?

    static func projects(owner: String) -> [SvAnalysisProjectOption]? {
        guard let projectList, projectList.owner == owner else { return nil }
        return projectList.options
    }

    static func storeProjects(_ options: [SvAnalysisProjectOption], owner: String) {
        projectList = (owner, options)
    }
}

// MARK: - Colours (web SV_ANALYSIS_BOXES)

private extension SvAnalysisBucket {
    var dotColor: Color {
        switch self {
        case .pending: return Color(hex: 0xF59E0B)
        case .scheduled: return Color(hex: 0x64748B)
        case .enroute: return Color(hex: 0x0EA5E9)
        case .onsite: return Color(hex: 0x14B8A6)
        case .counselling: return Color(hex: 0x8B5CF6)
        case .completed: return Color(hex: 0x059669)
        case .cancelled: return Color(hex: 0xEF4444)
        }
    }

    var pillBackground: Color {
        switch self {
        case .pending: return Color.adaptiveTint(0xFEF3C7)
        case .scheduled: return Color.adaptiveTint(0xF1F5F9)
        case .enroute: return Color.adaptiveTint(0xE0F2FE)
        case .onsite: return Color.adaptiveTint(0xCCFBF1)
        case .counselling: return Color.adaptiveTint(0xEDE9FE)
        case .completed: return Color.adaptiveTint(0xD1FAE5)
        case .cancelled: return Color.adaptiveTint(0xFEE2E2)
        }
    }

    var pillInk: Color {
        switch self {
        case .pending: return Color.adaptiveInk(0x92400E)
        case .scheduled: return Color.adaptiveInk(0x334155)
        case .enroute: return Color.adaptiveInk(0x075985)
        case .onsite: return Color.adaptiveInk(0x115E59)
        case .counselling: return Color.adaptiveInk(0x5B21B6)
        case .completed: return Color.adaptiveInk(0x065F46)
        case .cancelled: return Color.adaptiveInk(0x991B1B)
        }
    }
}

private struct SvAnalysisPill: View {
    let bucket: SvAnalysisBucket
    let text: String
    var verticalPadding: CGFloat = 4

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(bucket.pillInk)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, verticalPadding)
            .background(Capsule().fill(bucket.pillBackground))
    }
}

// MARK: - Day picker

private struct SvAnalysisDayPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var day: String

    var body: some View {
        NavigationStack {
            DatePicker(
                "Day",
                selection: Binding(
                    get: { SvAnalysisRules.pickerDate(day) ?? Date() },
                    set: { picked in
                        day = SvAnalysisRules.ymd(picked)
                        dismiss()
                    }
                ),
                displayedComponents: .date
            )
            .datePickerStyle(.graphical)
            .labelsHidden()
            .environment(\.timeZone, SvAnalysisRules.ist)
            .padding(.horizontal, 16)
            .frame(maxHeight: .infinity, alignment: .top)
            .navigationTitle("Choose day")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Today") {
                        day = SvAnalysisRules.ymd(Date())
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - SVs behind a count

/// Loads only when opened (limit 50, Load more +50 up to 200). Closing it
/// leaves the counts as they were.
private struct SvAnalysisListSheet: View {
    @Environment(\.dismiss) private var dismiss

    let token: String
    let date: String
    let projectId: String?
    let subtitle: String
    let selection: SvAnalysisSelection

    @State private var rows: [SvAnalysisRow] = []
    @State private var total: Int?
    @State private var hasMore = false
    @State private var limit = SvAnalysisRules.pageSize
    /// Bumped by "Try again" to read the same page once more.
    @State private var attempt = 0
    @State private var isLoading = false
    @State private var errorMessage: String?

    private struct LoadKey: Equatable {
        let limit: Int
        let attempt: Int
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                if rows.isEmpty {
                    emptyState
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(rows) { row in
                            SvAnalysisRowCard(row: row)
                        }
                        footer
                    }
                    .padding(16)
                }
            }
            .refreshable {
                guard !isLoading else { return }
                await load()
            }
        }
        .background(Color.appScreenBackground.ignoresSafeArea())
        .task(id: LoadKey(limit: limit, attempt: attempt)) { await load() }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(selection.title)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Color.appPrimaryText)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.appSecondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color.appPrimaryText)
                    .frame(width: 34, height: 34)
                    .background(Color.appFieldBackground, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 14)
    }

    @ViewBuilder
    private var emptyState: some View {
        VStack(spacing: 12) {
            if let errorMessage, !isLoading {
                Text(errorMessage)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.appSecondaryText)
                    .multilineTextAlignment(.center)
                Button("Try again") { attempt += 1 }
                    .font(.system(size: 14, weight: .semibold))
            } else if isLoading || total == nil {
                ProgressView("Loading SVs…")
            } else {
                Text("No site visits.")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.appSecondaryText)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 48)
        .padding(.horizontal, 24)
    }

    @ViewBuilder
    private var footer: some View {
        VStack(spacing: 8) {
            if let total {
                Text("Showing \(rows.count) of \(total)")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.appSecondaryText)
            }
            if let errorMessage, !isLoading {
                Text(errorMessage)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.adaptiveInk(0xB42318))
                    .multilineTextAlignment(.center)
                Button("Try again") { attempt += 1 }
                    .font(.system(size: 14, weight: .semibold))
            } else if SvAnalysisRules.canLoadMore(hasMore: hasMore, limit: limit) {
                Button {
                    if let next = SvAnalysisRules.nextLimit(after: limit) { limit = next }
                } label: {
                    HStack(spacing: 8) {
                        if isLoading { ProgressView().controlSize(.small) }
                        Text("Load more")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundStyle(Color(hex: 0x0B61CA))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.appSurface))
                }
                .buttonStyle(.plain)
                .disabled(isLoading)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
    }

    @MainActor
    private func load() async {
        guard !token.isEmpty else {
            errorMessage = SvAnalysisFailure.sessionExpired.message
            return
        }
        let requested = limit
        isLoading = true
        errorMessage = nil
        do {
            let page = try await MarketingConvexAPIService.getSvAnalysisList(
                token: token,
                date: date,
                projectId: projectId,
                bucket: selection.bucket,
                avpKey: selection.avpKey,
                limit: requested
            )
            guard !Task.isCancelled, requested == limit else { return }
            rows = page.rows
            total = page.total
            hasMore = page.hasMore
        } catch {
            guard !Task.isCancelled, requested == limit else { return }
            if let message = SvAnalysisRules.message(for: error) { errorMessage = message }
        }
        isLoading = false
    }
}

private struct SvAnalysisRowCard: View {
    let row: SvAnalysisRow

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                Text(SvAnalysisRules.clean(row.clientName) ?? "—")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.appPrimaryText)
                    .lineLimit(2)
                Spacer(minLength: 8)
                if let status = row.status {
                    SvAnalysisPill(bucket: status, text: status.shortLabel)
                }
            }
            if let line = SvAnalysisRules.phoneTimeLine(mobile: row.mobileNumber, time: row.scheduledTime) {
                Text(line)
                    .font(.system(size: 13))
                    .monospacedDigit()
                    .foregroundStyle(Color.appSecondaryText)
            }
            if let project = SvAnalysisRules.clean(row.projectName) {
                Text(project)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.appSecondaryText)
                    .lineLimit(2)
            }
            if let staff = SvAnalysisRules.staffLine(telecaller: row.telecallerName, avp: row.avpName, gm: row.gmName) {
                Text(staff)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.appSecondaryText)
                    .lineLimit(3)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.appSurface))
    }
}
