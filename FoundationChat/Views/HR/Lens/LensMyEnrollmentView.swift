import SwiftUI
import UIKit

/// "My face enrollment": Apps → HR → Lens for staff who aren't Lens managers,
/// and the target of the pinned Home task. Own photos and status only.
///
/// - First enrollment (`task == "enroll"`): take 3 photos (straight, left, right), replace = false.
/// - Open grant for all photos: take the 3 photos with replace = true.
/// - Open grant for some poses: Retake on just those poses (single-pose capture).
/// - Nothing open or pending: Request re-enroll (all photos or ticked photos + reason).
/// - Pending request: status + Cancel request. Last rejection note is shown.
/// Never offers delete, Send to Lens or an unrestricted retake (manager-only).
struct LensMyEnrollmentView: View {
    var showsClose = false

    @Environment(AuthStore.self) private var authStore
    @Environment(\.dismiss) private var dismiss
    @State private var store = LensMeStore.shared
    @State private var loaded = false
    @State private var flow: SelfFlow?
    @State private var showRequest = false
    @State private var confirmCancel: CancelTarget?
    @State private var cancelling = false

    private enum SelfFlow: Identifiable, Equatable {
        case enroll
        case reenrollAll
        case retake(LensPose)

        var id: String {
            switch self {
            case .enroll: return "enroll"
            case .reenrollAll: return "all"
            case .retake(let pose): return "retake-\(pose.rawValue)"
            }
        }
    }

    private struct CancelTarget: Identifiable {
        let requestId: String
        var id: String { requestId }
    }

    private var me: LensMe? { store.me }
    private var captures: [LensCapture] { me?.captures ?? [] }
    private var samples: Int { me?.enrollment?.faceSamples ?? 0 }
    private var waiting: Int { captures.filter { !$0.inLens }.count }

    private var actions: LensSelfActions {
        LensSelfEnrollRules.selfActions(
            task: me?.task,
            grant: me?.reenroll?.facts,
            request: me?.request?.facts,
            hasPhotosOrEnrollment: !captures.isEmpty || samples > 0
        )
    }

    private func photo(for pose: LensPose) -> LensCapture? {
        captures.first { $0.pose == pose.rawValue }
    }

    /// The signed-in staff member as the shared capture flow expects.
    private var selfStaff: LensStaff {
        let user = authStore.currentSession?.user
        return LensStaff(
            staffId: me?.staffId ?? LensMeStore.staffKey(authStore) ?? "",
            employeeCode: me?.employeeCode ?? user?.employeeId,
            name: me?.name ?? user?.name,
            department: user?.department,
            designation: user?.designation,
            photoUrl: user?.photo,
            enrollment: me?.enrollment,
            savedPhotos: captures.count,
            pendingPhotos: waiting
        )
    }

