import SwiftUI
import MapKit

/// GM review queue for OUT-OF-GEOFENCE CP completions held for approval.
///
/// Mirrors Android `CpApprovalQueueBottomSheet`. Lists the completions awaiting
/// this GM (the server scopes the feed to the resolved approver), each with the
/// client, the field staff, the place + how far out of geofence, the recorded
/// outcome, the staff's reason, and the arrival photo. Approve → the visit
/// completes; Reject (with a remark) → the visit reopens for the same staff.
struct CpApprovalQueueView: View {
    @Environment(AuthStore.self) private var authStore

    /// Whether the server lists CP approvals for this staff member (same rule
    /// as resolveCpApprovalViewScope / Android's canViewQueue). Without it the
    /// queue is always refused ("missing permission marketing.cpApproval.view"),
    /// so entries to this screen are hidden instead of opening onto an error.
    static func canView(_ authStore: AuthStore) -> Bool {
        if authStore.isAdmin { return true }
        if authStore.currentSession?.user.role?.lowercased() == "super-admin" { return true }
        let viewPermissions = [
            "marketing.cpApproval.view",
            "marketing.cpApproval.viewOwn",
            "marketing.cpApproval.viewTeam",
            "marketing.cpApproval.viewAll",
        ]
        if viewPermissions.contains(where: authStore.hasPermission) { return true }
        let canApprove = authStore.hasPermission("marketing.cpApproval.approve")
            || authStore.hasPermission("marketing.cpVisits.approve")
        return canApprove && authStore.hasPermission("marketing.cpVisits.viewCompany")
    }

    @State private var items: [CpApprovalItem] = []
    @State private var isLoading = false
    @State private var hasLoaded = false
    @State private var errorMessage: String?
    @State private var actionErrorMessage: String?
    @State private var busyItemId: String?

    @State private var rejectTarget: CpApprovalItem?
    @State private var rejectRemark = ""
    @State private var routeTarget: CpApprovalItem?
    // Same views as the web CP Approval page: Team (waiting on you, from your
    // team) first, All (every pending completion; only its own GM decides).
    @State private var scope: String?

    private var canViewTeam: Bool { authStore.hasPermission("marketing.cpApproval.viewTeam") }
    private var canViewAll: Bool { authStore.hasPermission("marketing.cpApproval.viewAll") }
    private var canApprove: Bool {
        authStore.hasPermission("marketing.cpApproval.approve") || authStore.hasPermission("marketing.cpVisits.approve")
    }
    private var defaultScope: String? { canViewTeam ? "team" : canViewAll ? "all" : nil }
    private var activeScope: String? { scope ?? defaultScope }

    private var cacheKey: String {
        let staffId = authStore.viewer?.subject ?? authStore.currentSession?.user._id ?? "anonymous"
        return "marketing.cp-approvals.pending.\(staffId).\(activeScope ?? "default")"
    }

