import SwiftUI
import UIKit

/// Apps → HR → Lens Enrollment. Lens managers (super admins and the explicit
/// `lens.reenroll` grant), plus legacy `lens.enroll` holders until
/// /api/lens/me is deployed (the server enforces the same rule). Pick a
/// staff member, record the guided head turn, review the auto-captured photos
/// and upload them. Once GET /api/lens/me is deployed, managers also get
/// re-enroll chips, a multi-select (enable / turn off re-enroll) and the
/// request queue.
struct LensEnrollmentView: View {
    @Environment(AuthStore.self) private var authStore
    @State private var lensMe = LensMeStore.shared
    @State private var pendingRequestCount: Int?
    @State private var selecting = false
    @State private var selectedIds: Set<String> = []
    @State private var showRequests = false
    @State private var bulkConfirm: BulkAction?
    @State private var bulkBusy = false
    @State private var items: [LensStaff] = []
    @State private var nextCursor: String?
    @State private var search = ""
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var hasLoaded = false
    @State private var errorMessage: String?
    @State private var selected: LensStaff?
    @State private var savedPhotosOf: LensStaff?

    private enum BulkAction: String, Identifiable {
        case enable, revoke
        var id: String { rawValue }
    }

    /// New manager controls only once /api/lens/me answered (backend deployed),
    /// and only for managers (a legacy `lens.enroll` holder never gets them).
    private var featureOn: Bool {
        lensMe.supported && LensSelfEnrollRules.isManager(
            role: authStore.currentSession?.user.role, permissions: authStore.iamPermissions
        )
    }