    var body: some View {
        content
            .background(Color.appScreenBackground)
            .navigationTitle("My face enrollment")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showsClose {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                    }
                }
            }
            .task {
                await store.refresh(authStore, force: true)
                loaded = true
            }
            .refreshable { await store.refresh(authStore, force: true) }
            .fullScreenCover(item: $flow) { flow in
                switch flow {
                case .enroll:
                    LensEnrollmentFlowView(staff: selfStaff, selfService: true) { changed() }
                        .environment(authStore)
                case .reenrollAll:
                    LensEnrollmentFlowView(staff: selfStaff, startReplace: true, selfService: true) { changed() }
                        .environment(authStore)
                case .retake(let pose):
                    LensEnrollmentFlowView(staff: selfStaff, single: pose, selfService: true) { changed() }
                        .environment(authStore)
                }
            }
            .sheet(isPresented: $showRequest) {
                LensReenrollRequestSheet(captures: captures) { changed() }
                    .environment(authStore)
            }
            .mconnectConfirm(
                item: $confirmCancel,
                title: { _ in "Cancel your request?" },
                message: { _ in "Your re-enroll request is withdrawn. You can ask again later." },
                confirmLabel: "Cancel request",
                cancelLabel: "Keep request",
                destructive: true,
                systemImage: "xmark.circle"
            ) { target in
                Task { await cancelRequest(target.requestId) }
            }
    }

    @ViewBuilder
    private var content: some View {
        if me == nil && (!loaded || store.isLoading) {
            ScrollView { skeleton.padding(16) }
        } else if me == nil {
            unavailable
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    banners
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                        ForEach(LensPose.displayed(savedPoses: captures.map(\.pose))) { pose in
                            card(pose)
                        }
                    }
                    Text("These photos let the office cameras recognise you for attendance. Only you and Lens managers can see them.")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.appTertiaryText)
                }
                .padding(16)
            }
            .safeAreaInset(edge: .bottom) { bottomActions }
        }
    }

    // MARK: Pieces

    private var header: some View {
        let staff = selfStaff
        return HStack(spacing: 12) {
            ConversationAvatarView(initials: staff.initials, source: staff.photoUrl, size: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(staff.displayName)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.appPrimaryText)
                if let code = staff.code {
                    Text(code)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.appSecondaryText)
                }
                Text(statusLine)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(statusColor)
            }
            Spacer()
        }
        .padding(14)
        .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var statusLine: String {
        if samples > 0 && waiting > 0 { return "Enrolled · \(samples) photos · \(waiting) waiting for Lens" }
        if samples > 0 { return "Enrolled · \(samples) photos" }
        if waiting > 0 { return "Photos saved · waiting for Lens" }
        return "Not enrolled"
    }

    private var statusColor: Color {
        if samples > 0 { return Color(hex: 0x15803D) }
        if waiting > 0 { return Color(hex: 0xB45309) }
        return Color.appSecondaryText
    }

    @ViewBuilder
    private var banners: some View {
        let actions = actions
        if actions.canEnrollFirst {
            LensNoticeBanner(
                tone: .info,
                systemImage: "faceid",
                title: "Enroll your face for Lens",
                lines: ["One-time task. Hold the phone at eye level in good light, look at the camera, then slowly turn your head left and right. The photos are taken automatically."]
            )
        }
        if let grant = me?.reenroll {
            LensNoticeBanner(
                tone: .info,
                systemImage: "arrow.triangle.2.circlepath.camera",
                title: "Re-enroll enabled",
                lines: [
                    grant.all == true ? "Retake all your face photos." : "Retake: \(grant.summary).",
                    grant.grantedByName.map { "Enabled by \($0)" + (grant.grantedAt.map { " · \(LensTime.relative($0))" } ?? "") },
                    grant.note.flatMap { $0.isEmpty ? nil : "Note: \($0)" }
                ].compactMap { $0 }
            )
        }
        if let request = me?.request, request.isPending {
            LensNoticeBanner(
                tone: .warning,
                systemImage: "hourglass",
                title: "Re-enroll requested",
                lines: [
                    "\(request.summary) · waiting for a manager" + (request.requestedAt.map { " · \(LensTime.relative($0))" } ?? ""),
                    request.reason.flatMap { $0.isEmpty ? nil : "Reason: \($0)" }
                ].compactMap { $0 }
            ) {
                if let requestId = request.requestId {
                    Button(cancelling ? "Cancelling…" : "Cancel request") {
                        confirmCancel = CancelTarget(requestId: requestId)
                    }
                    .buttonStyle(.mconnect(.dangerOutline, compact: true))
                    .disabled(cancelling)
                }
            }
        }
        if let note = actions.rejectionNote {
            LensNoticeBanner(
                tone: .danger,
                systemImage: "xmark.octagon",
                title: "Re-enroll request rejected",
                lines: [
                    note.isEmpty ? "No reason was given." : "Rejected: \(note)",
                    me?.request?.decidedByName.map { "By \($0)" }
                ].compactMap { $0 }
            )
        }
    }

    private func card(_ pose: LensPose) -> some View {
        let shot = photo(for: pose)
        let canRetake = actions.retakePoses.contains(pose.rawValue)
        let inGrant = canRetake || (actions.canReenrollAll)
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
                if inGrant {
                    LensChip(text: "Re-enroll on", tone: .info)
                        .padding(6)
                }
            }
            .frame(height: 170)
            .clipped()
            Text(pose.isRequired ? pose.title : "\(pose.title) · Optional")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.appPrimaryText)
            Text(shot == nil ? "No photo" : (shot!.inLens ? "In Lens" : "Waiting for Lens"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(shot == nil ? Color.appTertiaryText : (shot!.inLens ? Color(hex: 0x16A34A) : Color(hex: 0xB45309)))
            if canRetake {
                Button(shot == nil ? "Capture" : "Retake") { flow = .retake(pose) }
                    .buttonStyle(.mconnect(.primary, compact: true))
            }
        }
        .padding(10)
        .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private var bottomActions: some View {
        let actions = actions
        if actions.canEnrollFirst || actions.canReenrollAll || actions.canRequest || !actions.retakePoses.isEmpty {
            VStack(spacing: 10) {
                if actions.canEnrollFirst {
                    Button { flow = .enroll } label: {
                        MconnectButtonLabel("Enroll my face", systemImage: "faceid")
                    }
                    .buttonStyle(.mconnect(.primary))
                }
                if actions.canReenrollAll {
                    Button { flow = .reenrollAll } label: {
                        MconnectButtonLabel("Re-enroll all photos", systemImage: "arrow.triangle.2.circlepath.camera")
                    }
                    .buttonStyle(.mconnect(.primary))
                }
                if !actions.retakePoses.isEmpty {
                    Text("Tap Retake on the photos marked “Re-enroll on”.")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.appSecondaryText)
                        .frame(maxWidth: .infinity)
                }
                if actions.canRequest {
                    Button { showRequest = true } label: {
                        MconnectButtonLabel("Request re-enroll", systemImage: "arrow.uturn.backward.circle")
                    }
                    .buttonStyle(.mconnect(.secondary))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.bar)
        }
    }

    private var unavailable: some View {
        VStack(spacing: 12) {
            Image(systemName: "faceid")
                .font(.system(size: 36, weight: .regular))
                .foregroundStyle(Color.appTertiaryText)
            if store.supported {
                Text("Couldn't load your face enrollment")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.appPrimaryText)
                Text(store.lastError ?? "Check your connection and try again.")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.appSecondaryText)
                    .multilineTextAlignment(.center)
                Button("Try again") { Task { await store.refresh(authStore, force: true) } }
                    .buttonStyle(.mconnect(.primary, compact: true))
                    .padding(.top, 4)
            } else {
                Text("Face enrollment isn't available yet")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.appPrimaryText)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var skeleton: some View {
        VStack(alignment: .leading, spacing: 14) {
            RoundedRectangle(cornerRadius: 14).fill(Color.adaptiveTint(0xE9EEF8)).frame(height: 76)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(0..<4, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 14).fill(Color.adaptiveTint(0xEEF2F8)).frame(height: 230)
                }
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: Actions

    private func changed() {
        Task { await store.refresh(authStore, force: true) }
    }

    private func cancelRequest(_ requestId: String) async {
        guard !cancelling, let token = authStore.currentSession?.token else { return }
        cancelling = true
        defer { cancelling = false }
        do {
            try await LensEnrollmentAPIService.cancelRequest(token: token, requestId: requestId)
            Floater.shared.success("Re-enroll request cancelled.")
        } catch is CancellationError {
            return
        } catch {
            Floater.shared.warning(error.localizedDescription)
        }
        await store.refresh(authStore, force: true)
    }
}