    var body: some View {
        ScrollView {
            if canViewTeam && canViewAll {
                Picker("Show", selection: Binding(
                    get: { activeScope ?? "team" },
                    set: { newValue in
                        scope = newValue
                        items = []
                        Task { await load() }
                    }
                )) {
                    Text("Team").tag("team")
                    Text("All").tag("all")
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.top, 12)
            }
            if isLoading && items.isEmpty {
                skeletonList
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
            } else if items.isEmpty {
                emptyState
            } else {
                LazyVStack(spacing: 12) {
                    ForEach(items) { item in
                        CpApprovalCard(
                            item: item,
                            canApprove: canApprove,
                            isBusy: busyItemId == item.id,
                            onViewRoute: { routeTarget = item },
                            onApprove: { Task { await approve(item) } },
                            onReject: {
                                rejectRemark = ""
                                rejectTarget = item
                            }
                        )
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 32)
            }
        }
        .refreshable { await load() }
        .background(Color.appScreenBackground.ignoresSafeArea())
        .navigationTitle("CP / SV Approvals")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.appElevatedSurface, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("CP / SV Approvals")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Color.appPrimaryText)
            }
        }
        .task { if !hasLoaded { await load() } }
        .sheet(item: $routeTarget) { item in
            CpApprovalTripDetailSheet(item: item)
        }
        .alert(rejectTarget?.isClientNotMetSv == true ? "Send back to the field staff" : "Reject & reassign", isPresented: Binding(
            get: { rejectTarget != nil },
            set: { if !$0 { rejectTarget = nil } }
        )) {
            TextField(rejectTarget?.isClientNotMetSv == true ? "Reason for sending back" : "Reason for rejecting", text: $rejectRemark)
            Button("Cancel", role: .cancel) { rejectTarget = nil }
            Button(rejectTarget?.isClientNotMetSv == true ? "Send back" : "Reject", role: .destructive) {
                if let target = rejectTarget {
                    Task { await reject(target, remark: rejectRemark) }
                }
            }
        } message: {
            if rejectTarget?.isClientNotMetSv == true {
                Text("This reopens the CP for \(rejectTarget?.staffName ?? "the staff") to meet the client. The SV stays waiting for confirmation.")
            } else {
                Text("This reopens the visit for \(rejectTarget?.staffName ?? "the staff") with your remark.")
            }
        }
        .floaterAlert($actionErrorMessage)
    }

    private var emptyState: some View {
        VStack(spacing: 0) {
            Image(systemName: "checkmark.seal")
                .font(.system(size: 54, weight: .regular))
                .foregroundStyle(Color.appTertiaryText)
                .padding(.top, 72)
            Text(errorMessage == nil ? "Nothing to Approve" : "Couldn't Load")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.appPrimaryText)
                .padding(.top, 16)
            Text(errorMessage ?? "Out-of-geofence CP and SV cum CP completions waiting on your approval will appear here.")
                .font(.system(size: 13))
                .foregroundStyle(Color.appSecondaryText)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .padding(.horizontal, 32)
                .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
    }

    private var skeletonList: some View {
        VStack(spacing: 12) {
            ForEach(0..<4, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color(hex: 0xE4E7EC))
                    .frame(height: 190)
                    .redacted(reason: .placeholder)
            }
        }
    }

    @MainActor
    private func load() async {
        if items.isEmpty,
           let cached = LocalCache.get(cacheKey, as: [CpApprovalItem].self) {
            items = cached
            hasLoaded = true
        }
        guard let token = authStore.currentSession?.token else {
            if items.isEmpty { errorMessage = "Not signed in." }
            hasLoaded = true
            return
        }
        isLoading = items.isEmpty
        defer { isLoading = false; hasLoaded = true }
        do {
            items = try await MarketingConvexAPIService.getPendingCpApprovals(token: token, scope: activeScope)
            LocalCache.put(cacheKey, items)
            errorMessage = nil
        } catch {
            if items.isEmpty { errorMessage = error.localizedDescription }
        }
    }

    @MainActor
    private func approve(_ item: CpApprovalItem) async {
        guard let token = authStore.currentSession?.token else { return }
        busyItemId = item.id
        defer { busyItemId = nil }
        do {
            try await MarketingConvexAPIService.approveCpCompletion(token: token, id: item.id)
            Floater.shared.success(item.isClientNotMetSv ? "SV confirmed" : "Approved")
            LocalCache.remove(cacheKey)
            await load()
        } catch {
            actionErrorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func reject(_ item: CpApprovalItem, remark: String) async {
        let trimmed = remark.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "A remark is required to reject."
            return
        }
        guard let token = authStore.currentSession?.token else { return }
        rejectTarget = nil
        busyItemId = item.id
        defer { busyItemId = nil }
        do {
            try await MarketingConvexAPIService.rejectCpCompletion(token: token, id: item.id, remark: trimmed)
            Floater.shared.success(item.isClientNotMetSv ? "Sent back to the field staff" : "Rejected & reassigned")
            LocalCache.remove(cacheKey)
            await load()
        } catch {
            actionErrorMessage = error.localizedDescription
        }
    }
}