    var body: some View {
        List {
            if featureOn && !selecting {
                Button { showRequests = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "tray.full")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(MconnectButtonStyle.primaryColor)
                            .frame(width: 32, height: 32)
                            .background(Color.adaptiveTint(0xEAF4FF), in: Circle())
                        Text(pendingRequestCount.map { "Requests (\($0))" } ?? "Requests")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.appPrimaryText)
                        Text("Re-enroll")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.appSecondaryText)
                        Spacer()
                        if let count = pendingRequestCount, count > 0 {
                            LensChip(text: "\(count) pending", tone: .warning)
                        }
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.appTertiaryText)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.appSurface)
            }
            if !hasLoaded && isLoading {
                ForEach(0..<8, id: \.self) { _ in LensStaffSkeletonRow() }
                    .listRowBackground(Color.appSurface)
            } else if items.isEmpty {
                emptyState
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else {
                ForEach(items) { staff in
                    Button {
                        guard staff.canEnroll else { return }
                        if selecting {
                            if selectedIds.contains(staff.staffId) { selectedIds.remove(staff.staffId) } else { selectedIds.insert(staff.staffId) }
                            return
                        }
                        // Saved photos: Send to Lens, retake one or all, delete.
                        // Close the search keyboard before the camera / photos open.
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        // Saved photos or already in Lens: show what's there first, never straight to the camera.
                        if (staff.savedPhotos ?? 0) > 0 || staff.isEnrolled { savedPhotosOf = staff } else { selected = staff }
                    } label: {
                        LensStaffRow(staff: staff, selected: selecting ? selectedIds.contains(staff.staffId) : nil)
                    }
                    .buttonStyle(.plain)
                    .disabled(!staff.canEnroll)
                    .listRowBackground(Color.appSurface)
                    .onAppear {
                        if staff.id == items.last?.id { Task { await loadMore() } }
                    }
                }
                if isLoadingMore {
                    HStack { Spacer(); ProgressView(); Spacer() }
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.appScreenBackground)
        .navigationTitle("Lens Enrollment")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Name, employee code or phone")
        .refreshable { await reload() }
        .task(id: search) {
            if hasLoaded { try? await Task.sleep(for: .milliseconds(350)) }
            guard !Task.isCancelled else { return }
            await reload()
        }
        .task { await lensMe.refresh(authStore) }
        .toolbar {
            if featureOn {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(selecting ? "Done" : "Select") {
                        selecting.toggle()
                        selectedIds = []
                    }
                    .disabled(bulkBusy)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting && featureOn { bulkBar }
        }
        .mconnectConfirm(
            item: $bulkConfirm,
            title: { $0 == .enable ? "Enable re-enroll (all photos)?" : "Turn off re-enroll?" },
            message: { action in
                let n = selectedIds.count
                let who = n == 1 ? "1 staff member" : "\(n) staff members"
                return action == .enable
                    ? "\(who) get a Home task to retake all their face photos."
                    : "Open re-enrolls for \(who) are closed. Their current photos stay."
            },
            confirmLabel: "Confirm",
            destructive: false,
            systemImage: "arrow.triangle.2.circlepath.camera"
        ) { action in
            Task { await runBulk(action) }
        }
        .sheet(isPresented: $showRequests) {
            NavigationStack {
                LensReenrollRequestsView { Task { await reload() } }
            }
            .environment(authStore)
        }
        .floaterAlert($errorMessage)
        .fullScreenCover(item: $savedPhotosOf) { staff in
            NavigationStack {
                LensCapturesView(staff: staff) { Task { await reload() } }
            }
            .environment(authStore)
        }
        .fullScreenCover(item: $selected) { staff in
            LensEnrollmentFlowView(staff: staff) {
                Task { await reload() }
            }
            .environment(authStore)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "person.crop.circle.badge.questionmark")
                .font(.system(size: 34, weight: .regular))
                .foregroundStyle(Color.appTertiaryText)
            Text(search.isEmpty ? "No staff to show" : "No staff match \"\(search)\"")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.appSecondaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    private func reload() async {
        guard let token = authStore.currentSession?.token else { return }
        isLoading = true
        defer { isLoading = false; hasLoaded = true }
        do {
            let page = try await LensEnrollmentAPIService.staff(token: token, search: search, cursor: nil)
            items = page.items
            nextCursor = page.nextCursor
            pendingRequestCount = page.pendingRequestCount
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadMore() async {
        guard !isLoadingMore, !isLoading, let cursor = nextCursor,
              let token = authStore.currentSession?.token else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let page = try await LensEnrollmentAPIService.staff(token: token, search: search, cursor: cursor)
            let known = Set(items.map(\.id))
            items.append(contentsOf: page.items.filter { !known.contains($0.id) })
            nextCursor = page.nextCursor
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private var bulkBar: some View {
        VStack(spacing: 10) {
            Text(selectedIds.isEmpty ? "Tap staff to select" : "\(selectedIds.count) selected")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.appSecondaryText)
            Button { bulkConfirm = .enable } label: {
                MconnectButtonLabel(bulkBusy ? "Working…" : "Enable re-enroll (all photos)", isLoading: bulkBusy)
            }
            .buttonStyle(.mconnect(.primary))
            .disabled(selectedIds.isEmpty || bulkBusy)
            Button("Turn off re-enroll") { bulkConfirm = .revoke }
                .buttonStyle(.mconnect(.secondary))
                .disabled(selectedIds.isEmpty || bulkBusy)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private func runBulk(_ action: BulkAction) async {
        guard !bulkBusy, let token = authStore.currentSession?.token else { return }
        let ids = items.map(\.staffId).filter { selectedIds.contains($0) } + selectedIds.filter { id in !items.contains { $0.staffId == id } }
        let batches = LensSelfEnrollRules.grantBatches(ids)
        guard !batches.isEmpty else { return }
        bulkBusy = true
        defer { bulkBusy = false }
        do {
            switch action {
            case .enable:
                var granted = 0
                var skipped = 0
                for batch in batches {
                    let result = try await LensEnrollmentAPIService.grant(
                        token: token, items: batch.map { LensGrantItem(staffId: $0, all: true, poses: []) }
                    )
                    granted += result.granted ?? (batch.count - (result.skipped?.count ?? 0))
                    skipped += result.skipped?.count ?? 0
                }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                Floater.shared.success("Re-enroll enabled for \(granted) staff."
                    + (skipped > 0 ? " \(skipped) skipped (inactive or no employee code)." : ""))
            case .revoke:
                var revoked = 0
                for batch in batches {
                    revoked += try await LensEnrollmentAPIService.revoke(token: token, staffIds: batch)
                }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                Floater.shared.success(revoked == 0 ? "No open re-enroll to turn off." : "Re-enroll turned off for \(revoked) staff.")
            }
            selecting = false
            selectedIds = []
        } catch is CancellationError {
            return
        } catch {
            Floater.shared.warning(error.localizedDescription)
        }
        await reload()
    }
}

private struct LensStaffRow: View {
    let staff: LensStaff
    /// Select mode: ticked or not (nil = not selecting).
    var selected: Bool? = nil

    var body: some View {
        HStack(spacing: 12) {
            if let selected {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(selected ? MconnectButtonStyle.primaryColor : Color.appTertiaryText)
                    .accessibilityHidden(true)
            }
            ConversationAvatarView(initials: staff.initials, source: staff.photoUrl, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(staff.displayName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.appPrimaryText)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(staff.canEnroll ? Color.appSecondaryText : Color(hex: 0xDC2626))
                    .lineLimit(1)
                if staff.hasOpenReenroll {
                    LensChip(text: "Re-enroll on", tone: .info)
                } else if staff.hasPendingRequest {
                    LensChip(text: "Re-enroll requested", tone: .warning)
                }
            }
            Spacer(minLength: 8)
            badge
        }
        .padding(.vertical, 4)
        .opacity(staff.canEnroll ? 1 : 0.55)
        .contentShape(Rectangle())
        .accessibilityAddTraits(selected == true ? .isSelected : [])
    }

    private var subtitle: String {
        guard let code = staff.code else { return "No employee code — can't enroll" }
        return [code, staff.department].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
    }

    @ViewBuilder
    private var badge: some View {
        if staff.isEnrolled {
            Label("\(staff.enrollment?.faceSamples ?? 0)", systemImage: "faceid")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(hex: 0x15803D))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.adaptiveTint(0xDCFCE7), in: Capsule())
                .accessibilityLabel("Enrolled, \(staff.enrollment?.faceSamples ?? 0) photos")
        } else if staff.canEnroll && staff.waitingPhotos > 0 {
            // Saved while Lens was down / not configured: not lost, waiting.
            Text("Saved · waiting for Lens")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(hex: 0xB45309))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.adaptiveTint(0xFEF3C7), in: Capsule())
        } else if staff.canEnroll {
            Text("Not enrolled")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.appSecondaryText)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.appFieldBackground, in: Capsule())
        }
    }
}

