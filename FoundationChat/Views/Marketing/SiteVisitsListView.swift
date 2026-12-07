import CoreLocation
import SwiftUI

/// Marketing > Site Visits list. Mirrors the Android `SiteVisitsListFragment`:
/// pulls scheduled visits across a ±30-day window from
/// `GET /api/sitevisits/my`, sorts newest scheduled date first, and opens the
/// Android-parity overview sheet before outcome capture.
struct SiteVisitsListView: View {
    @Environment(AuthStore.self) private var authStore

    @State private var visits: [ConvexSiteVisit] = []
    @State private var isLoading = false
    @State private var loadFailed = false
    @State private var errorMessage: String?
    @State private var hasLoadedOnce = false
    // Visits whose outcome was just saved on the SV page: their row shows a
    // skeleton until the reload lands, instead of the old status.
    @State private var refreshingVisitIds: Set<String> = []
    @State private var selectedVisit: ConvexSiteVisit?
    @State private var bdoNamesByVisitId: [String: String] = [:]
    /// Client name/phone recovered from the visit detail.
    ///
    /// The list endpoint resolves the client through lead -> CP.client ->
    /// CP.clientPlace only; it never reads the site visit's own clientId, so a
    /// visit a BDO created directly arrives with leadName and leadPhone both
    /// null and the card showed "-" while its detail sheet showed the client.
    /// The BDO hydration below already fetches each of those details, so this
    /// costs no extra requests.
    @State private var clientNamesByVisitId: [String: String] = [:]
    @State private var clientPhonesByVisitId: [String: String] = [:]
    @State private var searchText = ""
    @State private var selectedFilter: SiteVisitListFilter = .all
    @State private var listScope: SiteVisitListScope = .all
    @State private var activeOwnershipScope: SiteVisitListScope?
    @State private var directReportIDs: Set<String> = []
    @State private var didLoadOwnership = false
    @State private var showingAdvancedFilter = false
    @State private var showingCreateVisit = false
    @State private var nextCursor: String?
    @State private var hasMoreServerVisits = false
    @State private var serverTotal: Int?
    @State private var isLoadingMore = false
    @State private var loadGeneration = 0
    @State private var autoFillPages = 0
    @State private var filterOptions: HRConvexAPIService.SiteVisitFilterOptions?
    @State private var advancedFilter = AdvancedFilterState(
        fromDate: Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date(),
        toDate: Calendar.current.date(byAdding: .day, value: 30, to: Date()) ?? Date()
    )