private struct CpApprovalCard: View {
    let item: CpApprovalItem
    let canApprove: Bool
    let isBusy: Bool
    let onViewRoute: () -> Void
    let onApprove: () -> Void
    let onReject: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.clientName?.blankToNil ?? "Client")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.appPrimaryText)
                    Text(item.staffName?.blankToNil ?? "Field staff")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.appSecondaryText)
                    // Which kind of work this is. It used to sit only in the
                    // small "CP type" fact below, among six others, so a
                    // reviewer could not tell a site visit from a plain CP
                    // without reading the whole card.
                    Text(ApprovalFormatting.kindLabel(item.cpType))
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(ApprovalFormatting.kindTint(item.cpType))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            ApprovalFormatting.kindTint(item.cpType).opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                        .padding(.top, 2)
                }
                Spacer(minLength: 4)
                Text("Pending review")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(hex: 0xB54708))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.adaptiveTint(0xFFFAEB), in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color(hex: 0xFEDF89)))
            }

            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    approvalFact("Date & time", ApprovalFormatting.scheduled(item))
                    approvalFact("CP type", ApprovalFormatting.cpType(item.cpType))
                }
                GridRow {
                    approvalFact("Start time", ApprovalFormatting.epoch(item.startedAt))
                    approvalFact("End time", ApprovalFormatting.epoch(item.completedAt ?? item.requestedAt))
                }
            }

            approvalFact(
                "Distance travelled",
                ApprovalFormatting.distance(item.travelledDistanceMeters)
            )

            // Proof photo on the left, the location / outcome / reason box on
            // the right, side by side; either one alone takes the full width.
            let photoURL = item.photoUrl?.blankToNil.flatMap { URL(string: $0) }
            if !evidenceRows.isEmpty || photoURL != nil {
                HStack(alignment: .top, spacing: 10) {
                    if let photoURL {
                        AsyncImage(url: photoURL) { phase in
                            switch phase {
                            case .success(let image):
                                image.resizable().scaledToFill()
                            case .failure:
                                Color.appFieldBackground.overlay(Image(systemName: "photo").foregroundStyle(Color.appTertiaryText))
                            default:
                                Color.appFieldBackground.overlay(ProgressView())
                            }
                        }
                        .frame(width: 112, height: 112)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .accessibilityLabel("Visit photo")
                    }

                    if !evidenceRows.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(evidenceRows.enumerated()), id: \.offset) { _, row in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.label)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(Color.appSecondaryText)
                                    Text(row.value)
                                        .font(.system(size: 12))
                                        .foregroundStyle(row.label == "Location" ? Color(hex: 0xB54708) : Color.appPrimaryText)
                                        .lineLimit(3)
                                }
                            }
                        }
                        .padding(12)
                        // Same height as the photo beside it, so the pair reads
                        // as one block.
                        .frame(maxWidth: .infinity, minHeight: photoURL == nil ? nil : 112, alignment: .leading)
                        .background(Color.appFieldBackground, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.adaptiveTint(0xEAECF0)))
                    }
                }
            }

            Button(action: onViewRoute) {
                MconnectButtonLabel("View travelled path", systemImage: "map")
            }
            // MMS-289: in-card action = Medium secondary with icon.
            .buttonStyle(.mconnect(.secondary, size: .medium))
            .padding(.top, 8)

            if !canApprove {
                // View-only without the approve permission (as on the web).
                EmptyView()
            } else if item.canDecide == false {
                // Only the completion's own GM can decide; the server refuses
                // anyone else, so show whose turn it is instead of buttons.
                Text("Waiting for \(item.gmName?.blankToNil ?? "the assigned GM") to approve")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.appSecondaryText)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(Color.adaptiveTint(0xF2F4F7), in: RoundedRectangle(cornerRadius: 10))
                    .padding(.top, 12)
            } else {
            HStack(spacing: 8) {
                Button(action: onReject) {
                    Text(item.isClientNotMetSv ? "Send back" : "Reject")
                }
                .buttonStyle(.mconnect(.dangerOutline))
                .disabled(isBusy)

                Button(action: onApprove) {
                    Group {
                        if isBusy {
                            ProgressView().tint(.white)
                        } else {
                            Text(item.isClientNotMetSv ? "Confirm SV" : "Approve")
                        }
                    }
                }
                // MMS-289: main actions are brand blue (user decision).
                .buttonStyle(.mconnect(.primary))
                .disabled(isBusy)
            }
            .padding(.top, 12)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.appSurface)
                .stroke(Color(hex: 0xE4E7EC), lineWidth: 1)
        )
    }

    private func approvalFact(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Color.appSecondaryText)
            Text(value)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.appPrimaryText)
                .lineLimit(2)
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .topLeading)
        .background(Color.appFieldBackground, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.adaptiveTint(0xEAECF0)))
    }

    private var evidenceRows: [(label: String, value: String)] {
        var rows: [(String, String)] = []
        if item.isClientNotMetSv {
            // Client not met on a Same Area SV's CP: the GM confirms the SV or sends it back.
            rows.append(("Waiting for", "Confirm the SV (client not met)"))
            let svDate = [item.svScheduledDate?.blankToNil, item.svScheduledTime?.blankToNil]
                .compactMap { $0 }
                .joined(separator: " ")
            if !svDate.isEmpty { rows.append(("SV on", svDate)) }
            if let place = item.placeName?.blankToNil { rows.append(("Location", place)) }
            if let reason = (item.notes ?? item.staffRemark)?.blankToNil { rows.append(("Staff reason", reason)) }
            return rows
        }
        if let place = placeLine, !place.isEmpty { rows.append(("Location", place)) }
        if let outcome = item.outcome?.blankToNil {
            rows.append(("Outcome", ApprovalFormatting.cpType(outcome)))
        }
        if let remark = item.staffRemark?.blankToNil { rows.append(("Staff reason", remark)) }
        return rows
    }

    private var placeLine: String? {
        let distance = item.distanceMeters.map { meters -> String in
            let label: String
            if meters >= 1000 {
                label = String(format: "%.1f km", meters / 1000)
            } else {
                label = "\(Int(meters.rounded())) m"
            }
            return "\(label) out of geofence"
        }
        return [item.placeName?.blankToNil, distance]
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}