private struct LensStaffSkeletonRow: View {
    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(Color.adaptiveTint(0xE9EEF8)).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 4).fill(Color.adaptiveTint(0xE9EEF8)).frame(width: 150, height: 14)
                RoundedRectangle(cornerRadius: 4).fill(Color.adaptiveTint(0xEEF2F8)).frame(width: 110, height: 11)
            }
            Spacer()
            Capsule().fill(Color.adaptiveTint(0xEEF2F8)).frame(width: 70, height: 22)
        }
        .padding(.vertical, 4)
        .accessibilityHidden(true)
    }
}

// MARK: - Record → review → upload → result

struct LensEnrollmentFlowView: View {
    let staff: LensStaff
    /// Retake of one saved photo: the camera asks for just this pose.
    let single: LensPose?
    /// "Retake all": starts with Replace earlier photos on.
    let startReplace: Bool
    /// The staff member enrolls themselves (front camera, own wording, no
    /// "Re-enroll with Replace" escape: the server allows only what a grant enables).
    let selfService: Bool
    let onFinished: () -> Void

    init(
        staff: LensStaff,
        single: LensPose? = nil,
        startReplace: Bool = false,
        selfService: Bool = false,
        onFinished: @escaping () -> Void
    ) {
        self.staff = staff
        self.single = single
        self.startReplace = startReplace
        self.selfService = selfService
        self.onFinished = onFinished
        _phase = State(initialValue: .capture(single.map { [$0] } ?? Self.fullSessionTargets))
        _replace = State(initialValue: startReplace && single == nil)
    }

    @Environment(AuthStore.self) private var authStore
    @Environment(\.dismiss) private var dismiss

    private enum Phase: Equatable {
        case capture([LensPose])
        case review
        case uploading
        case result(LensEnrollResult)
        case retaken(LensEnrollResult)
        case saved
        case failure(String)
        /// Single-photo retake that Lens refused (never "Not enrolled").
        case retakeRefused
    }

    @State private var phase: Phase
    @State private var shots: [LensPose: LensShot] = [:]
    @State private var replace: Bool
    @State private var lastError: LensEnrollError?
    @State private var didEnroll = false

    var body: some View {
        Group {
            switch phase {
            case .capture(let targets):
                LensCaptureView(
                    staffName: staff.displayName,
                    targets: targets,
                    allowSkip: single == nil,
                    startFront: selfService,
                    onDone: { captured in
                        if single == nil && targets == Self.fullSessionTargets {
                            shots = captured
                        } else {
                            for (pose, shot) in captured { shots[pose] = shot }
                        }
                        phase = .review
                    },
                    onCancel: {
                        // Cancelling a retake goes back to review; cancelling
                        // the first recording closes the flow.
                        if shots.isEmpty { close() } else { phase = .review }
                    }
                )
            case .review, .uploading:
                NavigationStack { reviewScreen }
            case .result(let result):
                NavigationStack { resultScreen(result) }
            case .retaken(let result):
                NavigationStack { retakenScreen(result) }
            case .saved:
                NavigationStack { savedScreen }
            case .failure(let message):
                NavigationStack { failureScreen(message) }
            case .retakeRefused:
                NavigationStack { retakeRefusedScreen }
            }
        }
        .interactiveDismissDisabled(phase == .uploading)
    }

    private func close() {
        if didEnroll { onFinished() }
        dismiss()
    }

    // MARK: Review

    private var requiredMissing: [LensPose] {
        if let single { return shots[single] == nil ? [single] : [] }
        return LensPose.guidedOrder.filter { $0.isRequired && shots[$0] == nil }
    }

    /// Poses on the review screen: all of them, or the one being retaken.
    private var reviewPoses: [LensPose] { single.map { [$0] } ?? LensPose.guidedOrder }

    /// A fresh full head turn asks only for the required angles; the extreme
    /// side views start skipped (capturable by hand on the review screen).
    static var fullSessionTargets: [LensPose] {
        LensSelfEnrollRules.fullSessionPoses().compactMap(LensPose.init(rawValue:))
    }

    private var allTargets: [LensPose] { single.map { [$0] } ?? Self.fullSessionTargets }