    private var canCreateSiteVisit: Bool {
        authStore.hasPermission("marketing.siteVisits.create")
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()

    private var filteredVisits: [ConvexSiteVisit] {
        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return visits
            // A confirmed SV-cum-CP remains linked to its verification CP.
            // Classify by trip type; the link itself does not make it a CP row.
            .filter { ($0.tripType ?? "").lowercased() != "client_place" }
            .filter { matchesScope($0) }
            .filter { selectedFilter.matches($0) }
            .filter { matchesAdvancedFilter($0, state: advancedFilter) }
            .filter { visit in
                guard !needle.isEmpty else { return true }
                return [
                    visit.leadName,
                    visit.placeName,
                    visit.placeAddress,
                    visit.projectName,
                    visit.lmoName,
                    visit.bdoName
                ]
                .compactMap { $0 }
                .contains { $0.localizedStandardContains(needle) }
            }
    }

    var body: some View {
        VStack(spacing: 0) {
            filterPills
            content
        }
        .background(Color.appScreenBackground.ignoresSafeArea())
        .navigationTitle("Site Visits")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Search SV"
        )
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .toolbarBackground(Color.appElevatedSurface, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            if canCreateSiteVisit {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingCreateVisit = true } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 17, weight: .semibold))
                    }
                    .accessibilityLabel("Schedule site visit")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingAdvancedFilter = true
                } label: {
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.system(size: 18, weight: .semibold))
                }
                .accessibilityLabel("Filter site visits")
            }
        }
        .refreshable { await load() }
        .task {
            if !didLoadOwnership {
                didLoadOwnership = true
                Task { await loadOwnershipDirectory() }
            }
            if !hasLoadedOnce { await load() }
        }
        .task(id: searchText) {
            guard hasLoadedOnce else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await load()
        }
        .fullScreenCover(isPresented: $showingAdvancedFilter) {
            AdvancedListFilterView(
                title: "Filter Site Visits",
                categories: advancedFilterCategories,
                state: advancedFilter,
                resultCount: { state in visits.filter { matchesAdvancedFilter($0, state: state) }.count },
                onApply: { state in
                    advancedFilter = state
                    activeOwnershipScope = nil
                    listScope = .all
                    selectedFilter = SiteVisitListFilter(rawValue: state.selected("status").first ?? "") ?? .all
                    Task { await load() }
                }
            )
        }
        .sheet(isPresented: $showingCreateVisit) {
            CreateSiteVisitSheet {
                showingCreateVisit = false
                Task { await load() }
            }
            .appLibraryNativeSheet([.large])
        }
        .sheet(item: $selectedVisit) { visit in
            SiteVisitOverviewSheet(visit: visit) {
                Task { await load() }
            }
            .appLibraryNativeSheet([.fraction(0.78), .large])
        }
        // An outcome saved on the SV page closes it onto this list: show a
        // skeleton on that row until the reload it starts lands, instead of
        // the old status.
        .onReceive(NotificationCenter.default.publisher(for: SiteVisitRefreshSignal.outcomeSaved)) { note in
            guard hasLoadedOnce else { return }
            refreshingVisitIds.formUnion(SiteVisitRefreshSignal.visitIds(in: note))
            // Saved from this list's own SV page: its close already reloads
            // the list. Saved anywhere else: reload here, so a row never
            // stays a skeleton.
            if selectedVisit == nil {
                Task { await load() }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && visits.isEmpty {
            ScrollView {
                LazyVStack(spacing: 14) {
                    ForEach(0..<4, id: \.self) { _ in
                        SiteVisitSkeletonRow()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 32)
            }
        } else if loadFailed && visits.isEmpty {
            ContentUnavailableView {
                Label("Couldn't load visits", systemImage: "exclamationmark.triangle")
            } description: {
                Text(errorMessage ?? "Please try again.")
            } actions: {
                Button("Retry") { Task { await load() } }
                    .buttonStyle(.borderedProminent)
            }
        } else if filteredVisits.isEmpty {
            ContentUnavailableView {
                Label(emptyTitle, systemImage: searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "mappin.slash" : "magnifyingglass")
            } description: {
                Text(emptySubtitle)
            }
        } else {
            ScrollView {
                LazyVStack(spacing: 14) {
                    ForEach(filteredVisits) { visit in
                        Group {
                            if refreshingVisitIds.contains(visit.id) {
                                // Outcome just saved: reloading this row.
                                SiteVisitSkeletonRow()
                            } else {
                                Button {
                                    selectedVisit = visit
                                } label: {
                                    SiteVisitRow(
                                        // The visit's OWN assigned BDO, not the signed-in
                                        // viewer — the old session-user value made every row
                                        // read as the logged-in staffer. Em-dash when the
                                        // backend has no BDO on the row.
                                        visit: visit,
                                        resolvedBdoName: bdoNamesByVisitId[visit.id],
                                        resolvedClientName: clientNamesByVisitId[visit.id],
                                        resolvedClientPhone: clientPhonesByVisitId[visit.id]
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .onAppear {
                            if visit.id == filteredVisits.last?.id {
                                Task { await loadMore() }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 32)
            }
        }
    }

    private var filterPills: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                scopePill(.mine)
                if authStore.isAdmin || !directReportIDs.isEmpty {
                    scopePill(.direct)
                }
                ForEach(SiteVisitListFilter.allCases) { filter in
                    Button {
                        // load() sends the pill's status to the server, so a pill
                        // change must reload; otherwise the rows (and the paging
                        // cursor) stay those of the previous status.
                        let needsReload = selectedFilter.apiValue != filter.apiValue
                        activeOwnershipScope = nil
                        listScope = .all
                        selectedFilter = filter
                        advancedFilter.setSelected(filter == .all ? [] : [filter.rawValue], for: "status")
                        if needsReload { Task { await load() } }
                    } label: {
                        Text(filter.title)
                            .font(.system(size: 14, weight: activeOwnershipScope == nil && selectedFilter == filter ? .semibold : .medium))
                            .foregroundStyle(activeOwnershipScope == nil && selectedFilter == filter ? .white : .primary)
                            .padding(.horizontal, 18)
                            .frame(height: 38)
                            .background(
                                activeOwnershipScope == nil && selectedFilter == filter ? Color(hex: 0x0B61CA) : Color.appSurface,
                                in: Capsule()
                            )
                            .overlay(
                                Capsule()
                                    .stroke(activeOwnershipScope == nil && selectedFilter == filter ? Color.clear : Color.appSeparator, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
        .padding(.top, 16)
    }

    private var emptyTitle: String {
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "No Matches Found"
        }
        switch selectedFilter {
        case .all, .scheduled:
            return "No Site Visits Yet"
        case .fixed:
            return "No Fixed Visits"
        case .enroute:
            return "No Enroute Visits"
        case .onsite:
            return "No Onsite Visits"
        case .returningHome:
            return "No Returning Visits"
        case .completed:
            return "No Completed Visits"
        case .cancelled:
            return "No Cancelled Visits"
        case .postponed:
            return "No Postponed Visits"
        }
    }

    private var emptySubtitle: String {
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Try a different search term or switch filters to see other site visits."
        }
        return "Site visits scheduled for you will appear here once they're booked from the web."
    }

    private func coordinate(for visit: ConvexSiteVisit) -> CLLocationCoordinate2D? {
        guard let lat = visit.placeLat, let lng = visit.placeLng else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }

    @MainActor
    private func load() async {
        guard let session = authStore.currentSession else {
            loadFailed = true
            errorMessage = "Not signed in."
            return
        }
        let selectedFrom = advancedFilter.fromDate ?? Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
        let selectedTo = advancedFilter.toDate ?? Calendar.current.date(byAdding: .day, value: 30, to: Date()) ?? Date()
        let fromDateText = Self.dateFormatter.string(from: min(selectedFrom, selectedTo))
        let toDateText = Self.dateFormatter.string(from: max(selectedFrom, selectedTo))
        let key = cacheKey(fromDate: fromDateText, toDate: toDateText)
        loadGeneration += 1
        let generation = loadGeneration
        // Whatever this load returns (fresh rows, or the old ones on a
        // failure), the rows waiting on a saved outcome show again.
        defer { if generation == loadGeneration { refreshingVisitIds.removeAll() } }
        autoFillPages = 0
        serverTotal = nil
        if visits.isEmpty, let cached = LocalCache.get(key, as: [ConvexSiteVisit].self) {
            visits = cached
            loadFailed = false
            errorMessage = nil
            Task { await hydrateBdoNames(for: cached, token: session.token) }
        }

        isLoading = visits.isEmpty
        loadFailed = false
        errorMessage = nil
        defer { isLoading = false; hasLoadedOnce = true }

        do {
            Task {
                guard let loadedFilterOptions = try? await HRConvexAPIService.getSiteVisitFilterOptions(
                    token: session.token,
                    fromDate: fromDateText,
                    toDate: toDateText
                ), generation == loadGeneration else { return }
                filterOptions = loadedFilterOptions
            }
            let page = try await HRConvexAPIService.getMySiteVisitsPage(
                token: session.token,
                fromDate: fromDateText,
                toDate: toDateText,
                projectId: advancedFilter.selected("project").first,
                telecallerStaffId: advancedFilter.selected("lmo").first,
                assignedStaffId: advancedFilter.selected("fieldStaff").first,
                status: selectedFilter.apiValue,
                search: searchText.nilIfBlank,
                cursor: nil,
                pageSize: 200
            )
            guard generation == loadGeneration else { return }
            let normalized = normalize(page.visits)
            visits = normalized
            nextCursor = page.nextCursor
            serverTotal = page.total
            hasMoreServerVisits = hasUsableNextPage(
                hasMore: page.hasMore,
                currentCursor: nil,
                nextCursor: page.nextCursor,
                total: page.total
            )
            LocalCache.put(key, normalized)
            Task { await hydrateBdoNames(for: normalized, token: session.token) }
            if normalized.count < 20 && hasMoreServerVisits {
                Task { await loadMore() }
            }
        } catch {
            loadFailed = visits.isEmpty
            errorMessage = error.localizedDescription
        }
    }

    private func scopePill(_ scope: SiteVisitListScope) -> some View {
        let isActive = activeOwnershipScope == scope
        return Button {
            let needsReload = selectedFilter.apiValue != nil
            listScope = scope
            activeOwnershipScope = scope
            selectedFilter = .all
            advancedFilter.setSelected([], for: "status")
            if needsReload { Task { await load() } }
        } label: {
            Text(scope.title)
                .font(.system(size: 14, weight: isActive ? .semibold : .medium))
                .foregroundStyle(isActive ? .white : .primary)
                .padding(.horizontal, 18)
                .frame(height: 38)
                .background(isActive ? Color(hex: 0x0B61CA) : Color.appSurface, in: Capsule())
                .overlay(
                    Capsule().stroke(isActive ? Color.clear : Color.appSeparator, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    @MainActor
    private func loadMore() async {
        guard !isLoadingMore, hasMoreServerVisits,
              let cursor = nextCursor, let token = authStore.currentSession?.token else { return }
        isLoadingMore = true
        let generation = loadGeneration
        defer { isLoadingMore = false }
        do {
            let selectedFrom = advancedFilter.fromDate ?? Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
            let selectedTo = advancedFilter.toDate ?? Calendar.current.date(byAdding: .day, value: 30, to: Date()) ?? Date()
            let page = try await HRConvexAPIService.getMySiteVisitsPage(
                token: token,
                fromDate: Self.dateFormatter.string(from: min(selectedFrom, selectedTo)),
                toDate: Self.dateFormatter.string(from: max(selectedFrom, selectedTo)),
                projectId: advancedFilter.selected("project").first,
                telecallerStaffId: advancedFilter.selected("lmo").first,
                assignedStaffId: advancedFilter.selected("fieldStaff").first,
                status: selectedFilter.apiValue,
                search: searchText.nilIfBlank,
                cursor: cursor,
                pageSize: 200
            )
            guard generation == loadGeneration else { return }
            autoFillPages += 1
            var byID = Dictionary(visits.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            normalize(page.visits).forEach { byID[$0.id] = $0 }
            visits = Array(byID.values).sorted(by: newestFirst)
            nextCursor = page.nextCursor
            serverTotal = page.total ?? serverTotal
            hasMoreServerVisits = hasUsableNextPage(
                hasMore: page.hasMore,
                currentCursor: cursor,
                nextCursor: page.nextCursor,
                total: serverTotal
            )
            if visits.count < 20 && hasMoreServerVisits && autoFillPages < 10 {
                Task { await loadMore() }
            }
        } catch {
            // Preserve pages already shown; pull-to-refresh retries page one.
        }
    }

    private func normalize(_ source: [ConvexSiteVisit]) -> [ConvexSiteVisit] {
        source
            .filter { ($0.tripType ?? "").lowercased() != "client_place" }
            .sorted(by: newestFirst)
    }

    private func newestFirst(_ left: ConvexSiteVisit, _ right: ConvexSiteVisit) -> Bool {
        let leftCreated = left.creationTime ?? 0
        let rightCreated = right.creationTime ?? 0
        if leftCreated != rightCreated { return leftCreated > rightCreated }
        return (left.scheduledDate ?? "") > (right.scheduledDate ?? "")
    }

    @MainActor
    private func loadOwnershipDirectory() async {
        guard let session = authStore.currentSession else { return }
        let staff = (try? await HRConvexAPIService.listAllStaff(token: session.token, status: "active")) ?? []
        let viewerIDs = Set([session.user.staffId, session.user._id].compactMap { $0?.nilIfBlank })
        directReportIDs = Set(staff.compactMap { person in
            viewerIDs.contains(person.reportingTo ?? "") ? person.id : nil
        })
    }

    private func matchesScope(_ visit: ConvexSiteVisit) -> Bool {
        let owners = Set([visit.bdoStaffId, visit.lmoStaffId].compactMap { $0?.nilIfBlank })
        switch listScope {
        case .all:
            return true
        case .mine:
            guard let user = authStore.currentSession?.user else { return false }
            let viewerIDs = Set([user.staffId, user._id].compactMap { $0?.nilIfBlank })
            return !owners.isDisjoint(with: viewerIDs)
        case .direct:
            return !owners.isDisjoint(with: directReportIDs)
        }
    }

    private func hasUsableNextPage(
        hasMore: Bool,
        currentCursor: String?,
        nextCursor: String?,
        total: Int?
    ) -> Bool {
        guard hasMore, let nextCursor, !nextCursor.isEmpty, nextCursor != currentCursor else { return false }
        guard let offset = Int(nextCursor), let total else { return true }
        return offset < total
    }

    private func cacheKey(fromDate: String, toDate: String) -> String {
        let user = authStore.currentSession?.user
        let staffId = user?.staffId ?? user?._id ?? "unknown"
        let facets = ["status", "project", "lmo", "fieldStaff"]
            .map { advancedFilter.selected($0).sorted().joined(separator: ",") }
            .joined(separator: "|")
        return "marketing.site-visits.my.\(staffId).\(fromDate).\(toDate).\(searchText).\(facets)"
    }

    @MainActor
    private func hydrateBdoNames(for visits: [ConvexSiteVisit], token: String) async {
        var resolved = bdoNamesByVisitId
        for visit in visits {
            if let name = visit.bdoName?.nilIfBlank {
                resolved[visit.id] = name
            }
        }
        bdoNamesByVisitId = resolved

        let unresolved = visits.filter { resolved[$0.id] == nil }
        guard !unresolved.isEmpty else { return }

        var detailsByVisitId: [String: CpVisitDetail] = [:]
        var needsRemoteDetail: [ConvexSiteVisit] = []
        for visit in unresolved {
            let key = "marketing.site-visit.detail.\(visit.id)"
            if let cached = LocalCache.get(key, as: CpVisitDetail.self) {
                detailsByVisitId[visit.id] = cached
            } else {
                needsRemoteDetail.append(visit)
            }
        }

        // Keep the list responsive and avoid issuing an unbounded request burst.
        let remoteDetailIds = needsRemoteDetail.map(\.id)
        for start in stride(from: 0, to: remoteDetailIds.count, by: 6) {
            let end = min(start + 6, remoteDetailIds.count)
            let batch = Array(remoteDetailIds[start..<end])
            let fetched = await withTaskGroup(of: (String, CpVisitDetail?).self) { group in
                for id in batch {
                    group.addTask {
                        let detail = try? await MarketingConvexAPIService.getCpVisitDetail(token: token, id: id)
                        return (id, detail)
                    }
                }
                var values: [(String, CpVisitDetail?)] = []
                for await value in group { values.append(value) }
                return values
            }
            for (id, detail) in fetched {
                guard let detail else { continue }
                detailsByVisitId[id] = detail
                LocalCache.put("marketing.site-visit.detail.\(id)", detail)
            }
        }

        let needsDirectory = detailsByVisitId.values.contains { detail in
            detail.proposedSiteVisit?.bdoStaffId?.nilIfBlank != nil
                || detail.assignedStaffId?.nilIfBlank != nil
        }
        let directory = needsDirectory
            ? ((try? await HRConvexAPIService.listAllStaff(token: token)) ?? [])
            : []

        var clientNames = clientNamesByVisitId
        var clientPhones = clientPhonesByVisitId
        for visit in unresolved {
            guard let detail = detailsByVisitId[visit.id] else { continue }
            let bdoId = detail.proposedSiteVisit?.bdoStaffId?.nilIfBlank
            let assignedId = detail.assignedStaffId?.nilIfBlank
            let name = bdoId.flatMap { id in directory.first { $0.id == id }?.displayName.nilIfBlank }
                ?? detail.assignedStaff?.displayName
                ?? assignedId.flatMap { id in directory.first { $0.id == id }?.displayName.nilIfBlank }
            if let name { resolved[visit.id] = name }

            // Same detail, same resolution order the detail sheet uses.
            if visit.leadName?.nilIfBlank == nil,
               let clientName = detail.lead?.contactName?.nilIfBlank
                ?? detail.lead?.manualProfile?.clientName?.nilIfBlank
                ?? detail.client?.clientName?.nilIfBlank {
                clientNames[visit.id] = clientName
            }
            if visit.leadPhone?.nilIfBlank == nil,
               let clientPhone = detail.lead?.mobileNumber?.nilIfBlank
                ?? detail.client?.mobileNumber?.nilIfBlank {
                clientPhones[visit.id] = clientPhone
            }
        }
        bdoNamesByVisitId = resolved
        clientNamesByVisitId = clientNames
        clientPhonesByVisitId = clientPhones
    }

    private var advancedFilterCategories: [AdvancedFilterCategory] {
        [
            AdvancedFilterCategory(id: "date", title: "Date", showsDateRange: true),
            AdvancedFilterCategory(
                id: "status",
                title: "Status",
                options: SiteVisitListFilter.allCases.filter { $0 != .all }.map {
                    AdvancedFilterOption(id: $0.rawValue, label: $0.title)
                },
                selectionMode: .single
            ),
            AdvancedFilterCategory(id: "project", title: "Project", options: mergeVisitOptions(
                serverVisitOptions(filterOptions?.projects),
                uniqueVisitOptions { visit in
                    guard let name = visit.projectName?.nilIfBlank else { return nil }
                    return AdvancedFilterOption(id: visit.projectId?.nilIfBlank ?? "name:\(name.lowercased())", label: name)
                }
            )),
            AdvancedFilterCategory(id: "lmo", title: "LMO", options: mergeVisitOptions(
                serverVisitOptions(filterOptions?.lmos),
                uniqueVisitOptions { visit in
                    guard let name = visit.lmoName?.nilIfBlank else { return nil }
                    return AdvancedFilterOption(id: visit.lmoStaffId?.nilIfBlank ?? "name:\(name.lowercased())", label: name)
                }
            )),
            AdvancedFilterCategory(id: "fieldStaff", title: "Field Staff", options: mergeVisitOptions(
                serverVisitOptions(filterOptions?.fieldStaff),
                uniqueVisitOptions { visit in
                    guard let name = (visit.bdoName ?? bdoNamesByVisitId[visit.id])?.nilIfBlank else { return nil }
                    return AdvancedFilterOption(id: visit.bdoStaffId?.nilIfBlank ?? "name:\(name.lowercased())", label: name)
                }
            ))
        ]
    }

    private func serverVisitOptions(
        _ values: [HRConvexAPIService.SiteVisitFilterOption]?
    ) -> [AdvancedFilterOption] {
        values?.compactMap { option in
            guard let id = (option.id ?? option.value)?.nilIfBlank else { return nil }
            let label = option.name?.nilIfBlank ?? option.label?.nilIfBlank
                ?? id.replacingOccurrences(of: "_", with: " ").capitalized
            return AdvancedFilterOption(
                id: id,
                label: label,
                subtitle: option.count.map { "\($0) visits" }
            )
        } ?? []
    }

    private func mergeVisitOptions(_ groups: [AdvancedFilterOption]...) -> [AdvancedFilterOption] {
        var seen = Set<String>()
        return groups.flatMap { $0 }
            .filter { seen.insert($0.id).inserted }
            .sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
    }

    private func uniqueVisitOptions(_ transform: (ConvexSiteVisit) -> AdvancedFilterOption?) -> [AdvancedFilterOption] {
        var seen = Set<String>()
        return visits.compactMap(transform).filter { seen.insert($0.id).inserted }.sorted { $0.label < $1.label }
    }

    private func matchesAdvancedFilter(_ visit: ConvexSiteVisit, state: AdvancedFilterState) -> Bool {
        if let from = state.fromDate, (visit.scheduledDate ?? "") < Self.dateFormatter.string(from: from) { return false }
        if let to = state.toDate, (visit.scheduledDate ?? "") > Self.dateFormatter.string(from: to) { return false }
        let statuses = state.selected("status")
        if !statuses.isEmpty && !statuses.contains(where: { SiteVisitListFilter(rawValue: $0)?.matches(visit) == true }) { return false }
        if !matchesSelection(state.selected("project"), id: visit.projectId, name: visit.projectName) { return false }
        if !matchesSelection(state.selected("lmo"), id: visit.lmoStaffId, name: visit.lmoName) { return false }
        if !matchesSelection(
            state.selected("fieldStaff"),
            id: visit.bdoStaffId,
            name: visit.bdoName ?? bdoNamesByVisitId[visit.id]
        ) { return false }
        return true
    }

    private func matchesSelection(_ selected: Set<String>, id: String?, name: String?) -> Bool {
        guard !selected.isEmpty else { return true }
        let key: String
        if let id = id?.nilIfBlank {
            key = id
        } else if let name = name?.nilIfBlank {
            key = "name:\(name.lowercased())"
        } else {
            key = ""
        }
        return selected.contains(key)
    }
}

private struct SiteVisitDateFilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var fromDate: Date
    @Binding var toDate: Date
    let onApply: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("Date Range") {
                    DatePicker("From", selection: $fromDate, displayedComponents: .date)
                    DatePicker("To", selection: $toDate, displayedComponents: .date)
                }

                if fromDate > toDate {
                    Section {
                        Label("From date must be before To date.", systemImage: "exclamationmark.triangle")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color(hex: 0xB42318))
                    }
                }
            }
            .navigationTitle("Filter Site Visits")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        onApply()
                        dismiss()
                    }
                    .disabled(fromDate > toDate)
                }
            }
        }
    }
}

// MARK: - Row

private struct SiteVisitSkeletonRow: View {
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.adaptiveTint(0xE9EEF8))
                    .frame(width: 62, height: 86)

                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.adaptiveTint(0xE4ECFF))
                    .frame(width: 62, height: 24)
            }

            Rectangle()
                .fill(Color.appSeparator)
                .frame(width: 1)
                .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    skeleton(width: 138, height: 18)
                    Spacer()
                    skeleton(width: 92, height: 22)
                }

                HStack {
                    skeleton(width: 132, height: 14)
                    Spacer()
                    skeleton(width: 118, height: 22)
                }

                DashedDivider()

                HStack(spacing: 12) {
                    footerSkeleton
                    footerSkeleton
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 16))
        .redacted(reason: .placeholder)
    }

    private var footerSkeleton: some View {
        HStack(alignment: .top, spacing: 7) {
            Circle()
                .fill(Color.appSeparator)
                .frame(width: 14, height: 14)
            VStack(alignment: .leading, spacing: 5) {
                skeleton(width: 82, height: 13)
                skeleton(width: 36, height: 10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func skeleton(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: height / 2, style: .continuous)
            .fill(Color.appSeparator)
            .frame(width: width, height: height)
    }
}

struct SiteVisitRow: View {
    let visit: ConvexSiteVisit
    let resolvedBdoName: String?
    /// Filled in when the list response carried no client; see
    /// clientNamesByVisitId on the list.
    var resolvedClientName: String? = nil
    var resolvedClientPhone: String? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            dateBlock

            Rectangle()
                .fill(Color.appSeparator)
                .frame(width: 1)
                .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text(visit.leadName?.nilIfBlank ?? resolvedClientName?.nilIfBlank ?? "—")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    SiteVisitTinyPill(
                        title: visit.rowStatus.title,
                        icon: nil,
                        foreground: visit.rowStatus.foreground,
                        background: visit.rowStatus.background,
                        showsDot: true
                    )
                }

                HStack(spacing: 8) {
                    Label {
                        Text(visit.leadPhone?.nilIfBlank ?? resolvedClientPhone?.nilIfBlank ?? "—")
                            .lineLimit(1)
                    } icon: {
                        Image(systemName: "phone.fill")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.appTertiaryText)

                    Spacer(minLength: 8)

                    SiteVisitTinyPill(
                        title: visit.vehiclePill.title,
                        icon: "car.fill",
                        foreground: visit.vehiclePill.foreground,
                        background: visit.vehiclePill.background,
                        showsDot: false
                    )
                }

                DashedDivider()

                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 12) {
                        footerItem(icon: "person.crop.circle", title: visit.lmoName?.nilIfBlank ?? "—", subtitle: "LMO")
                        footerItem(
                            icon: "person",
                            title: visit.bdoName?.nilIfBlank
                                ?? resolvedBdoName?.nilIfBlank
                                ?? "—",
                            subtitle: "BDO"
                        )
                    }

                    footerItem(icon: "mappin", title: visit.destinationTitle, subtitle: "ORIGIN")
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 16))
    }

    private var dateBlock: some View {
        VStack(spacing: 8) {
            VStack(spacing: 3) {
                Text(visit.androidDayText)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Text(visit.androidDateText)
                    .font(.system(size: 25, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(visit.androidMonthText)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(hex: 0x0B61CA))
                    .lineLimit(1)
            }
            .frame(width: 62)
            .frame(minHeight: 86)
            .background(Color.adaptiveTint(0xEEF4FF), in: RoundedRectangle(cornerRadius: 12))

            Text(visit.androidTimeText)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color(hex: 0x004EEB))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(width: 62, height: 24)
                .background(Color.adaptiveTint(0xE4ECFF), in: RoundedRectangle(cornerRadius: 5))
                .opacity(visit.androidTimeText.isEmpty ? 0 : 1)
        }
        .frame(width: 62)
    }

    private func footerItem(icon: String, title: String, subtitle: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.appTertiaryText)
                .frame(width: 14)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.appTertiaryText)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SiteVisitTinyPill: View {
    let title: String
    let icon: String?
    let foreground: Color
    let background: Color
    let showsDot: Bool

    var body: some View {
        HStack(spacing: 4) {
            if showsDot {
                Circle()
                    .fill(foreground)
                    .frame(width: 6, height: 6)
            }
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, 7)
        .frame(height: 22)
        .background(background, in: Capsule())
    }
}