private struct CpApprovalTripDetailSheet: View {
    @Environment(AuthStore.self) private var authStore
    @Environment(\.dismiss) private var dismiss

    let item: CpApprovalItem

    @State private var route: CpApprovalRouteData?
    @State private var roadMatchedTrail: GeoTrackDirectionsClient.RoadMatchedTrail?
    /// GPS trail from the geo service when Convex has none (tracking now lands there).
    @State private var geoServiceTrail: [CLLocationCoordinate2D] = []
    /// Likely road route between start and end when no GPS trail exists at all.
    @State private var estimatedRoad: GeoTrackDirectionsClient.RoadMatchedTrail?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var mapPosition: MapCameraPosition = .automatic

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.clientName?.blankToNil ?? "CP trip details")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(Color.appPrimaryText)
                        Text(item.placeName?.blankToNil ?? item.placeAddress?.blankToNil ?? "Client place")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.appSecondaryText)
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        detail("Visit date", item.scheduledDate ?? "Not recorded")
                        detail("Scheduled time", ApprovalFormatting.clock(item.scheduledTime))
                        detail("Start time", ApprovalFormatting.epoch(item.startedAt))
                        detail("End time", ApprovalFormatting.epoch(item.completedAt ?? item.requestedAt))
                        detail("CP type", ApprovalFormatting.cpType(item.cpType))
                        detail(
                            "Distance travelled",
                            ApprovalFormatting.distance(item.travelledDistanceMeters)
                        )
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.appFieldBackground, in: RoundedRectangle(cornerRadius: 12))

                    Text("Travelled path")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.appPrimaryText)

                    Map(position: $mapPosition) {
                        if let startCoordinate {
                            Annotation("Trip start", coordinate: startCoordinate) {
                                Image(systemName: "play.circle.fill")
                                    .font(.title2)
                                    .foregroundStyle(.green)
                                    .background(Color.appSurface, in: Circle())
                            }
                        }
                        if let endCoordinate {
                            Annotation("Trip end", coordinate: endCoordinate) {
                                Image(systemName: "flag.circle.fill")
                                    .font(.title2)
                                    .foregroundStyle(.red)
                                    .background(Color.appSurface, in: Circle())
                            }
                        }
                        if recordedCoordinates.count >= 2, let roadMatchedTrail {
                            ForEach(Array(roadMatchedTrail.legs.enumerated()), id: \.offset) { _, leg in
                                MapPolyline(coordinates: leg.points)
                                    .stroke(
                                        Color(hex: 0x0B61CA),
                                        style: StrokeStyle(
                                            lineWidth: leg.isRoadMatched ? 6 : 5,
                                            lineCap: .round,
                                            lineJoin: .round
                                        )
                                    )
                            }
                        } else if recordedCoordinates.count >= 2 {
                            MapPolyline(coordinates: recordedCoordinates)
                                .stroke(
                                    Color(hex: 0x0B61CA),
                                    style: StrokeStyle(
                                        lineWidth: 5,
                                        lineCap: .round,
                                        lineJoin: .round
                                    )
                                )
                        } else if let estimatedRoad {
                            ForEach(Array(estimatedRoad.legs.enumerated()), id: \.offset) { _, leg in
                                MapPolyline(coordinates: leg.points)
                                    .stroke(
                                        Color(hex: 0x0B61CA),
                                        style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round, dash: [10, 6])
                                    )
                            }
                        } else if displayCoordinates.count >= 2 {
                            MapPolyline(coordinates: displayCoordinates)
                                .stroke(
                                    Color(hex: 0x0B61CA),
                                    style: StrokeStyle(
                                        lineWidth: 5,
                                        lineCap: .round,
                                        lineJoin: .round
                                    )
                                )
                        }
                    }
                    .frame(height: 280)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .overlay {
                        if isLoading {
                            RoundedRectangle(cornerRadius: 14)
                                .fill(.ultraThinMaterial)
                                .overlay { ProgressView("Loading GPS trail…") }
                        } else if displayCoordinates.isEmpty {
                            RoundedRectangle(cornerRadius: 14)
                                .fill(Color.appFieldBackground)
                                .overlay {
                                    Text(errorMessage ?? "No GPS coordinates were recorded for this trip.")
                                        .font(.system(size: 13))
                                        .foregroundStyle(Color.appSecondaryText)
                                        .multilineTextAlignment(.center)
                                        .padding(24)
                                }
                        }
                    }

                    Text(routeCaption)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.appSecondaryText)
                }
                .padding(16)
            }
            .background(Color.appSurface)
            .navigationTitle("Trip details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .task { await loadRoute() }
    }

    private var recordedCoordinates: [CLLocationCoordinate2D] {
        let convex = route?.routePoints.compactMap { validCoordinate(lat: $0.lat, lng: $0.lng) } ?? []
        return convex.count >= 2 ? convex : geoServiceTrail
    }

    private var startCoordinate: CLLocationCoordinate2D? {
        if recordedCoordinates.count >= 2 { return recordedCoordinates.first }
        return validCoordinate(lat: route?.startLat, lng: route?.startLng)
            ?? validCoordinate(lat: item.startLat, lng: item.startLng)
            ?? recordedCoordinates.first
    }

    private var endCoordinate: CLLocationCoordinate2D? {
        if recordedCoordinates.count >= 2 { return recordedCoordinates.last }
        return validCoordinate(lat: route?.endLat, lng: route?.endLng)
            ?? validCoordinate(lat: item.endLat, lng: item.endLng)
            ?? validCoordinate(lat: item.completionLat, lng: item.completionLng)
            ?? validCoordinate(lat: item.arrivalLat, lng: item.arrivalLng)
            ?? validCoordinate(lat: item.placeLat, lng: item.placeLng)
            ?? recordedCoordinates.last
    }

    private var displayCoordinates: [CLLocationCoordinate2D] {
        if recordedCoordinates.count >= 2 { return recordedCoordinates }
        return [startCoordinate, endCoordinate].compactMap { $0 }.uniquedCoordinates()
    }

    private var routeCaption: String {
        if recordedCoordinates.count >= 2, roadMatchedTrail?.isFullyMatched == true {
            return "Road-matched route based on \(recordedCoordinates.count) recorded GPS points."
        }
        if recordedCoordinates.count >= 2,
           let roadMatchedTrail,
           roadMatchedTrail.matchedLegCount > 0 {
            return "Road-matched route based on \(recordedCoordinates.count) GPS points. Unmatched sections use recorded GPS geometry."
        }
        if recordedCoordinates.count >= 2 {
            return "Recorded GPS trail shown because road matching is unavailable."
        }
        if estimatedRoad != nil {
            return "No GPS trail was recorded for this trip. The dashed line is the likely road route between the trip start and end."
        }
        if displayCoordinates.count >= 2 {
            return "Recorded GPS trail unavailable. Line connects the recorded trip start and end."
        }
        if displayCoordinates.count == 1 { return "Only one trip coordinate was recorded." }
        return errorMessage ?? "No recorded GPS trail is available."
    }

    @ViewBuilder
    private func detail(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 11)).foregroundStyle(Color.appSecondaryText)
            Text(value).font(.system(size: 14, weight: .medium)).foregroundStyle(Color.appPrimaryText)
        }
    }

    @MainActor
    private func loadRoute() async {
        guard let token = authStore.currentSession?.token else {
            errorMessage = "Not signed in."
            isLoading = false
            return
        }
        do {
            let loadedRoute = try await MarketingConvexAPIService.getCpApprovalRoute(token: token, id: item.id)
            route = loadedRoute
        } catch {
            errorMessage = error.localizedDescription
        }
        if (route?.routePoints.compactMap({ validCoordinate(lat: $0.lat, lng: $0.lng) }).count ?? 0) < 2 {
            geoServiceTrail = await loadGeoServiceTrail()
        }
        let trail = recordedCoordinates
        if trail.count >= 2 {
            // More anchors keep a long trip on the roads actually driven.
            roadMatchedTrail = await GeoTrackDirectionsClient().fetchRoadMatchedTrail(
                recordedPoints: trail,
                maxAnchors: 20
            )
        } else if let start = startCoordinate, let end = endCoordinate {
            let estimated = await GeoTrackDirectionsClient().fetchRoadMatchedTrail(
                recordedPoints: [start, end],
                maxAnchors: 2
            )
            estimatedRoad = (estimated?.matchedLegCount ?? 0) > 0 ? estimated : nil
        }
        mapPosition = .automatic
        isLoading = false
    }

    /// The trip's GPS trail from the geo service (api-geo) for the same staff
    /// and time window. Tracking points no longer reach Convex's
    /// locationPoints, so the approval route was empty and the map drew a
    /// straight start-to-end line.
    private func loadGeoServiceTrail() async -> [CLLocationCoordinate2D] {
        guard let staffId = (route?.staffId ?? item.staffId)?.trimmingCharacters(in: .whitespaces),
              !staffId.isEmpty,
              let start = route?.startedAt ?? item.startedAt, start > 0,
              let end = route?.endedAt ?? item.completedAt ?? item.requestedAt, end > start
        else { return [] }
        guard let data = try? await GeoTrackAPIService.shared.sessionRoute(
            staffId: staffId,
            dayStart: Int64(start),
            dayEnd: Int64(end)
        ) else { return [] }
        // Cleaned: stops become one point and spikes go, so neither the drawn
        // trail nor the road matching zig-zags around the visit.
        let points = GeoTrackTrackCleaner.clean(timeline: data.timeline
            .filter { $0.recordedAt >= start && $0.recordedAt <= end }
            .sorted { $0.recordedAt < $1.recordedAt })
            .compactMap { validCoordinate(lat: $0.lat, lng: $0.lng) }
        guard points.count >= 2 else { return [] }
        let stride = max(1, (points.count + 299) / 300)
        return points.enumerated()
            .filter { $0.offset == 0 || $0.offset == points.count - 1 || $0.offset % stride == 0 }
            .map(\.element)
    }

    private func validCoordinate(lat: Double?, lng: Double?) -> CLLocationCoordinate2D? {
        guard let lat, let lng, lat.isFinite, lng.isFinite,
              (-90...90).contains(lat), (-180...180).contains(lng),
              !(lat == 0 && lng == 0) else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }
}