    private var reviewScreen: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                staffHeader

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(reviewPoses) { pose in
                        LensShotCard(pose: pose, shot: shots[pose], disabled: phase == .uploading) {
                            phase = .capture([pose])
                        }
                    }
                }

                // No switch: "Retake all" is the replace (chosen on the saved photos
                // screen); here it's only a note. Other enrolls add to what's there.
                if single == nil && replace && staff.isEnrolled {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Replace earlier photos")
                            .font(.system(size: 15, weight: .semibold))
                        Text("These photos replace the \(staff.enrollment?.faceSamples ?? 0) already in Lens.")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.appSecondaryText)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                if !requiredMissing.isEmpty {
                    Label("Retake \(requiredMissing.map { $0.title.lowercased() }.joined(separator: ", ")) to continue", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color(hex: 0xB45309))
                }
            }
            .padding(16)
        }
        .background(Color.appScreenBackground)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                Button {
                    Task { await upload() }
                } label: {
                    if phase == .uploading {
                        HStack(spacing: 8) { ProgressView().tint(.white); Text("Enrolling…") }
                    } else if single != nil {
                        Text("Save photo")
                    } else {
                        Text("Enroll \(shots.count) photos")
                    }
                }
                .buttonStyle(.mconnect(.primary))
                .disabled(!requiredMissing.isEmpty || phase == .uploading)

                Button("Record again") {
                    shots = [:]
                    phase = .capture(allTargets)
                }
                .buttonStyle(.mconnect(.secondary))
                .disabled(phase == .uploading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.bar)
        }
        .navigationTitle("Review photos")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") { close() }.disabled(phase == .uploading)
            }
        }
    }

    private var staffHeader: some View {
        HStack(spacing: 12) {
            ConversationAvatarView(initials: staff.initials, source: staff.photoUrl, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(staff.displayName)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.appPrimaryText)
                Text([staff.code, staff.department].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 12))
                    .foregroundStyle(Color.appSecondaryText)
            }
            Spacer()
        }
        .padding(14)
        .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func upload() async {
        guard let token = authStore.currentSession?.token else { return }
        let photos = LensPose.guidedOrder.compactMap { pose in
            shots[pose].map { LensPhotoUpload(pose: pose.rawValue, jpeg: $0.jpeg) }
        }
        phase = .uploading
        if single != nil, let photo = photos.first {
            do {
                let result = try await LensEnrollmentAPIService.retake(token: token, staffId: staff.staffId, photo: photo)
                // A 2xx that still says Lens didn't use the photo is a refusal too.
                let refused = !result.isWaitingForLens && result.lensStatus != "enrolled"
                    && (result.ok == false || !(result.failed ?? []).isEmpty)
                    && LensSelfEnrollRules.isPhotoRefusal(code: nil, failedCodes: (result.failed ?? []).map(\.code))
                if refused {
                    if LensSelfEnrollRules.isSidePose(photo.pose) { LensSideEase.shared.noteSideRefusal() }
                    UINotificationFeedbackGenerator().notificationOccurred(.warning)
                    phase = .retakeRefused
                    return
                }
                didEnroll = true
                UINotificationFeedbackGenerator().notificationOccurred(result.isWaitingForLens ? .warning : .success)
                phase = .retaken(result)
            } catch let error as LensEnrollError
                where LensSelfEnrollRules.isPhotoRefusal(code: error.code, failedCodes: error.failed.map(\.code)) {
                if LensSelfEnrollRules.isSidePose(photo.pose) { LensSideEase.shared.noteSideRefusal() }
                lastError = error
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                phase = .retakeRefused
            } catch let error as LensEnrollError {
                // 422 refusing a side view also eases the side window.
                if error.status == 422, LensSelfEnrollRules.isSidePose(photo.pose) { LensSideEase.shared.noteSideRefusal() }
                lastError = error
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                phase = .failure(error.localizedDescription)
            } catch {
                lastError = nil
                phase = .failure(error.localizedDescription)
            }
            return
        }
        do {
            let result = try await LensEnrollmentAPIService.enroll(
                token: token, staffId: staff.staffId, replace: replace, photos: photos
            )
            didEnroll = result.addedSamples > 0
            // Lens refused a side view: ease the side window for the next head turn.
            if LensSelfEnrollRules.refusedSideView(failedPoses: (result.failed ?? []).map(\.pose)) {
                LensSideEase.shared.noteSideRefusal()
            }
            UINotificationFeedbackGenerator().notificationOccurred(uploadOutcome(of: result).isSuccess ? .success : .warning)
            phase = .result(result)
        } catch let error as LensEnrollError where error.savedForLater {
            // Lens is down / not configured but the photos are on the profile.
            lastError = error
            didEnroll = true
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            phase = .saved
        } catch let error as LensEnrollError {
            // 422 / NO_USABLE_FACE / PHOTO_NOT_USED naming a side view: ease the window.
            if LensSelfEnrollRules.refusedSideView(failedPoses: error.failed.map(\.pose)) {
                LensSideEase.shared.noteSideRefusal()
            }
            lastError = error
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            phase = .failure(error.localizedDescription)
        } catch {
            lastError = nil
            phase = .failure(error.localizedDescription)
        }
    }

    // MARK: Result

    private func uploadOutcome(of result: LensEnrollResult) -> LensUploadOutcome {
        LensUploadOutcome.evaluate(
            sentPoses: shots.keys.map(\.rawValue),
            accepted: result.addedSamples,
            needsRetake: result.needsRetake,
            failed: (result.failed ?? []).map { (pose: $0.pose, reason: LensMessages.photoReason($0)) }
        )
    }

    /// Success: enrolled (optional side views refused are "Not used (optional)",
    /// in secondary text). Partial: plain count, the REQUIRED angles Lens refused
    /// and why, and the only main action is Record again (restarts the head turn).
    private func resultScreen(_ result: LensEnrollResult) -> some View {
        let outcome = uploadOutcome(of: result)
        let ok = outcome.isSuccess
        return ScrollView {
            VStack(spacing: 18) {
                Image(systemName: ok ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 56, weight: .semibold))
                    .foregroundStyle(ok ? Color(hex: 0x16A34A) : Color(hex: 0xD97706))
                    .symbolEffect(.bounce, value: ok)
                    .padding(.top, 24)
                Text(ok ? (selfService ? "You're enrolled" : "\(staff.displayName) is enrolled") : outcome.headline)
                    .font(.system(size: 20, weight: .bold))
                    .multilineTextAlignment(.center)
                Text(ok
                     ? "\(result.addedSamples) photos added · \(result.faceSamples ?? result.addedSamples) on file"
                     : outcome.partialExplanation)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.appSecondaryText)
                    .multilineTextAlignment(.center)

                if !outcome.requiredRefused.isEmpty {
                    refusalList(title: "Refused by Lens", items: outcome.requiredRefused, prefix: nil, isError: true)
                }
                if !outcome.optionalRefused.isEmpty {
                    refusalList(title: ok ? "Optional photos" : "Optional photos (not needed)",
                                items: outcome.optionalRefused, prefix: "Not used (optional): ", isError: false)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .background(Color.appScreenBackground)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                if !ok {
                    Button {
                        shots = [:]
                        // Self re-enroll stays a replace (the grant allows only that).
                        if !selfService { replace = false }
                        phase = .capture(allTargets)
                    } label: {
                        MconnectButtonLabel("Record again", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(.mconnect(.primary))
                }
                Button(ok ? "Done" : "Close") { close() }
                    .buttonStyle(.mconnect(ok ? .primary : .secondary))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.bar)
        }
        .navigationTitle("Enrollment")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func retakenScreen(_ result: LensEnrollResult) -> some View {
        let waiting = result.isWaitingForLens
        let poseName = (single?.title ?? "new").lowercased()
        return ScrollView {
            VStack(spacing: 18) {
                Image(systemName: waiting ? "tray.and.arrow.down.fill" : "checkmark.seal.fill")
                    .font(.system(size: 52, weight: .semibold))
                    .foregroundStyle(waiting ? Color(hex: 0xD97706) : Color(hex: 0x16A34A))
                    .padding(.top, 24)
                Text(waiting ? "Photo saved" : "Photo replaced")
                    .font(.system(size: 20, weight: .bold))
                    .multilineTextAlignment(.center)
                Text(result.message ?? (waiting
                    ? "The new \(poseName) photo is saved on the profile. Waiting for Lens."
                    : "The new \(poseName) photo is added to Lens."))
                    .font(.system(size: 14))
                    .foregroundStyle(Color.appSecondaryText)
                    .multilineTextAlignment(.center)
            }
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .background(Color.appScreenBackground)
        .safeAreaInset(edge: .bottom) {
            Button("Done") { close() }
                .buttonStyle(.mconnect(.primary))
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.bar)
        }
        .navigationTitle("Retake")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Lens refused a single retake. Warning, not error: the enrollment is fine.
    private var retakeRefusedScreen: some View {
        let pose = single ?? .straight
        let optional = LensSelfEnrollRules.isOptionalPose(pose.rawValue)
        return ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 52, weight: .semibold))
                    .foregroundStyle(Color(hex: 0xD97706))
                    .padding(.top, 24)
                Text(LensSelfEnrollRules.retakeRefusedTitle)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Color(hex: 0xB45309))
                    .multilineTextAlignment(.center)
                Text(LensSelfEnrollRules.retakeRefusedBody(pose: pose.rawValue))
                    .font(.system(size: 14))
                    .foregroundStyle(Color.appSecondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .background(Color.appScreenBackground)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                if optional {
                    Button("Close") { close() }
                        .buttonStyle(.mconnect(.primary))
                    Button("Try again") {
                        shots = [:]
                        phase = .capture(allTargets)
                    }
                    .buttonStyle(.mconnect(.secondary))
                } else {
                    Button("Take it again") {
                        shots = [:]
                        phase = .capture(allTargets)
                    }
                    .buttonStyle(.mconnect(.primary))
                    Button("Close") { close() }
                        .buttonStyle(.mconnect(.secondary))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.bar)
        }
        .navigationTitle("Retake")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var savedScreen: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 52, weight: .semibold))
                    .foregroundStyle(Color(hex: 0xD97706))
                    .padding(.top, 24)
                Text("Photos saved")
                    .font(.system(size: 20, weight: .bold))
                    .multilineTextAlignment(.center)
                Text(selfService
                     ? "Your photos are saved. Waiting for Lens."
                     : "Photos saved on \(staff.displayName)'s profile. Waiting for Lens.")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.appSecondaryText)
                    .multilineTextAlignment(.center)
            }
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .background(Color.appScreenBackground)
        .safeAreaInset(edge: .bottom) {
            Button("Done") { close() }
                .buttonStyle(.mconnect(.primary))
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.bar)
        }
        .navigationTitle("Enrollment")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func failureScreen(_ message: String) -> some View {
        let error = lastError
        let isAdminIssue = error?.code == "FACE_MATCHES_ANOTHER_PERSON" || error?.code == "FACE_DOES_NOT_MATCH_EXISTING_ENROLLMENT"
        return ScrollView {
            VStack(spacing: 18) {
                Image(systemName: isAdminIssue ? "person.crop.circle.badge.exclamationmark" : "xmark.octagon.fill")
                    .font(.system(size: 52, weight: .semibold))
                    .foregroundStyle(Color(hex: 0xDC2626))
                    .padding(.top, 24)
                Text(message)
                    .font(.system(size: 17, weight: .semibold))
                    .multilineTextAlignment(.center)
                failedList(error?.failed ?? [])
            }
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .background(Color.appScreenBackground)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                if error?.code == "FACE_DOES_NOT_MATCH_EXISTING_ENROLLMENT" && !replace && !selfService {
                    Button("Re-enroll with Replace") {
                        replace = true
                        Task { await upload() }
                    }
                    .buttonStyle(.mconnect(.danger))
                }
                if error?.asksForRetake == true {
                    Button("Record again") {
                        shots = [:]
                        phase = .capture(allTargets)
                    }
                    .buttonStyle(.mconnect(.primary))
                } else if error?.isRetryable == true || error == nil {
                    Button("Try again") { Task { await upload() } }
                        .buttonStyle(.mconnect(.primary))
                }
                Button("Close") { close() }
                    .buttonStyle(.mconnect(.secondary))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.bar)
        }
        .navigationTitle("Enrollment")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Per-photo refusals: required ones in red, optional ones in secondary text.
    private func refusalList(title: String, items: [LensUploadOutcome.Refusal], prefix: String?, isError: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.appSecondaryText)
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .top, spacing: 10) {
                    if let pose = item.pose.flatMap(LensPose.init(rawValue:)),
                       let data = shots[pose]?.jpeg, let image = UIImage(data: data) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 40, height: 52)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .opacity(isError ? 1 : 0.7)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(isError ? Color(hex: 0xDC2626) : Color.appPrimaryText)
                        Text((prefix ?? "") + item.reason)
                            .font(.system(size: 13))
                            .foregroundStyle(Color.appSecondaryText)
                    }
                    Spacer()
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private func failedList(_ failed: [LensFailedPhoto]) -> some View {
        if !failed.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Photos not saved")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.appSecondaryText)
                ForEach(failed) { item in
                    HStack(alignment: .top, spacing: 10) {
                        if let pose = item.pose.flatMap(LensPose.init(rawValue:)),
                           let data = shots[pose]?.jpeg, let image = UIImage(data: data) {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 40, height: 52)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.pose.flatMap(LensPose.init(rawValue:))?.title ?? "Photo")
                                .font(.system(size: 14, weight: .semibold))
                            Text(LensMessages.photoReason(item))
                                .font(.system(size: 13))
                                .foregroundStyle(Color.appSecondaryText)
                        }
                        Spacer()
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}