private struct DashedDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.clear)
            .frame(height: 1)
            .overlay {
                Line()
                    .stroke(style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    .foregroundStyle(Color.appSeparator)
            }
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            return path
        }
    }
}

private struct StatusPill: View {
    let bucket: SiteVisitStatus

    var body: some View {
        Text(bucket.title)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(bucket.tint.opacity(0.15), in: Capsule())
            .foregroundStyle(bucket.tint)
    }
}

private enum AndroidSiteVisitRowStatus {
    case start
    case clientStarted
    case pickedUp
    case onSite
    case dropped
    case inProgress
    case completed
    case postponed
    case cancelled

    var isCancelled: Bool {
        if case .cancelled = self { return true }
        return false
    }

    var isInProgress: Bool {
        switch self {
        case .clientStarted, .pickedUp, .onSite, .dropped, .inProgress:
            return true
        case .start, .completed, .postponed, .cancelled:
            return false
        }
    }

    var isPickedUpBucket: Bool {
        switch self {
        case .pickedUp, .onSite, .dropped:
            return true
        case .start, .clientStarted, .inProgress, .completed, .postponed, .cancelled:
            return false
        }
    }
}

private enum SiteVisitListScope: String, Identifiable {
    case mine
    case direct
    case all

    var id: String { rawValue }
    var title: String { self == .mine ? "My" : self == .direct ? "Team" : "All" }
}

private enum SiteVisitListFilter: String, CaseIterable, Identifiable {
    case all
    case fixed
    case scheduled
    case enroute
    case onsite
    case returningHome
    case completed
    case cancelled
    case postponed

    var id: String { rawValue }

    var apiValue: String? {
        switch self {
        case .all: return nil
        case .returningHome: return "returning_home"
        default: return rawValue
        }
    }

    var title: String {
        switch self {
        case .all: return "All"
        case .fixed: return "Fixed"
        case .scheduled: return "Scheduled"
        case .enroute: return "Enroute"
        case .onsite: return "Onsite"
        case .returningHome: return "Returning home"
        case .completed: return "Completed"
        case .cancelled: return "Cancelled"
        case .postponed: return "Postponed"
        }
    }

    func matches(_ visit: ConvexSiteVisit) -> Bool {
        switch self {
        case .all:
            return true
        case .fixed:
            return visit.isFixedSiteVisit
        case .scheduled:
            return visit.isScheduledSiteVisit && !visit.isFixedSiteVisit
        case .enroute:
            return visit.isEnrouteSiteVisit
        case .onsite:
            return visit.isOnsiteSiteVisit
        case .returningHome:
            return visit.isReturningHomeSiteVisit
        case .completed:
            return visit.isCompletedSiteVisit
        case .cancelled:
            return visit.isCancelledSiteVisit
        case .postponed:
            return visit.isPostponedSiteVisit
        }
    }
}

private extension ConvexSiteVisit {
    var effectiveSiteVisitStatus: String {
        (rawStatus?.nilIfBlank ?? status ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
    }

    var siteVisitStatus: AndroidSiteVisitRowStatus {
        let value = effectiveSiteVisitStatus

        switch value {
        case "completed", "complete", "done", "closed":
            return .completed
        case "postponed":
            return .postponed
        case "cancelled", "canceled", "no_show":
            return .cancelled
        case "client_started", "started":
            return .clientStarted
        case "picked_up":
            return .pickedUp
        case "on_site", "site_reached":
            return .onSite
        case "dropped", "picked_from_site":
            return .dropped
        case "consulting", "on_counselling", "arrived":
            return .onSite
        case "in_progress":
            return .clientStarted
        case "ongoing", "active":
            return .inProgress
        default:
            return .start
        }
    }

    var isEnrouteSiteVisit: Bool {
        ["client_started", "started", "in_progress", "picked_up"].contains(effectiveSiteVisitStatus.normalizedSiteVisitValue)
    }

    var isOnsiteSiteVisit: Bool {
        ["on_site", "on_counselling", "consulting", "arrived"].contains(effectiveSiteVisitStatus.normalizedSiteVisitValue)
    }

    var isReturningHomeSiteVisit: Bool {
        ["picked_from_site", "dropped"].contains(effectiveSiteVisitStatus.normalizedSiteVisitValue)
    }

    var isCompletedSiteVisit: Bool {
        ["completed", "complete", "done", "closed"].contains(effectiveSiteVisitStatus.normalizedSiteVisitValue)
    }

    var isCancelledSiteVisit: Bool {
        ["cancelled", "canceled", "no_show"].contains(effectiveSiteVisitStatus.normalizedSiteVisitValue)
    }

    var isPostponedSiteVisit: Bool {
        effectiveSiteVisitStatus.normalizedSiteVisitValue == "postponed"
    }

    var isScheduledSiteVisit: Bool {
        !isEnrouteSiteVisit && !isOnsiteSiteVisit && !isReturningHomeSiteVisit
            && !isCompletedSiteVisit && !isCancelledSiteVisit && !isPostponedSiteVisit
    }

    var isFixedSiteVisit: Bool {
        isScheduledSiteVisit
            && confirmationStatus?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "pending"
    }

    var rowStatus: (title: String, foreground: Color, background: Color) {
        switch siteVisitStatus {
        case .start:
            return ("Scheduled", Color(hex: 0xB54708), Color(hex: 0xB54708).opacity(0.12))
        case .clientStarted:
            return ("Client Started", Color(hex: 0xB54708), Color(hex: 0xB54708).opacity(0.12))
        case .pickedUp:
            return ("Picked up", Color(hex: 0xB54708), Color(hex: 0xB54708).opacity(0.12))
        case .onSite:
            return ("On site", Color(hex: 0xB54708), Color(hex: 0xB54708).opacity(0.12))
        case .dropped:
            return ("Dropped", Color(hex: 0xB54708), Color(hex: 0xB54708).opacity(0.12))
        case .inProgress:
            let value = effectiveSiteVisitStatus.normalizedSiteVisitValue
            if value == "arrived" {
                return ("Reaching", Color(hex: 0xB54708), Color(hex: 0xB54708).opacity(0.12))
            }
            return ("Enroute", Color(hex: 0xB54708), Color(hex: 0xB54708).opacity(0.12))
        case .completed:
            return ("Completed", Color(hex: 0x027A48), Color(hex: 0x027A48).opacity(0.12))
        case .postponed:
            return ("Postponed", Color(hex: 0xB54708), Color(hex: 0xB54708).opacity(0.12))
        case .cancelled:
            return ("Cancelled", Color(hex: 0xB42318), Color(hex: 0xB42318).opacity(0.12))
        }
    }

    var vehiclePill: (title: String, foreground: Color, background: Color) {
        if isOwnVehicleForList {
            return ("Own Vehicle", Color(hex: 0x175CD3), Color(hex: 0x175CD3).opacity(0.12))
        }
        if isVehicleAssignedForList {
            return ("Vehicle Assigned", Color(hex: 0x027A48), Color(hex: 0x027A48).opacity(0.12))
        }
        return ("No Vehicle Assigned", Color(hex: 0xF04438), Color(hex: 0xF04438).opacity(0.12))
    }

    var isOwnVehicleForList: Bool {
        [travelMode, vehiclePreference]
            .compactMap { $0?.normalizedSiteVisitValue }
            .contains("own_vehicle")
    }

    var isVehicleAssignedForList: Bool {
        if vehicleAssigned == true { return true }
        if vehicleAssigned == nil,
           let category = visitCategory?.nilIfBlank,
           category != "direct_cp",
           category != "site_visit" {
            return true
        }
        return false
    }

    var destinationTitle: String {
        placeName?.nilIfBlank ?? placeAddress?.nilIfBlank ?? "—"
    }

    var androidDayText: String {
        scheduledDate?.nilIfBlank.map { SiteVisitDateFormatter.weekday($0) } ?? ""
    }

    var androidDateText: String {
        scheduledDate?.nilIfBlank.map { SiteVisitDateFormatter.dayNumber($0) } ?? "—"
    }

    var androidMonthText: String {
        scheduledDate?.nilIfBlank.map { SiteVisitDateFormatter.month($0) } ?? ""
    }

    var androidTimeText: String {
        scheduledStartTime?.nilIfBlank.map { SiteVisitDateFormatter.displayTime($0) } ?? ""
    }
}

private enum SiteVisitDateFormatter {
    static func isToday(_ raw: String) -> Bool {
        guard let date = parseDate(raw) else { return false }
        return Calendar.current.isDateInToday(date)
    }