private enum ApprovalFormatting {
    static func scheduled(_ item: CpApprovalItem) -> String {
        [item.scheduledDate?.blankToNil, clock(item.scheduledTime)]
            .compactMap { $0 }
            .filter { $0 != "Not recorded" }
            .joined(separator: " · ")
            .blankToNil ?? "Not recorded"
    }

    /// True when the queued row is site-visit work rather than a plain CP
    /// call. Both live in `clientPlaceVisits`, so the kind is only knowable
    /// from `cpType`.
    static func isSiteVisit(_ value: String?) -> Bool {
        guard let v = value?.blankToNil?.lowercased() else { return false }
        return v == "sv_cum_cp" || v == "site_visit" || v.contains("site visit")
    }

    /// Short label for the card badge. An SV-cum-CP row is called out as both
    /// rather than being flattened into one or the other.
    static func kindLabel(_ value: String?) -> String {
        guard let v = value?.blankToNil?.lowercased() else { return "CP Visit" }
        if v == "sv_cum_cp" || v.contains("sv cum cp") { return "SV cum CP" }
        return isSiteVisit(v) ? "Site Visit" : "CP Visit"
    }

    static func kindTint(_ value: String?) -> Color {
        isSiteVisit(value) ? Color(hex: 0x7A5AF8) : Color(hex: 0x0B61CA)
    }