private struct LensShotCard: View {
    let pose: LensPose
    let shot: LensShot?
    let disabled: Bool
    let onRetake: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.appFieldBackground)
                if let shot, let image = UIImage(data: shot.jpeg) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "person.crop.square.badge.camera")
                            .font(.system(size: 26))
                            .foregroundStyle(Color.appTertiaryText)
                        Text(pose.isRequired ? "Required" : "Optional")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(pose.isRequired ? Color(hex: 0xB45309) : Color.appTertiaryText)
                    }
                }
            }
            .frame(height: 170)
            .clipped()

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(pose.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.appPrimaryText)
                    if let shot {
                        Label(shot.quality >= 0.6 ? "Good" : "OK", systemImage: shot.quality >= 0.6 ? "checkmark.circle.fill" : "checkmark.circle")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(shot.quality >= 0.6 ? Color(hex: 0x16A34A) : Color(hex: 0xCA8A04))
                    }
                }
                Spacer()
                Button(shot == nil ? "Capture" : "Retake", action: onRetake)
                    .buttonStyle(.mconnect(.secondary, compact: true))
                    .disabled(disabled)
            }
        }
        .padding(10)
        .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// MARK: - Saved photos (Send to Lens, retake, delete)

/// A staff member's saved Lens photos. Per pose: retake (the camera asks for
/// just that pose) or delete; plus Send to Lens, Retake all and Delete all.
/// Delete removes our stored photo only; it never calls Lens.
struct LensCapturesView: View {
    let staff: LensStaff
    let onChanged: () -> Void