    static func dayMonth(_ raw: String) -> String {
        guard let date = parseDate(raw) else { return raw }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d MMM"
        return formatter.string(from: date)
    }

    static func weekday(_ raw: String) -> String {
        guard let date = parseDate(raw) else { return "" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE"
        return formatter.string(from: date).uppercased()
    }

    static func dayNumber(_ raw: String) -> String {
        guard let date = parseDate(raw) else { return "—" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "dd"
        return formatter.string(from: date)
    }

    static func month(_ raw: String) -> String {
        guard let date = parseDate(raw) else { return "" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM"
        return formatter.string(from: date).uppercased()
    }

    static func displayDate(_ raw: String) -> String {
        guard let date = parseDate(raw) else { return raw }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "dd MMM yyyy"
        return formatter.string(from: date)
    }

    static func displayTime(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if parseDate(trimmed) != nil || trimmed.range(of: #"^\d{1,2}/\d{1,2}/\d{2,4}$"#, options: .regularExpression) != nil {
            return ""
        }
        let inputFormats = ["HH:mm:ss", "HH:mm", "h:mm a", "hh:mm a"]
        for format in inputFormats {
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.dateFormat = format
            if let date = parser.date(from: trimmed.uppercased()) {
                let formatter = CachedDateFormatters.formatter("h:mm a", posix: true)
                return formatter.string(from: date)
            }
        }
        return trimmed
    }

    private static func parseDate(_ raw: String) -> Date? {
        let parser = CachedDateFormatters.formatter("yyyy-MM-dd", posix: true)
        return parser.date(from: raw)
    }
}

/// Also opened from the QR scanner (Android parity: a scanned SV opens its page).
struct SiteVisitOverviewSheet: View {
    let visit: ConvexSiteVisit
    let onChanged: () -> Void

    @Environment(AuthStore.self) private var authStore
    @Environment(\.dismiss) private var dismiss

    @State private var selectedOutcome: SiteVisitOverviewOutcome?
    @State private var showPostponeVisit = false
    @State private var showCancelVisit = false
    /// Android parity: "Assign follow-up CP" on a Not Booking SV without one.
    @State private var showAssignFollowUpCp = false
    @State private var detail: CpVisitDetail?
    @State private var staffDirectory: [ConvexStaffListItem] = []
    @State private var projectDirectory: [MarketingProject] = []
    @State private var isLoadingDetail = false
    /// MMS-278: the outcome area waits for the visit to load (no guessed buttons).
    @State private var detailLoaded = false
    @State private var detailLoadFailed = false
    /// Start Counselling → Outcome (stops the recording) → Booking / Not Booking.
    @State private var counselling: SvCounsellingController

    init(visit: ConvexSiteVisit, onChanged: @escaping () -> Void) {
        self.visit = visit
        self.onChanged = onChanged
        _counselling = State(initialValue: SvCounsellingController(siteVisitId: visit.id))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                progressStepper

                if isLoadingDetail {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Loading visit details...")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Color.appFieldBackground, in: RoundedRectangle(cornerRadius: 12))
                }

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    overviewCard(icon: "person", tint: Color(hex: 0x0B61CA), label: "CLIENT", value: clientName)
                    overviewCard(icon: "phone", tint: Color(hex: 0x7C3AED), label: "PHONE", value: clientPhone)
                    overviewCard(icon: "building.2", tint: Color(hex: 0xDB2777), label: "PROJECT / PLOT", value: projectName)
                    overviewCard(icon: "person", tint: Color(hex: 0xF97316), label: "BDO / TELECALLER", value: staffName)
                }

                wideCard(
                    icon: "mappin.circle",
                    tint: Color(hex: 0x0B61CA),
                    label: "PICKUP ADDRESS",
                    value: pickupAddress
                )

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    overviewCard(icon: "person.2", tint: Color.appSecondaryText, label: "ATTENDEES", value: attendeeCountText)
                    overviewCard(icon: "checkmark.circle.fill", tint: Color.appSecondaryText, label: "SITE INCHARGE", value: inchargeName)
                }

                HStack(spacing: 12) {
                    bottomTintCard(title: "Visitors", value: visitorSummary, tint: Color(hex: 0x0B61CA), bg: Color.adaptiveTint(0xEEF4FF))
                    bottomTintCard(title: "Notes", value: notesText, tint: Color.orange, bg: Color.orange.opacity(0.10))
                }

                if let detail {
                    arrivalProofCard(for: detail)
                    visitTimelineCard(for: detail)
                }

                if canPostponeVisit {
                    Button {
                        showPostponeVisit = true
                    } label: {
                        Label("Postpone Site Visit", systemImage: "calendar.badge.clock")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .tint(Color(hex: 0xD97706))
                }

                // MMS-278: no Cancel visit on the SV page; the outcome is only
                // Booking or Not Booking.

                outcomeButtons
                    .padding(.top, 4)
            }
            .padding(.horizontal, 20)
            .padding(.top, 34)
            .padding(.bottom, 24)
        }
        .background(Color.appSurface)
        .task { await loadEnrichedDetail() }
        .sheet(item: $selectedOutcome) { outcome in
            SiteVisitOutcomeSheet(
                siteVisitId: visit.id,
                initialOutcome: outcome.rawValue,
                locksOutcome: true,
                initialClientName: clientName,
                initialClientPhone: clientPhone,
                aiSuggestion: counselling.aiSuggestion
            ) {
                SiteVisitRefreshSignal.post([visit.id])
                onChanged()
                dismiss()
            }
            .appLibraryNativeSheet([.large])
        }
        .sheet(isPresented: $showPostponeVisit) {
            PostponeSiteVisitSheet(siteVisitID: visit.id) {
                showPostponeVisit = false
                onChanged()
                dismiss()
            }
            .appLibraryNativeSheet([.medium])
        }
        .sheet(isPresented: $showCancelVisit) {
            CancelSiteVisitSheet(siteVisitID: visit.id) {
                showCancelVisit = false
                onChanged()
                dismiss()
            }
            .appLibraryNativeSheet([.medium])
        }
        .sheet(isPresented: $showAssignFollowUpCp) {
            AssignFollowUpCpSheet(siteVisitId: visit.id, pickupAddress: pickupAddress) {
                // Reload so the button hides now that the CP exists.
                onChanged()
                Task { await loadEnrichedDetail() }
            }
            .appLibraryNativeSheet([.large])
        }
    }

    // MARK: - Completed-visit detail: arrival proof + timeline
    // Ports the Android CompletedVisitDetailFragment's arrival-proof card and the
    // synthesized timeline. The data is already loaded in `detail` (CpVisitDetail) —
    // these just render it.

    private static let overviewTimestampFormatter: DateFormatter = {
        let f = CachedDateFormatters.formatter("dd MMM, h:mm a")
        return f
    }()

    private func overviewTimestamp(_ millis: Int64?) -> String? {
        guard let millis, millis > 0 else { return nil }
        return Self.overviewTimestampFormatter.string(
            from: Date(timeIntervalSince1970: Double(millis) / 1000)
        )
    }

    private func overviewDistance(_ meters: Double?) -> String? {
        guard let meters, meters >= 0 else { return nil }
        if meters >= 1000 {
            return "\((meters / 1000).formatted(.number.precision(.fractionLength(2)))) km"
        }
        return "\(Int(meters.rounded())) m"
    }