    static func cpType(_ value: String?) -> String {
        guard let value = value?.blankToNil else { return "Not recorded" }
        return value.replacingOccurrences(of: "_", with: " ").capitalized
    }

    static func clock(_ value: String?) -> String {
        guard let value = value?.blankToNil else { return "Not recorded" }
        for format in ["HH:mm", "HH:mm:ss"] {
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.dateFormat = format
            if let date = parser.date(from: value) {
                let display = DateFormatter()
                display.locale = Locale(identifier: "en_US_POSIX")
                display.dateFormat = "h:mm a"
                return display.string(from: date)
            }
        }
        return value
    }

    static func epoch(_ value: Double?) -> String {
        guard let value, value > 0 else { return "Not recorded" }
        let display = CachedDateFormatters.formatter("dd MMM yyyy, h:mm a")
        return display.string(from: Date(timeIntervalSince1970: value / 1000))
    }

    static func distance(_ meters: Double?) -> String {
        guard let meters, meters.isFinite, meters >= 0 else { return "Not recorded" }
        return meters >= 1000
            ? String(format: "%.1f km", meters / 1000)
            : "\(Int(meters.rounded())) m"
    }
}

private extension Array where Element == CLLocationCoordinate2D {
    func uniquedCoordinates() -> [CLLocationCoordinate2D] {
        reduce(into: []) { result, coordinate in
            guard !result.contains(where: {
                abs($0.latitude - coordinate.latitude) < 0.0000001 &&
                    abs($0.longitude - coordinate.longitude) < 0.0000001
            }) else { return }
            result.append(coordinate)
        }
    }
}

private extension String {
    var blankToNil: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