    @Environment(AuthStore.self) private var authStore
    @Environment(\.dismiss) private var dismiss
    @State private var captures: [LensCapture] = []
    @State private var enrollment: LensStaffEnrollment?
    @State private var loaded = false
    @State private var busy: String?
    @State private var errorMessage: String?
    @State private var retakePose: LensPose?
    @State private var retakeAll = false
    @State private var confirmDelete: DeleteTarget?
    // Re-enroll management (only once /api/lens/me is deployed).
    @State private var lensMe = LensMeStore.shared
    @State private var grant: LensReenrollGrant?
    @State private var request: LensReenrollRequest?
    @State private var selecting = false
    @State private var pickedPoses: Set<String> = []

    private var featureOn: Bool {
        lensMe.supported && LensSelfEnrollRules.isManager(
            role: authStore.currentSession?.user.role, permissions: authStore.iamPermissions
        )
    }

    private func inGrant(_ pose: LensPose) -> Bool {
        guard let grant else { return false }
        return grant.all == true || LensSelfEnrollRules.orderedPoses(grant.poses ?? []).contains(pose.rawValue)
    }

    private struct DeleteTarget: Identifiable {
        let captureId: String?
        let pose: LensPose?
        var id: String { captureId ?? "all" }
    }

    private var waiting: Int { captures.filter { !$0.inLens }.count }