    @ViewBuilder
    private func arrivalProofCard(for detail: CpVisitDetail) -> some View {
        if let proof = detail.arrivalProof,
           proof.photoUrl != nil || proof.otpVerifiedAt != nil || proof.distanceFromPlaceMeters != nil {
            VStack(alignment: .leading, spacing: 12) {
                Text("ARRIVAL PROOF")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)

                if let urlString = proof.photoUrl, let url = URL(string: urlString) {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().scaledToFill()
                        case .failure:
                            Color.appFieldBackground.overlay(
                                Image(systemName: "photo").foregroundStyle(.secondary)
                            )
                        default:
                            Color.appFieldBackground.overlay(ProgressView())
                        }
                    }
                    .frame(height: 180)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                VStack(spacing: 8) {
                    if let t = overviewTimestamp(proof.otpVerifiedAt) {
                        overviewProofRow("OTP verified", t)
                    }
                    if let t = overviewTimestamp(proof.otpRequestedAt) {
                        overviewProofRow("OTP requested", t)
                    }
                    if let lat = proof.gpsLat, let lng = proof.gpsLng {
                        overviewProofRow("Arrival GPS", String(format: "%.5f, %.5f", lat, lng))
                    }
                    if let d = overviewDistance(proof.distanceFromPlaceMeters) {
                        overviewProofRow("Distance from place", d)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.appFieldBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func overviewProofRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(.primary)
        }
    }

    @ViewBuilder
    private func visitTimelineCard(for detail: CpVisitDetail) -> some View {
        let events: [(String, Int64?)] = [
            ("Created", detail.createdAt),
            ("Assigned", detail.assignedAt),
            ("Field visit started", detail.fieldVisit?.startedAt),
            ("Arrival OTP verified", detail.arrivalProof?.otpVerifiedAt),
            ("Client met", detail.clientMetAt),
            ("Completed", detail.completedAt)
        ].filter { ($0.1 ?? 0) > 0 }

        if !events.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("TIMELINE")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(events.enumerated()), id: \.offset) { index, event in
                        HStack(alignment: .top, spacing: 12) {
                            VStack(spacing: 0) {
                                Circle().fill(Color(hex: 0x0B61CA)).frame(width: 9, height: 9)
                                if index < events.count - 1 {
                                    Rectangle().fill(Color.appSeparator).frame(width: 2, height: 26)
                                }
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(event.0)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.primary)
                                if let t = overviewTimestamp(event.1) {
                                    Text(t)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.bottom, index < events.count - 1 ? 10 : 0)
                            Spacer()
                        }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.appFieldBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(overviewTitle)
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.82)

                    HStack(spacing: 8) {
                        Circle()
                            .fill(Color(hex: 0x0B61CA))
                            .frame(width: 8, height: 8)
                        Text(androidStatusTitle.uppercased())
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Color(hex: 0x0B61CA))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(vehicleTitle)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 16)
                    .frame(height: 42)
                    .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.appSeparator, lineWidth: 1))
            }

            HStack {
                Label(displayDateTime, systemImage: "calendar")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Label(visitTypeTitle, systemImage: "mappin")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var progressStepper: some View {
        ZStack(alignment: .top) {
            HStack(spacing: 0) {
                ForEach(0..<(displayedStepItems.count - 1), id: \.self) { index in
                    Rectangle()
                        .fill(index < displayedCurrentStepIndex ? Color(hex: 0x0B61CA) : Color.appSeparator)
                        .frame(height: 2)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 36)
            .padding(.top, 15)
            .zIndex(0)

            HStack(spacing: 0) {
                ForEach(Array(displayedStepItems.enumerated()), id: \.offset) { index, step in
                    VStack(spacing: 7) {
                        ZStack {
                            Circle()
                                .fill(index <= displayedCurrentStepIndex ? Color(hex: 0x0B61CA) : Color.appSurface)
                                .frame(width: 32, height: 32)
                                .overlay(Circle().stroke(Color.appSeparator, lineWidth: index <= displayedCurrentStepIndex ? 0 : 1))

                            Image(systemName: step.icon)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(index <= displayedCurrentStepIndex ? .white : Color.appTertiaryText)
                        }

                        // One word per line, each shrinking to fit: in ~39pt
                        // columns "SCHEDULED" / "CONSULTING" were split mid-word.
                        VStack(spacing: 1) {
                            ForEach(step.title.split(separator: " ").map(String.init), id: \.self) { word in
                                Text(word)
                                    .font(.system(size: 8, weight: .semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.6)
                            }
                        }
                        .foregroundStyle(index <= displayedCurrentStepIndex ? Color(hex: 0x0B61CA) : Color.appTertiaryText)
                        .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .zIndex(1)
        }
        .padding(.top, 8)
    }

    private var outcomeButtons: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Outcome")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()
                if isVisitClosed {
                    Text("Completed")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color(hex: 0x0B61CA))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color(hex: 0x0B61CA).opacity(0.10), in: Capsule())
                }
            }

            if isVisitClosed {
                recordedOutcomeCard
                if canAssignFollowUpCp {
                    Button {
                        showAssignFollowUpCp = true
                    } label: {
                        Label("Assign follow-up CP", systemImage: "person.badge.plus")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .tint(Color(hex: 0x0B61CA))
                }
            } else if !detailLoaded {
                // MMS-278: "Loading…" until the visit loads, not the list row's guess.
                if detailLoadFailed {
                    Button {
                        detailLoadFailed = false
                        Task { await loadEnrichedDetail() }
                    } label: {
                        Text("Couldn't load this visit. Tap to try again.")
                            .font(.system(size: 13, weight: .medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color(hex: 0x0B61CA))
                } else {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Loading…")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                }
            } else {
                // After the QR scan: Start Counselling → Outcome → Booking / Not Booking.
                SvCounsellingGateView(
                    controller: counselling,
                    step: counsellingStep,
                    isSiteIncharge: isSiteInchargeHere,
                    token: authStore.currentSession?.token
                ) { outcome in
                    selectedOutcome = outcome == SiteVisitOverviewOutcome.booking.rawValue ? .booking : .followUp
                }

                if counsellingStep == .none {
                    Label("Scan the client QR and start counselling to record the outcome.", systemImage: "qrcode")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var recordedOutcomeCard: some View {
        let presentation = recordedOutcomePresentation
        return HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(presentation.tint)

            VStack(alignment: .leading, spacing: 4) {
                Text(presentation.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                if let detail = recordedOutcomeDetail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "lock.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityLabel("Recorded")
        }
        .padding(14)
        .background(presentation.tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(presentation.tint.opacity(0.25), lineWidth: 1)
        }
    }

    private func outcomeButton(_ title: String, icon: String, tint: Color, outcome: SiteVisitOverviewOutcome) -> some View {
        Button {
            guard isOutcomeEnabled else { return }
            selectedOutcome = outcome
        } label: {
            VStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            .foregroundStyle(isOutcomeEnabled ? tint : Color.appTertiaryText)
            .frame(maxWidth: .infinity, minHeight: 72)
            .background((isOutcomeEnabled ? tint.opacity(0.10) : Color.appFieldBackground), in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .disabled(!isOutcomeEnabled)
        .opacity(isOutcomeEnabled ? 1.0 : 0.4)
    }

    private func overviewCard(icon: String, tint: Color, label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 28, height: 28)
                    .background(tint.opacity(0.12), in: Circle())

                Text(label)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.appTertiaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)

                Spacer(minLength: 0)
            }

            Text(value)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .allowsTightening(true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 86, alignment: .topLeading)
        .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.appSeparator, lineWidth: 1))
    }

    private func wideCard(icon: String, tint: Color, label: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 38, height: 38)
                .background(tint.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 5) {
                Text(label)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.appTertiaryText)
                Text(value)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineSpacing(2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.appSeparator, lineWidth: 1))
    }

    private func bottomTintCard(title: String, value: String, tint: Color, bg: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(tint)
            Text(value)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(3)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 94, alignment: .topLeading)
        .background(bg, in: RoundedRectangle(cornerRadius: 16))
    }

    @MainActor
    private func loadEnrichedDetail() async {
        guard let token = authStore.currentSession?.token else { return }
        let detailCacheKey = "marketing.site-visit.detail.\(visit.id)"
        if detail == nil, let cached = LocalCache.get(detailCacheKey, as: CpVisitDetail.self) {
            detail = cached
        }
        isLoadingDetail = detail == nil

        if let refreshedDetail = await fetchDetailWithTimeout(token: token) {
            detail = refreshedDetail
            LocalCache.put(detailCacheKey, refreshedDetail)
            detailLoaded = true
        }
        isLoadingDetail = false
        if !detailLoaded {
            // Offline: fall back to the cached visit rather than spin forever.
            detailLoaded = detail != nil
            detailLoadFailed = detail == nil
        }
        counselling.sync(
            startedAt: detail?.proposedSiteVisit?.counsellingStartedAt,
            stoppedAt: detail?.proposedSiteVisit?.counsellingStoppedAt
        )
        // The outcome was saved (maybe on another phone or the web) while this
        // phone still records the session: stop and upload it.
        if isVisitClosed, counselling.recordingHere {
            counselling.finishRecording(token: token)
        }

        // Directory lookups are fallbacks only. They must never hold the detail
        // sheet's loading state open after the visit payload has arrived.
        await loadMissingReferenceData(token: token)
    }

    private func fetchDetailWithTimeout(token: String) async -> CpVisitDetail? {
        await withTaskGroup(of: CpVisitDetail?.self) { group in
            group.addTask {
                try? await MarketingConvexAPIService.getCpVisitDetail(token: token, id: visit.id)
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(8))
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result
        }
    }

    @MainActor
    private func loadMissingReferenceData(token: String) async {
        let needsStaff = detail?.assignedStaff?.displayName == nil
            && (detail?.assignedStaffId?.nilIfBlank != nil
                || detail?.proposedSiteVisit?.bdoStaffId?.nilIfBlank != nil
                || detail?.proposedSiteVisit?.inchargeStaffId?.nilIfBlank != nil)
        let needsProjects = detail?.project?.name?.nilIfBlank == nil
            && detail?.proposedSiteVisit?.projectId?.nilIfBlank != nil

        await withTaskGroup(of: Void.self) { group in
            if needsStaff {
                group.addTask {
                    let values = (try? await HRConvexAPIService.listAllStaff(token: token)) ?? []
                    await MainActor.run { staffDirectory = values }
                }
            }
            if needsProjects {
                group.addTask {
                    let values = (try? await MarketingConvexAPIService.getMarketingProjects(token: token)) ?? []
                    await MainActor.run { projectDirectory = values }
                }
            }
        }
    }

    private var clientName: String {
        detail?.lead?.contactName?.nilIfBlank
            ?? detail?.lead?.manualProfile?.clientName?.nilIfBlank
            ?? detail?.client?.clientName?.nilIfBlank
            ?? visit.leadName?.nilIfBlank
            ?? "—"
    }

    private var clientPhone: String {
        detail?.lead?.mobileNumber?.nilIfBlank
            ?? detail?.client?.mobileNumber?.nilIfBlank
            ?? visit.leadPhone?.nilIfBlank
            ?? "—"
    }

    private var overviewTitle: String {
        let title = projectName.nilIfBlank
            ?? visit.placeName?.nilIfBlank
            ?? "Site Visit"
        return title == "—" ? "Site Visit" : title
    }

    private var projectName: String {
        detail?.project?.name?.nilIfBlank
            ?? resolvedProjectName
            ?? "—"
    }

    private var resolvedProjectName: String? {
        guard let projectId = detail?.proposedSiteVisit?.projectId?.nilIfBlank else { return nil }
        return projectDirectory.first { $0.id == projectId }?.name?.nilIfBlank
    }

    private var staffName: String {
        detail?.assignedStaff?.displayName
            ?? bdoFromDirectory
            ?? visit.bdoName?.nilIfBlank
            ?? "—"
    }

    private var bdoFromDirectory: String? {
        let id = detail?.proposedSiteVisit?.bdoStaffId?.nilIfBlank
            ?? detail?.assignedStaffId?.nilIfBlank
        guard let id else { return nil }
        return staffDirectory.first { $0.id == id }?.displayName
    }

    private var pickupAddress: String {
        formattedClientPlaceAddress?.nilIfBlank
            ?? detail?.clientPlace?.formattedAddress?.nilIfBlank
            ?? visit.placeAddress?.nilIfBlank
            ?? "—"
    }

    private var formattedClientPlaceAddress: String? {
        guard let place = detail?.clientPlace else { return nil }
        let parts = [
            place.address,
            place.landmark,
            place.city,
            place.state,
            place.pincode
        ]
        .compactMap { $0?.nilIfBlank }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private var attendeeCountText: String {
        if let count = detail?.expectedAttendeeCount, count > 0 { return "\(count) Expected" }
        return "—"
    }

    private var inchargeName: String {
        detail?.inchargeStaff?.displayName
            ?? inchargeFromDirectory
            ?? "—"
    }

    private var inchargeFromDirectory: String? {
        guard let id = detail?.proposedSiteVisit?.inchargeStaffId?.nilIfBlank else { return nil }
        return staffDirectory.first { $0.id == id }?.displayName
    }

    private var visitorSummary: String {
        guard let attendee = detail?.attendees?.first else { return "—" }
        let parts = [
            attendee.relation?.nilIfBlank,
            attendee.age?.nilIfBlank.map { "\($0) yrs" },
            attendee.isVeg.map { $0 ? "Veg" : "Non-Veg" }
        ]
        .compactMap { $0 }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    private var notesText: String {
        detail?.notes?.nilIfBlank ?? "No notes recorded yet."
    }

    private var visitTypeTitle: String {
        switch (detail?.cpType ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "sv_cum_cp": return "SV confirmation CP"
        case "direct_cp": return "Direct CP"
        case "site_visit": return "Site Visit"
        default: return "Site Visit"
        }
    }

    private var androidStatusTitle: String {
        switch normalizedStatus {
        case "completed", "complete", "done":
            return "COMPLETED"
        case "cancelled", "canceled", "no_show":
            return "CANCELLED"
        case "picked_up", "client_started":
            return "PICKED UP"
        case "on_site", "arrived":
            return "ON SITE"
        case "consulting", "on_counselling":
            return "ON COUNSELLING"
        case "picked_from_site":
            return "PICKED FROM SITE"
        case "dropped":
            return "DROPPED"
        case "assigned":
            return "ASSIGNED"
        default:
            return "SCHEDULED"
        }
    }

    private var vehicleTitle: String {
        isOwnVehicle ? "Own Vehicle" : "Cab Vehicle"
    }

    private var normalizedTripType: String {
        (visit.tripType ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    private var normalizedStatus: String {
        (detail?.proposedSiteVisit?.status ?? detail?.status ?? visit.status ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
    }

    private var isOwnVehicle: Bool {
        let mode = (detail?.proposedSiteVisit?.travelMode ?? detail?.vehiclePreference ?? normalizedTripType)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "_")
        return mode == "own_vehicle"
            || mode == "own"
            || mode == "self"
            || mode == "self_vehicle"
    }

    private var isVisitClosed: Bool {
        if isOutcomeRecoveryPending { return false }
        return siteVisitOutcome?.nilIfBlank != nil
            || siteVisitConvertedBookingID?.nilIfBlank != nil
            || siteVisitCancelledAt != nil
            || [
                "cancelled", "canceled", "no_show", "converted_to_booking",
                "not_interested", "postponed", "other"
            ].contains(normalizedStatus.normalizedSiteVisitValue)
    }

    private var displayDateTime: String {
        let rawDate = detail?.proposedSiteVisit?.scheduledDate?.nilIfBlank
            ?? detail?.scheduledDate?.nilIfBlank
            ?? visit.scheduledDate?.nilIfBlank
        let date = rawDate.map { SiteVisitDateFormatter.displayDate($0) } ?? "—"
        let rawTime = detail?.proposedSiteVisit?.scheduledTime?.nilIfBlank
            ?? detail?.scheduledTime?.nilIfBlank
            ?? visit.scheduledStartTime?.nilIfBlank
        let time = rawTime.map { SiteVisitDateFormatter.displayTime($0) } ?? ""
        return [date, time].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private var terminalStepTitle: String? {
        switch normalizedStatus.normalizedSiteVisitValue {
        case "postponed": "POSTPONED"
        case "cancelled", "canceled", "no_show": "CANCELLED"
        default: nil
        }
    }

    /// Android parity (SvStatusStepper): the return trip and Consulting stay on Fleet.
    private var stepItems: [(title: String, icon: String)] {
        if isOwnVehicle {
            return [
                ("SCHEDULED", "checkmark"),
                ("ON SITE", "building.2.fill"),
                ("DONE", "checkmark.circle.fill")
            ]
        }
        return [
            ("SCHEDULED", "checkmark"),
            ("ASSIGNED", "car.fill"),
            ("REACHED CP", "mappin"),
            ("PICKED FROM CP", "house.fill"),
            ("ON SITE", "building.2.fill"),
            ("DONE", "checkmark.circle.fill")
        ]
    }

    private var displayedStepItems: [(title: String, icon: String)] {
        guard let terminalStepTitle else { return stepItems }
        let reachedCount = min(max(currentStepIndex + 1, 1), max(stepItems.count - 1, 1))
        return Array(stepItems.prefix(reachedCount)) + [(terminalStepTitle, "xmark.circle.fill")]
    }

    private var displayedCurrentStepIndex: Int {
        terminalStepTitle == nil ? currentStepIndex : displayedStepItems.count - 1
    }

    private var currentStepIndex: Int {
        SvStatusStepper.index(
            legacyCabIndex: legacyCabStepIndex,
            completed: siteVisitOutcome?.nilIfBlank != nil || siteVisitConvertedBookingID?.nilIfBlank != nil,
            onSite: SvStatusStepper.isOnSite(status: serverSiteVisitStatus ?? normalizedStatus, qrScannedIn: isQrScannedIn),
            ownVehicle: isOwnVehicle
        )
    }

    /// The old 9-node cab index (0 Scheduled … 8 Done) from the status and the
    /// travel-desk stamps; SvStatusStepper maps it onto the new stepper.
    private var legacyCabStepIndex: Int {
        let proposed = detail?.proposedSiteVisit
        var cabIndex: Int
        switch normalizedStatus {
        case "completed", "complete", "done", "closed":
            cabIndex = 8
        case "dropped":
            cabIndex = 7
        case "picked_from_site":
            cabIndex = 6
        case "consulting", "on_counselling":
            cabIndex = 5
        case "on_site", "arrived", "site_reached":
            cabIndex = 4
        case "picked_up":
            cabIndex = 3
        case "client_started", "started", "client_departure", "departed":
            cabIndex = 3
        case "assigned":
            cabIndex = 1
        default:
            cabIndex = 0
        }

        if proposed?.travelDeskEndedAt != nil {
            cabIndex = max(cabIndex, 7)
        }
        if proposed?.travelDeskPickedFromSiteAt != nil {
            cabIndex = max(cabIndex, 6)
        }
        if proposed?.travelDeskOnSiteAt != nil {
            cabIndex = max(cabIndex, 4)
        }
        if proposed?.travelDeskStartedAt != nil {
            cabIndex = max(cabIndex, 3)
        }
        if proposed?.travelDeskArrivedAt != nil {
            cabIndex = max(cabIndex, 2)
        }
        if cabIndex == 0 && (proposed?.vehicleId?.nilIfBlank != nil || proposed?.travelAgencyId?.nilIfBlank != nil) {
            cabIndex = 1
        }

        return min(cabIndex, 8)
    }

    /// The SV's own status from the loaded detail: what setOutcome checks.
    /// Never the list row's status, which merges travel-desk timestamps (a
    /// dropped agency trip reads "completed" while the SV is "scheduled").
    private var serverSiteVisitStatus: String? {
        let raw = (detail?.proposedSiteVisit?.status ?? detail?.status)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
        return raw?.isEmpty == false ? raw : nil
    }

    private var isOutcomeEnabled: Bool {
        guard !isVisitClosed else { return false }
        // Locked until the detail has loaded (or if it failed), so a refused
        // outcome form can't be opened from the merged list status.
        guard let status = serverSiteVisitStatus else { return false }
        // MMS-278: a QR-scanned On Site SV takes the outcome too.
        if isQrScannedIn { return true }
        return [
            "consulting", "on_counselling", "picked_from_site", "dropped",
            "completed", "complete", "done", "closed"
        ].contains(status.normalizedSiteVisitValue)
    }

    /// Android SiteVisitOverviewFragment.canAssignFollowUpCp: a Not Booking (or
    /// postponed) SV without a follow-up CP yet, for its Site Incharge or BDO, or
    /// staff with scanConsulting / cpVisits.assign.
    private var canAssignFollowUpCp: Bool {
        guard detailLoaded else { return false }
        let outcome = (siteVisitOutcome ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard outcome == "follow_up" || outcome == "postponed" else { return false }
        guard detail?.proposedSiteVisit?.followUpClientPlaceVisitId?.nilIfBlank == nil else { return false }
        if authStore.hasPermission("marketing.siteVisits.scanConsulting")
            || authStore.hasPermission("marketing.cpVisits.assign") {
            return true
        }
        guard let me = authStore.currentSession?.user.staffId ?? authStore.currentSession?.user._id else { return false }
        let proposed = detail?.proposedSiteVisit
        return [proposed?.inchargeStaffId, proposed?.bdoStaffId].compactMap { $0?.nilIfBlank }.contains(me)
    }

    /// The client's QR scan moved the SV On Site (MMS-278 counselling flow).
    private var isQrScannedIn: Bool {
        SvCounsellingGate.isQrScannedIn(
            qrScannedAt: detail?.proposedSiteVisit?.qrScannedAt,
            status: serverSiteVisitStatus
        )
    }

    private var counsellingStep: SvCounsellingGate.Step {
        counselling.step(outcomeOpen: isOutcomeEnabled || isFleetOutcomePending, qrScannedIn: isQrScannedIn)
    }

    /// Start Counselling / Outcome belong to this SV's Site Incharge (admin as backup).
    private var isSiteInchargeHere: Bool {
        if authStore.isAdmin { return true }
        guard let me = authStore.currentSession?.user.staffId ?? authStore.currentSession?.user._id,
              let incharge = detail?.proposedSiteVisit?.inchargeStaffId?.nilIfBlank else { return false }
        return me == incharge
    }

    private var isFleetOutcomePending: Bool {
        // completedOffline is a siteVisits field. The linked-CP envelope's top
        // level is the CP, so it is read from the SV list row in that case.
        let completedOffline = detail?.proposedSiteVisit != nil
            ? visit.completedOffline
            : (detail?.completedOffline ?? visit.completedOffline)
        return completedOffline == true && siteVisitOutcome?.nilIfBlank == nil
    }

    private var isOutcomeRecoveryPending: Bool {
        guard siteVisitOutcome?.nilIfBlank == nil,
              siteVisitConvertedBookingID?.nilIfBlank == nil,
              siteVisitCancelledAt == nil else { return false }
        return isFleetOutcomePending || ["completed", "complete", "done", "closed"]
            .contains(normalizedStatus.normalizedSiteVisitValue)
    }

    // For a CP-linked SV the detail envelope's top level is the linked CP
    // (outcome converted_to_site_visit, its own convertedBookingId and
    // cancelledAt). When proposedSiteVisit is present read ONLY the SV's own
    // fields, or an empty SV outcome falls through to the CP's and the SV
    // reads as already completed (Android SiteVisitOverviewFragment parity).
    private var siteVisitOutcome: String? {
        if let sv = detail?.proposedSiteVisit { return sv.outcome?.nilIfBlank }
        return detail?.outcome?.nilIfBlank ?? visit.outcome?.nilIfBlank
    }

    private var siteVisitConvertedBookingID: String? {
        if let sv = detail?.proposedSiteVisit { return sv.convertedBookingId?.nilIfBlank }
        return detail?.convertedBookingId?.nilIfBlank ?? visit.convertedBookingId?.nilIfBlank
    }

    private var siteVisitCancelledAt: Int64? {
        if let sv = detail?.proposedSiteVisit { return sv.cancelledAt }
        return detail?.cancelledAt
    }

    private var recordedOutcomeValue: String? {
        if let outcome = siteVisitOutcome?.nilIfBlank {
            return outcome
        }
        if siteVisitConvertedBookingID?.nilIfBlank != nil {
            return "converted_to_booking"
        }
        if siteVisitCancelledAt != nil {
            return "cancelled"
        }
        return normalizedStatus.nilIfBlank
    }

    private var recordedOutcomeDetail: String? {
        if let reasons = detail?.postponeReasons?.compactMap(\.nilIfBlank), !reasons.isEmpty {
            return reasons.joined(separator: ", ")
        }
        return detail?.clientNoShowReason?.nilIfBlank
    }

    private var recordedOutcomePresentation: (title: String, tint: Color) {
        switch recordedOutcomeValue?.normalizedSiteVisitValue {
        case "converted_to_booking", "converted", "booked":
            return ("Converted as Booking", Color(hex: 0x067647))
        case "not_interested":
            return ("Client Not Interested", Color(hex: 0xB42318))
        case "follow_up", "followup", "postponed":
            return ("Not Booking", Color(hex: 0xB54708))
        case "cancelled", "canceled":
            return ("Site Visit Cancelled", Color.appSecondaryText)
        case "no_show":
            return ("Client No-show", Color.appSecondaryText)
        case "other":
            return ("Other", Color.appPrimaryText)
        default:
            return ("Outcome recorded", Color.appPrimaryText)
        }
    }

    private var canPostponeVisit: Bool {
        guard authStore.hasPermission("marketing.siteVisits.edit"), !isVisitClosed else { return false }
        let status = normalizedStatus.normalizedSiteVisitValue
        return ![
            "consulting", "on_counselling", "picked_from_site", "dropped",
            "completed", "complete", "done", "closed", "cancelled", "canceled", "no_show"
        ].contains(status)
    }

    /// From the client's arrival onward a site visit can't be cancelled (Android parity).
    private var isClientOnSiteOrLater: Bool {
        ["on_site", "consulting", "on_counselling", "picked_from_site", "dropped"]
            .contains(normalizedStatus.normalizedSiteVisitValue)
    }

    private var canCancelVisit: Bool {
        guard authStore.hasPermission("marketing.siteVisits.cancel") else { return false }
        let status = normalizedStatus.normalizedSiteVisitValue
        return ![
            "completed", "complete", "done", "closed",
            "cancelled", "canceled", "no_show", "postponed"
        ].contains(status)
    }
}

private struct CancelSiteVisitSheet: View {
    let siteVisitID: String
    let onCancelled: () -> Void

    @Environment(AuthStore.self) private var authStore
    @Environment(\.dismiss) private var dismiss
    @State private var reason = ""
    @State private var isSaving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label(
                        "This stops the active site visit and keeps its history for reporting.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.footnote)
                    .foregroundStyle(Color(hex: 0xB42318))
                }

                Section("Reason (optional)") {
                    TextField("Why is this site visit being cancelled?", text: $reason, axis: .vertical)
                        .lineLimit(3...5)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Cancel Site Visit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Keep Visit") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Cancel Visit", role: .destructive) {
                        Task { await cancel() }
                    }
                    .disabled(isSaving)
                }
            }
            .interactiveDismissDisabled(isSaving)
        }
    }

    @MainActor
    private func cancel() async {
        guard let token = authStore.currentSession?.token else {
            errorMessage = "Please sign in again."
            return
        }
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            try await MarketingConvexAPIService.cancelSiteVisit(
                token: token,
                request: CancelSiteVisitRequest(id: siteVisitID, reason: reason.nilIfBlank)
            )
            onCancelled()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct PostponeSiteVisitSheet: View {
    let siteVisitID: String
    let onSaved: () -> Void

    @Environment(AuthStore.self) private var authStore
    @Environment(\.dismiss) private var dismiss
    @State private var scheduledAt = Date()
    @State private var reason = ""
    @State private var isSaving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("New schedule") {
                    DatePicker(
                        "Date & time",
                        selection: $scheduledAt,
                        in: Date()...,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                }
                Section("Reason (optional)") {
                    TextField("Why is this SV being postponed?", text: $reason, axis: .vertical)
                        .lineLimit(2...4)
                }
                if let errorMessage {
                    Section { Text(errorMessage).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Postpone SV")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Saving..." : "Postpone") { Task { await save() } }
                        .disabled(isSaving)
                }
            }
            .interactiveDismissDisabled(isSaving)
        }
    }

    @MainActor
    private func save() async {
        guard let token = authStore.currentSession?.token else { return }
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            let timeFormatter = CachedDateFormatters.formatter("HH:mm", posix: true)
            try await MarketingConvexAPIService.postponeSiteVisit(
                token: token,
                request: PostponeSiteVisitRequest(
                    id: siteVisitID,
                    scheduledDate: AppModuleFormatters.ymd.string(from: scheduledAt),
                    scheduledTime: timeFormatter.string(from: scheduledAt),
                    reason: reason.nilIfBlank
                )
            )
            onSaved()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private enum SiteVisitOverviewOutcome: String, Identifiable {
    case booking = "converted_to_booking"
    case notInterested = "not_interested"
    // Was "postponed" — Android's SV outcome validator only accepts follow_up.
    case followUp = "follow_up"
    case other

    var id: String { rawValue }
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var normalizedSiteVisitValue: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
    }
}

private extension CpVisitStaff {
    var displayName: String? {
        name?.nilIfBlank ?? staffName?.nilIfBlank ?? staffCode?.nilIfBlank
    }
}

private extension AuthUser {
    var siteVisitListDisplayName: String {
        (name?.nilIfBlank ?? employeeId?.nilIfBlank ?? staffId?.nilIfBlank ?? "—").uppercased()
    }
}

#Preview {
    NavigationStack {
        SiteVisitsListView()
    }
    .environment(AuthStore())
}

private struct CreateSiteVisitSheet: View {
    @Environment(AuthStore.self) private var authStore
    @Environment(\.dismiss) private var dismiss

    private enum Routing: String, CaseIterable, Identifiable {
        case direct = "direct_sv"
        case sameArea = "same_area"
        case outstation = "out_of_station"
        case immediate = "immediate_pickup"
        var id: String { rawValue }
        var title: String {
            switch self { case .direct: "Direct SV"; case .sameArea: "Same Area"; case .outstation: "Outstation"; case .immediate: "Immediate SV" }
        }
        var detail: String {
            switch self {
            case .direct: "Client travels directly; no confirmation handoff"
            case .sameArea: "Field staff verifies the client before the visit"
            case .outstation, .immediate: "Requires GM verification"
            }
        }
    }

    private enum StaffField: String, Identifiable {
        case lmo = "LMO", bdo = "BDO", incharge = "Site Incharge", field = "Field Staff"
        case hod = "HOD", avp = "AVP", gm = "GM", senior = "Senior Manager"
        var id: String { rawValue }
    }

    private struct Visitor: Identifiable {
        let id = UUID()
        var name = ""
        var relation = ""
        var age = ""
        var isVeg = true
    }

    let onCreated: () -> Void
    /// MMS-328 (additive): My Work's SV outcome takes back the created visit
    /// (or GM handoff); called just before `onCreated`. Nil everywhere else.
    var onCreatedVisit: ((CreateSiteVisitResponse) -> Void)? = nil

    init(onCreated: @escaping () -> Void, onCreatedVisit: ((CreateSiteVisitResponse) -> Void)? = nil) {
        self.onCreated = onCreated
        self.onCreatedVisit = onCreatedVisit
    }

    @State private var requestId = UUID().uuidString
    @State private var requestFingerprint: Data?
    @State private var previousPhone = ""
    @State private var routing: Routing?
    @State private var origin = "telecaller"
    @State private var phone = ""
    @State private var clientName = ""
    @State private var leadMatches: [TelecallerLeadSearchData] = []
    @State private var selectedLead: TelecallerLeadSearchData?
    @State private var projects: [MarketingProject] = []
    @State private var selectedProject: MarketingProject?
    @State private var staff: [ConvexStaffListItem] = []
    @State private var selectedStaff: [StaffField: ConvexStaffListItem] = [:]
    @State private var activeStaffField: StaffField?
    @State private var showProjectPicker = false
    @State private var scheduledAt = Date().addingTimeInterval(3600)
    @State private var pickupAt = Date().addingTimeInterval(1800)
    @State private var travelMode = "cab"
    @State private var pickupAddress = ""
    @State private var pickupPin: CpMapPinResult?
    @State private var showMapPicker = false
    @State private var visitors: [Visitor] = []
    @State private var notes = ""
    @State private var isLoadingOptions = true
    @State private var isSearchingLead = false
    @State private var isSubmitting = false
    @State private var optionsFailed = false
    @State private var lookupFailed = false
    @State private var errorMessage: String?

    private var digits: String { String(phone.filter(\.isNumber).suffix(10)) }
    private var requiresPickup: Bool { routing != nil && routing != .direct }
    private var activeStaffItems: [ConvexStaffListItem] {
        guard let field = activeStaffField else { return [] }
        // Each level must sit above the one before it (server: incharge → HOD →
        // senior manager → GM → AVP, else 403 "X is not reporting to selected
        // Y"). Offer only people on that line, walked as the server walks it.
        switch field {
        case .lmo, .bdo: return staff.filter(isEligibleLmo)
        case .incharge, .field: return staff.filter(isSalesMarketing)
        case .hod: return staff.filter { SiteVisitStaffRules.isActive($0.status) && reportsUp(from: selectedStaff[.incharge], to: $0) }
        case .senior: return staff.filter { isSalesMarketing($0) && reportsUp(from: selectedStaff[.hod], to: $0) }
        case .gm: return staff.filter { isSalesMarketing($0) && reportsUp(from: selectedStaff[.senior], to: $0) }
        case .avp: return staff.filter { isSalesMarketing($0) && reportsUp(from: selectedStaff[.gm], to: $0) }
        }
    }

    /// Ids above `from` on its reporting line, or nil when it can't be followed
    /// here (no manager recorded, which the server accepts as anything, or the
    /// line leaves the active list): then nobody is filtered out.
    private func managersAbove(_ from: ConvexStaffListItem) -> Set<String>? {
        guard var cursor = from.reportingTo?.nilIfBlank else { return nil }
        let byId = Dictionary(staff.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var above: Set<String> = []
        while above.insert(cursor).inserted {
            guard let manager = byId[cursor] else { return nil }
            guard let next = manager.reportingTo?.nilIfBlank else { break }
            cursor = next
        }
        return above
    }

    private func reportsUp(from: ConvexStaffListItem?, to candidate: ConvexStaffListItem) -> Bool {
        guard let from else { return true }
        return managersAbove(from)?.contains(candidate.id) ?? true
    }

    /// A changed level can strand the ones above it: clear those so the form never submits a refused chain.
    private func dropBrokenChain() {
        let order: [StaffField] = [.incharge, .hod, .senior, .gm, .avp]
        for (below, above) in zip(order, order.dropFirst()) {
            if let picked = selectedStaff[above], !reportsUp(from: selectedStaff[below], to: picked) {
                selectedStaff[above] = nil
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                        if optionsFailed {
                            Button("Retry projects and staff", systemImage: "arrow.clockwise") { Task { await loadOptions() } }
                                .disabled(isLoadingOptions || isSubmitting)
                        }
                        if lookupFailed && digits.count == 10 {
                            Button("Retry client lookup", systemImage: "arrow.clockwise") { Task { await searchLead(phone: digits) } }
                                .disabled(isSearchingLead || isSubmitting)
                        }
                    }
                }

                Section("SV Type") {
                    Picker("SV Type *", selection: $routing) {
                        Text("Select SV type").tag(Routing?.none)
                        ForEach(Routing.allCases) { item in Text(item.title).tag(Optional(item)) }
                    }
                    if let routing { Text(routing.detail).font(.caption).foregroundStyle(.secondary) }
                }

                Section("Client Details") {
                    TextField("Client phone number *", text: $phone)
                        .keyboardType(.phonePad)
                    if isSearchingLead { ProgressView("Looking up client...") }
                    if !leadMatches.isEmpty {
                        Picker("Linked lead *", selection: $selectedLead) {
                            ForEach(leadMatches) { lead in
                                Text("\(lead.displayName) · \(lead.mobileNumber ?? digits)").tag(Optional(lead))
                            }
                        }
                    } else if digits.count == 10 && !isSearchingLead {
                        TextField("New client's full name *", text: $clientName)
                            .textInputAutocapitalization(.words)
                        Text("No lead found. The backend will create and link the client safely.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section("Visit Details") {
                    selectionButton("Project *", selectedProject?.name, systemImage: "building.2") { showProjectPicker = true }
                    Picker("Origin", selection: $origin) {
                        Text("Calls").tag("telecaller")
                        Text("Walk-in").tag("walk_in")
                        Text("Campaign").tag("campaign")
                        Text("Referral").tag("referral")
                        Text("Client place visit").tag("client_place_visit")
                    }
                    DatePicker("Scheduled *", selection: $scheduledAt, in: Date()...)
                    if requiresPickup {
                        DatePicker("Pickup time *", selection: $pickupAt, displayedComponents: .hourAndMinute)
                    }
                    Picker("Client travel", selection: $travelMode) {
                        Text("Cab required").tag("cab")
                        Text("Own vehicle").tag("own_vehicle")
                    }
                    .disabled(routing == .direct)
                }

                Section("Assignments") {
                    staffButton(.lmo)
                    staffButton(.bdo)
                    staffButton(.incharge)
                    if routing == .sameArea { staffButton(.field) }
                    staffButton(.hod)
                    staffButton(.avp)
                    staffButton(.gm)
                    staffButton(.senior)
                }

                Section("Pickup Location") {
                    TextField("Pickup address *", text: $pickupAddress, axis: .vertical)
                        .lineLimit(2...5)
                    Button {
                        showMapPicker = true
                    } label: {
                        Label(pickupPin == nil ? "Set pickup pin on map" : "Change pickup pin", systemImage: "map")
                    }
                    if let pin = pickupPin {
                        Text(String(format: "Pinned: %.5f, %.5f", pin.latitude, pin.longitude))
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("A precise map pin is required.").font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section("Visitors") {
                    Stepper("Number of visitors: \(visitors.count)", value: visitorCountBinding, in: 0...10)
                    ForEach($visitors) { $visitor in
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Visitor \((visitors.firstIndex { $0.id == visitor.id } ?? 0) + 1)").font(.subheadline.weight(.semibold))
                            TextField("Name", text: $visitor.name)
                            TextField("Relation", text: $visitor.relation)
                            TextField("Age", text: $visitor.age).keyboardType(.numberPad)
                            Toggle("Vegetarian", isOn: $visitor.isVeg)
                        }
                        .padding(.vertical, 4)
                    }
                    TextField("Notes", text: $notes, axis: .vertical).lineLimit(2...5)
                }
            }
            .navigationTitle("Schedule Site Visit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(isSubmitting) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSubmitting ? "Scheduling..." : "Schedule") { Task { await submit() } }
                        .fontWeight(.semibold)
                        .disabled(isSubmitting || isLoadingOptions || isSearchingLead)
                }
            }
            .task { await loadOptions() }
            .task(id: digits) {
                let requestedPhone = digits
                if previousPhone != requestedPhone {
                    if previousPhone.count == 10 {
                        clientName = ""; pickupAddress = ""; pickupPin = nil
                    }
                    previousPhone = requestedPhone
                    leadMatches = []; selectedLead = nil
                }
                lookupFailed = false
                if !optionsFailed { errorMessage = nil }
                isSearchingLead = requestedPhone.count == 10
                guard requestedPhone.count == 10 else { return }
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                await searchLead(phone: requestedPhone)
            }
            .onChange(of: routing) { _, newValue in
                if !optionsFailed && !lookupFailed { errorMessage = nil }
                if newValue == .direct { travelMode = "own_vehicle" }
                if newValue != .sameArea { selectedStaff[.field] = nil }
            }
            .onChange(of: selectedLead) { _, lead in applyLead(lead) }
            .sheet(isPresented: $showProjectPicker) {
                NativeSearchableSelectionSheet(
                    title: "Select Project", prompt: "Search projects", items: projects,
                    selectedId: selectedProject?.id,
                    searchText: { [$0.name, $0.location].compactMap { $0 }.joined(separator: " ") },
                    rowContent: { project, selected in selectionRow(project.name ?? "Unnamed project", project.location, selected) },
                    onSelect: { selectedProject = $0; showProjectPicker = false }
                ).appLibraryNativeSheet([.medium, .large])
            }
            .sheet(item: $activeStaffField) { field in
                NativeSearchableSelectionSheet(
                    title: "Select \(field.rawValue)", prompt: "Search staff", items: activeStaffItems,
                    selectedId: selectedStaff[field]?.id,
                    searchText: { [$0.displayName, $0.employeeId, $0.designation, $0.phone].compactMap { $0 }.joined(separator: " ") },
                    rowContent: { item, selected in selectionRow(item.displayName, item.subtitle, selected) },
                    onSelect: { selectedStaff[field] = $0; dropBrokenChain(); activeStaffField = nil }
                ).appLibraryNativeSheet([.medium, .large])
            }
            .sheet(isPresented: $showMapPicker) {
                CpMapPinPicker(
                    initialCoordinate: pickupPin.map {
                        CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                    },
                    initialAddress: pickupAddress,
                    onSelect: { result in
                        pickupPin = result
                        if !result.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { pickupAddress = result.address }
                        showMapPicker = false
                    }
                )
            }
        }
    }

    private var visitorCountBinding: Binding<Int> {
        Binding(get: { visitors.count }, set: { count in
            while visitors.count < count { visitors.append(Visitor()) }
            if visitors.count > count { visitors.removeLast(visitors.count - count) }
        })
    }

    @ViewBuilder private func selectionButton(_ title: String, _ value: String?, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack { Label(title, systemImage: systemImage); Spacer(); Text(value ?? "Select").foregroundStyle(value == nil ? .secondary : .primary); Image(systemName: "chevron.right").foregroundStyle(.tertiary) }
        }.buttonStyle(.plain)
    }

    private func staffButton(_ field: StaffField) -> some View {
        selectionButton(field.rawValue + " *", selectedStaff[field]?.displayName, systemImage: "person") { activeStaffField = field }
    }

    private func selectionRow(_ title: String, _ subtitle: String?, _ selected: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) { Text(title); if let subtitle, !subtitle.isEmpty { Text(subtitle).font(.caption).foregroundStyle(.secondary) } }
            Spacer()
            if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color(hex: 0x0B61CA)) }
        }
    }

    private func loadOptions() async {
        guard !isSubmitting else { return }
        guard let token = authStore.currentSession?.token else { errorMessage = "Session expired. Please sign in again."; return }
        isLoadingOptions = true
        optionsFailed = false
        errorMessage = nil
        defer { isLoadingOptions = false }
        do {
            async let projectRequest = projects.isEmpty ? MarketingConvexAPIService.getMarketingProjects(token: token) : projects
            async let staffRequest = staff.isEmpty ? HRConvexAPIService.listAllStaff(token: token, status: "active") : staff
            projects = try await projectRequest
            let loadedStaff = try await staffRequest
            staff = loadedStaff.filter { SiteVisitStaffRules.isActive($0.status) }
            guard !projects.isEmpty else { throw MarketingAPIError.server("No projects are available.") }
            guard !staff.isEmpty else { throw MarketingAPIError.server("No active staff are available.") }
        } catch is CancellationError {
            return
        } catch {
            optionsFailed = true
            errorMessage = friendlyError(error)
        }
    }

    private func searchLead(phone: String) async {
        guard let token = authStore.currentSession?.token else { return }
        isSearchingLead = true
        defer {
            if !Task.isCancelled && SiteVisitDraftPolicy.lookupMatches(requestedPhone: phone, currentPhone: digits) {
                isSearchingLead = false
            }
        }
        do {
            let matches = try await MarketingConvexAPIService.searchTelecallerLeadsByPhone(token: token, phone: phone)
            try Task.checkCancellation()
            guard SiteVisitDraftPolicy.lookupMatches(requestedPhone: phone, currentPhone: digits) else { return }
            leadMatches = matches
            selectedLead = leadMatches.first
            lookupFailed = false
            if !optionsFailed { errorMessage = nil }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, SiteVisitDraftPolicy.lookupMatches(requestedPhone: phone, currentPhone: digits) else { return }
            lookupFailed = true
            errorMessage = friendlyError(error)
        }
    }

    private func applyLead(_ lead: TelecallerLeadSearchData?) {
        guard let lead else { return }
        clientName = lead.contactName ?? ""
        if let id = lead.projectId, selectedProject == nil { selectedProject = projects.first { $0.id == id } }
        if let id = lead.assignedToStaffId, selectedStaff[.lmo] == nil { selectedStaff[.lmo] = staff.first { $0.id == id && isEligibleLmo($0) } }
        if pickupAddress.isEmpty { pickupAddress = lead.suggestedVisitAddress ?? lead.locationPreferred ?? "" }
        if let lat = lead.suggestedVisitLat, let lng = lead.suggestedVisitLng {
            pickupPin = CpMapPinResult(latitude: lat, longitude: lng, address: pickupAddress)
        }
        if visitors.isEmpty, let name = lead.contactName?.nilIfBlank {
            visitors = [Visitor(name: name, relation: "Self")]
        }
    }

    private func submit() async {
        guard !isSubmitting && !isSearchingLead else { return }
        guard let token = authStore.currentSession?.token else { errorMessage = "Session expired. Please sign in again."; return }
        guard var request = validatedRequest() else { return }
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }
        do {
            let fingerprint = try SiteVisitDraftPolicy.fingerprint(encodedRequest: JSONEncoder().encode(request))
            if requestFingerprint != fingerprint {
                requestId = UUID().uuidString
                requestFingerprint = fingerprint
            }
            request.requestId = requestId
            let response = try await MarketingConvexAPIService.createSiteVisit(token: token, request: request)
            try validateCreatedVisit(response, routing: request.routing)
            requestId = UUID().uuidString
            requestFingerprint = nil
            onCreatedVisit?(response)
            onCreated()
            dismiss()
        } catch {
            errorMessage = friendlyError(error)
        }
    }

    private func validateCreatedVisit(_ response: CreateSiteVisitResponse, routing: String) throws {
        func require(_ value: String?, _ message: String) throws {
            guard value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
                throw MarketingAPIError.server(message)
            }
        }
        switch routing {
        case "direct_sv":
            try require(response.siteVisitId, "The server did not return the created Site Visit. Please retry.")
        case "same_area":
            try require(response.siteVisitId, "The server did not return the linked Site Visit. Please retry.")
            try require(response.clientPlaceVisitId, "The server did not return the Same Area verification CP. Please retry.")
        case "out_of_station", "immediate_pickup":
            try require(response.handoffId, "The server did not return the pending GM handoff. Please retry.")
        default:
            throw MarketingAPIError.server("Unsupported Site Visit route.")
        }
    }

    private func validatedRequest() -> CreateSiteVisitRequest? {
        func fail(_ message: String) -> CreateSiteVisitRequest? { errorMessage = message; return nil }
        guard let routing else { return fail("Select SV type.") }
        guard digits.count == 10 else { return fail("Enter the client's 10-digit phone number.") }
        guard selectedLead != nil || !clientName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return fail("Enter the new client's full name.") }
        guard let project = selectedProject else { return fail("Select a project.") }
        guard scheduledAt >= Date() else { return fail("Scheduled date/time cannot be in the past.") }
        if routing == .immediate, !Calendar.current.isDateInToday(scheduledAt) { return fail("Immediate SV must be scheduled for today.") }
        if requiresPickup {
            let pickupClock = Calendar.current.dateComponents([.hour, .minute], from: pickupAt)
            guard let pickupOnVisitDay = Calendar.current.date(
                bySettingHour: pickupClock.hour ?? 0,
                minute: pickupClock.minute ?? 0,
                second: 0,
                of: scheduledAt
            ) else { return fail("Select a valid pickup time.") }
            if pickupOnVisitDay < Date() { return fail("Pickup date/time cannot be in the past.") }
            if pickupOnVisitDay > scheduledAt { return fail("Pickup time can't be after the scheduled site time.") }
        }
        guard let lmo = selectedStaff[.lmo], let bdo = selectedStaff[.bdo], let incharge = selectedStaff[.incharge] else { return fail("Select LMO, BDO, and Site Incharge.") }
        if routing == .sameArea, selectedStaff[.field] == nil { return fail("Select the Same Area verification staff.") }
        guard let hod = selectedStaff[.hod], let avp = selectedStaff[.avp], let gm = selectedStaff[.gm], let senior = selectedStaff[.senior] else { return fail("Complete all required reporting assignments.") }
        guard SiteVisitDraftPolicy.hasRequiredVisitor(routing: routing.rawValue, names: visitors.map(\.name)) else {
            return fail("Add at least one visitor's name.")
        }
        let address = pickupAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return fail("Enter the pickup address.") }
        guard let pin = pickupPin else { return fail("Set the client pickup location on the map.") }
        guard SiteVisitDraftPolicy.usableCoordinates(latitude: pin.latitude, longitude: pin.longitude)
        else { return fail("Select a valid pickup location on the map.") }
        let dateFormatter = DateFormatter(); dateFormatter.locale = Locale(identifier: "en_US_POSIX"); dateFormatter.dateFormat = "yyyy-MM-dd"
        let timeFormatter = DateFormatter(); timeFormatter.locale = Locale(identifier: "en_US_POSIX"); timeFormatter.dateFormat = "HH:mm"
        let attendeeRequests = visitors.map { SiteVisitAttendeeRequest(name: $0.name.nilIfBlank, relation: $0.relation.nilIfBlank, age: $0.age.nilIfBlank, isVeg: $0.isVeg) }
        let identity = SiteVisitDraftPolicy.leadIdentity(id: selectedLead?.id, coreLeadId: selectedLead?.coreLeadId)
        return CreateSiteVisitRequest(
            requestId: requestId, routing: routing.rawValue, origin: origin,
            leadId: identity.leadId, clientName: selectedLead == nil ? clientName.nilIfBlank : nil,
            mobileNumber: digits, projectId: project.id,
            scheduledDate: dateFormatter.string(from: scheduledAt), scheduledTime: timeFormatter.string(from: scheduledAt),
            pickupTime: requiresPickup ? timeFormatter.string(from: pickupAt) : nil,
            travelMode: routing == .direct ? "own_vehicle" : travelMode,
            telecallerId: lmo.id, bdoStaffId: bdo.id, inchargeStaffId: incharge.id,
            fieldStaffId: selectedStaff[.field]?.id, hodStaffId: hod.id, avpStaffId: avp.id,
            gmStaffId: gm.id, seniorManagerStaffId: senior.id,
            pickupAddress: address, pickupLat: pin.latitude, pickupLng: pin.longitude,
            pickupGoogleMapsLink: pin.googleMapsLink,
            expectedAttendeeCount: attendeeRequests.isEmpty ? nil : attendeeRequests.count,
            attendees: attendeeRequests.isEmpty ? nil : attendeeRequests,
            notes: notes.nilIfBlank, coreLeadId: identity.coreLeadId
        )
    }

    private func isSalesMarketing(_ item: ConvexStaffListItem) -> Bool {
        SiteVisitStaffRules.salesMarketing(status: item.status, department: item.department, designation: item.designation, role: item.role)
    }

    private func isEligibleLmo(_ item: ConvexStaffListItem) -> Bool {
        SiteVisitStaffRules.lmoOrBdo(status: item.status, department: item.department, designation: item.designation)
    }

    private func friendlyError(_ error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return "No network. Check your connection and try again."
            case .timedOut: return "The server took too long to respond. Please retry."
            default: break
            }
        }
        let message = error.localizedDescription
            .replacingOccurrences(of: "Uncaught Error: ", with: "")
            .split(separator: "\n").first.map(String.init) ?? ""
        return message.isEmpty ? "Couldn't schedule site visit. Please try again." : message
    }
}

/// MMS-328 (additive): the unchanged create-site-visit sheet for My Work's SV
/// outcome, reporting the created visit (or GM handoff) back.
struct MyWorkCreateSiteVisitScreen: View {
    let onCreated: () -> Void
    let onCreatedVisit: (CreateSiteVisitResponse) -> Void

    var body: some View {
        CreateSiteVisitSheet(onCreated: onCreated, onCreatedVisit: onCreatedVisit)
    }
}