    private func photo(for pose: LensPose) -> LensCapture? {
        captures.first { $0.pose == pose.rawValue }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                reenrollBanners
                Text(statusLine)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(waiting > 0 ? Color(hex: 0xB45309) : Color.appSecondaryText)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(LensPose.guidedOrder) { pose in
                        card(pose)
                    }
                }
                Text("Delete removes the photo from the staff profile only. Lens keeps what it already has, so the cameras still recognise this person.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.appTertiaryText)
            }
            .padding(16)
            .redacted(reason: loaded ? [] : .placeholder)
        }
        .background(Color.appScreenBackground)
        .safeAreaInset(edge: .bottom) {
            if selecting && featureOn { selectActions } else { actions }
        }
        .navigationTitle(staff.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") { dismiss() }.disabled(busy != nil)
            }
            if featureOn {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(selecting ? "Done" : "Select") {
                        selecting.toggle()
                        pickedPoses = []
                    }
                    .disabled(busy != nil || !loaded)
                }
            }
        }
        .task { await load() }
        .task { await lensMe.refresh(authStore) }
        .floaterAlert($errorMessage)
        // Shared Mconnect confirm sheet (never the stock alert).
        .mconnectConfirm(
            item: $confirmDelete,
            title: { $0.captureId == nil ? "Delete all photos?" : "Delete this photo?" },
            message: { target in
                if let pose = target.pose {
                    return "The \(pose.title.lowercased()) photo is removed from \(staff.displayName)'s profile. Lens keeps what it already has."
                }
                return "All \(captures.count) saved photos of \(staff.displayName) are removed from the profile. Lens keeps what it already has."
            },
            confirmLabel: "Delete",
            destructive: true,
            systemImage: "trash"
        ) { target in
            Task { await delete(target.captureId) }
        }
        .fullScreenCover(item: $retakePose) { pose in
            LensEnrollmentFlowView(staff: staff, single: pose) { changed() }
                .environment(authStore)
        }
        .fullScreenCover(isPresented: $retakeAll) {
            LensEnrollmentFlowView(staff: staff, startReplace: true) { changed() }
                .environment(authStore)
        }
    }

    private var statusLine: String {
        let samples = enrollment?.faceSamples ?? 0
        if waiting > 0 { return "\(waiting) photos waiting for Lens" }
        if samples > 0 && captures.isEmpty && loaded {
            return "In Lens: \(samples) photos for the cameras. None are saved on the profile; use Retake all to save new ones."
        }
        if samples > 0 { return "In Lens: \(samples) photos for the cameras" }
        if captures.isEmpty && loaded { return "No saved photos. Record the head turn to enroll." }
        return "In Lens: \(captures.count) photos for the cameras"
    }

    private func card(_ pose: LensPose) -> some View {
        let shot = photo(for: pose)
        let picked = pickedPoses.contains(pose.rawValue)
        return VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.appFieldBackground)
                if let url = shot?.url.flatMap(URL.init(string:)) {
                    AsyncImage(url: url) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        ProgressView()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    Text("No photo")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.appTertiaryText)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if selecting {
                    Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(picked ? MconnectButtonStyle.primaryColor : Color.white)
                        .shadow(color: .black.opacity(0.35), radius: 3)
                        .padding(8)
                } else if inGrant(pose) {
                    LensChip(text: "Re-enroll on", tone: .info)
                        .padding(6)
                }
            }
            .frame(height: 170)
            .clipped()
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(MconnectButtonStyle.primaryColor, lineWidth: selecting && picked ? 3 : 0)
            )
            Text(pose.isRequired ? pose.title : "\(pose.title) · Optional")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.appPrimaryText)
            Text(shot == nil ? "No photo" : (shot!.inLens ? "In Lens" : "Waiting for Lens"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(shot == nil ? Color.appTertiaryText : (shot!.inLens ? Color(hex: 0x16A34A) : Color(hex: 0xB45309)))
            if selecting {
                Button(picked ? "Selected" : "Select") { togglePick(pose) }
                    .buttonStyle(.mconnect(picked ? .primary : .secondary, compact: true))
            } else {
                // No Capture on an empty optional slot (Lens refuses those angles).
                if LensSelfEnrollRules.managerCanRetake(pose: pose.rawValue, hasPhoto: shot != nil) {
                    Button(shot == nil ? "Capture" : "Retake") { retakePose = pose }
                        .buttonStyle(.mconnect(.secondary, compact: true))
                        .disabled(busy != nil || !loaded)
                }
                if let shot {
                    Button(busy == shot.captureId ? "Deleting…" : "Delete") {
                        confirmDelete = DeleteTarget(captureId: shot.captureId, pose: pose)
                    }
                    .buttonStyle(.mconnect(.danger, compact: true))
                    .disabled(busy != nil)
                }
            }
        }
        .padding(10)
        .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture { if selecting { togglePick(pose) } }
        .accessibilityAddTraits(selecting && picked ? .isSelected : [])
    }

    private func togglePick(_ pose: LensPose) {
        if pickedPoses.contains(pose.rawValue) { pickedPoses.remove(pose.rawValue) } else { pickedPoses.insert(pose.rawValue) }
    }

    @ViewBuilder
    private var reenrollBanners: some View {
        if featureOn, let grant {
            LensNoticeBanner(
                tone: .info,
                systemImage: "arrow.triangle.2.circlepath.camera",
                title: "Re-enroll on",
                lines: [
                    grant.summary,
                    grant.grantedByName.map { "Enabled by \($0)" + (grant.grantedAt.map { " · \(LensTime.relative($0))" } ?? "") },
                    grant.note.flatMap { $0.isEmpty ? nil : "Note: \($0)" }
                ].compactMap { $0 }
            ) {
                Button(busy == "revoke" ? "Turning off…" : "Turn off re-enroll") {
                    Task { await revokeGrant() }
                }
                .buttonStyle(.mconnect(.dangerOutline, compact: true))
                .disabled(busy != nil)
            }
        }
        if featureOn, let request, request.isPending {
            LensNoticeBanner(
                tone: .warning,
                systemImage: "hourglass",
                title: "Re-enroll requested",
                lines: [
                    request.summary + (request.requestedAt.map { " · \(LensTime.relative($0))" } ?? ""),
                    request.reason.flatMap { $0.isEmpty ? nil : "Reason: \($0)" },
                    "Enable re-enroll below, or decide it in Requests."
                ].compactMap { $0 }
            )
        }
    }

    private var selectActions: some View {
        VStack(spacing: 10) {
            Button {
                Task { await enableGrant(all: false) }
            } label: {
                MconnectButtonLabel(
                    busy == "grant" ? "Enabling…" : "Enable re-enroll for selected (\(pickedPoses.count))",
                    isLoading: busy == "grant"
                )
            }
            .buttonStyle(.mconnect(.primary))
            .disabled(pickedPoses.isEmpty || busy != nil)
            Button(busy == "grantAll" ? "Enabling…" : "Enable re-enroll for all photos") {
                Task { await enableGrant(all: true) }
            }
            .buttonStyle(.mconnect(.secondary))
            .disabled(busy != nil)
            if grant != nil {
                Button(busy == "revoke" ? "Turning off…" : "Turn off re-enroll") {
                    Task { await revokeGrant() }
                }
                .buttonStyle(.mconnect(.dangerOutline))
                .disabled(busy != nil)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private func enableGrant(all: Bool) async {
        guard busy == nil, let token = authStore.currentSession?.token else { return }
        let poses = LensSelfEnrollRules.orderedPoses(Array(pickedPoses))
        guard all || !poses.isEmpty else { return }
        busy = all ? "grantAll" : "grant"
        do {
            let result = try await LensEnrollmentAPIService.grant(
                token: token, items: [LensGrantItem(staffId: staff.staffId, all: all, poses: all ? [] : poses)]
            )
            if let skip = result.skipped?.first {
                Floater.shared.warning(skip.reason == "NO_EMPLOYEE_CODE"
                    ? "\(staff.displayName) has no employee code, so re-enroll can't be enabled."
                    : "Re-enroll couldn't be enabled for \(staff.displayName) (\(skip.reason ?? "skipped")).")
            } else {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                Floater.shared.success(all
                    ? "Re-enroll enabled: \(staff.displayName) retakes all photos."
                    : "Re-enroll enabled: \(LensSelfEnrollRules.posesSummary(all: false, poses: poses)).")
                selecting = false
                pickedPoses = []
            }
            onChanged()
        } catch is CancellationError {
            busy = nil
            return
        } catch {
            Floater.shared.warning(error.localizedDescription)
        }
        busy = nil
        await load()
    }

    private func revokeGrant() async {
        guard busy == nil, let token = authStore.currentSession?.token else { return }
        busy = "revoke"
        do {
            _ = try await LensEnrollmentAPIService.revoke(token: token, staffIds: [staff.staffId])
            Floater.shared.success("Re-enroll turned off for \(staff.displayName).")
            selecting = false
            pickedPoses = []
            onChanged()
        } catch is CancellationError {
            busy = nil
            return
        } catch {
            Floater.shared.warning(error.localizedDescription)
        }
        busy = nil
        await load()
    }

    private var actions: some View {
        VStack(spacing: 10) {
            if waiting > 0 {
                Button {
                    Task { await sendPending() }
                } label: {
                    if busy == "send" {
                        HStack(spacing: 8) { ProgressView().tint(.white); Text("Sending to Lens…") }
                    } else {
                        Text("Send to Lens (\(waiting))")
                    }
                }
                .buttonStyle(.mconnect(.primary))
                .disabled(busy != nil)
            }
            HStack(spacing: 10) {
                Button("Retake all") { retakeAll = true }
                    .buttonStyle(.mconnect(.secondary))
                    .disabled(busy != nil || !loaded)
                if !captures.isEmpty {
                    Button(busy == "all" ? "Deleting…" : "Delete all") {
                        confirmDelete = DeleteTarget(captureId: nil, pose: nil)
                    }
                    .buttonStyle(.mconnect(.danger))
                    .disabled(busy != nil)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private func changed() {
        onChanged()
        Task { await load() }
    }

    private func load() async {
        guard let token = authStore.currentSession?.token else { return }
        do {
            let page = try await LensEnrollmentAPIService.captures(token: token, staffId: staff.staffId)
            captures = page.captures ?? []
            enrollment = page.enrollment
            grant = page.reenroll
            request = page.reenrollRequest
            loaded = true
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            loaded = true
            errorMessage = error.localizedDescription
        }
    }

    private func sendPending() async {
        guard busy == nil, let token = authStore.currentSession?.token else { return }
        busy = "send"
        do {
            let result = try await LensEnrollmentAPIService.sendPending(token: token, staffId: staff.staffId)
            let notUsed = result.failed?.count ?? 0
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            Floater.shared.success("Sent to Lens: \(result.addedSamples) added, \(result.faceSamples ?? result.addedSamples) photos for the cameras." + (notUsed > 0 ? " \(notUsed) not used." : ""))
            onChanged()
        } catch is CancellationError {
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            Floater.shared.warning(error.localizedDescription)
        }
        busy = nil
        await load()
    }

    private func delete(_ captureId: String?) async {
        guard busy == nil, let token = authStore.currentSession?.token else { return }
        busy = captureId ?? "all"
        do {
            let n = try await LensEnrollmentAPIService.deleteCaptures(token: token, staffId: staff.staffId, captureId: captureId)
            Floater.shared.success(n == 1 ? "Photo deleted." : "\(n) photos deleted.")
            onChanged()
        } catch is CancellationError {
        } catch {
            Floater.shared.warning(error.localizedDescription)
        }
        busy = nil
        await load()
    }
}
