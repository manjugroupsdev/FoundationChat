import SwiftUI

/// Full-screen, unavoidable Lens face-enrollment gate, placed over the whole
/// signed-in app (AuthRootView overlay on MainTabView). While GET
/// /api/lens/me says `task` is "enroll" or "reenroll" the staff member can't
/// use Mconnect until the photos are saved: no close, no swipe-down, no tab
/// bar. The task is cached per staff member, so closing and reopening the app
/// shows it again at once; the server answer then confirms or clears it.
///
/// Never blocks when the feature isn't deployed (404), or when the phone is
/// offline / /me failed and the task wasn't confirmed this launch (offline
/// attendance must keep working). GeoTrack consent / permission help and the
/// mandatory update go first. Rules: LensSelfEnrollRules.gateRequired / gateAction.
struct LensEnrollGate: View {
    @Environment(AuthStore.self) private var authStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var store = LensMeStore.shared
    @State private var geoTrack = GeoTrackBootstrapCoordinator.shared
    @State private var appUpdate = AppUpdateCoordinator.shared

    private var showsGate: Bool {
        store.gateRequired
            && !geoTrack.shouldPresentConsent
            && !geoTrack.shouldPresentPermissionHelp
            && !appUpdate.mustShowUpdate
    }

    private var refreshKey: String {
        "\(scenePhase == .active)-\(store.online)-\(LensMeStore.staffKey(authStore) ?? "")"
    }

    var body: some View {
        ZStack {
            Color.clear
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
            if showsGate {
                LensEnrollGateScreen()
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.25), value: showsGate)
        // Re-read /me when the app comes to the front, the network returns,
        // or the signed-in staff member changes.
        .task(id: refreshKey) {
            guard scenePhase == .active, authStore.status == .signedIn else { return }
            await store.refresh(authStore)
        }
    }
}

private struct LensEnrollGateScreen: View {
    @Environment(AuthStore.self) private var authStore
    @State private var store = LensMeStore.shared
    @State private var flow: GateFlow?

    private enum GateFlow: Identifiable, Equatable {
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

    var body: some View {
        ZStack {
            Color.appScreenBackground
                .ignoresSafeArea()
            ScrollView {
                VStack(spacing: 18) {
                    Image(systemName: store.task == "reenroll" ? "arrow.triangle.2.circlepath.camera" : "faceid")
                        .font(.system(size: 40, weight: .semibold))
                        .foregroundStyle(MconnectButtonStyle.primaryColor)
                        .frame(width: 88, height: 88)
                        .background(MconnectButtonStyle.primaryColor.opacity(0.12), in: Circle())
                        .padding(.top, 48)
                    Text(LensSelfEnrollRules.gateTitle(task: store.task))
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(Color.appPrimaryText)
                        .multilineTextAlignment(.center)
                    Text(LensSelfEnrollRules.gateReason(task: store.task))
                        .font(.system(size: 15))
                        .foregroundStyle(Color.appSecondaryText)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    if let note = store.me?.reenroll?.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                        Text("Note from your admin: \(note)")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color.appSecondaryText)
                            .multilineTextAlignment(.center)
                    }
                    actionArea
                        .padding(.top, 8)
                    Text(LensSelfEnrollRules.gateHelpLine)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.appTertiaryText)
                        .multilineTextAlignment(.center)
                        .padding(.top, 8)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 32)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .refreshable { await store.refresh(authStore, force: true) }
        }
        // Swallow every touch: nothing behind the gate is reachable.
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .fullScreenCover(item: $flow, onDismiss: {
            Task { await store.refresh(authStore, force: true) }
        }) { flow in
            let staff = store.selfStaff(authStore)
            Group {
                switch flow {
                case .enroll:
                    LensEnrollmentFlowView(staff: staff, selfService: true) { refreshNow() }
                case .reenrollAll:
                    LensEnrollmentFlowView(staff: staff, startReplace: true, selfService: true) { refreshNow() }
                case .retake(let pose):
                    LensEnrollmentFlowView(staff: staff, single: pose, selfService: true) { refreshNow() }
                }
            }
            .environment(authStore)
        }
    }

    @ViewBuilder
    private var actionArea: some View {
        switch store.gateAction {
        case .loading:
            VStack(spacing: 10) {
                ProgressView()
                Text("Checking your face enrollment…")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.appSecondaryText)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        case .enrollFull:
            Button { flow = .enroll } label: {
                MconnectButtonLabel("Enroll my face", systemImage: "faceid")
            }
            .buttonStyle(.mconnect(.primary))
        case .reenrollAll:
            Button { flow = .reenrollAll } label: {
                MconnectButtonLabel("Re-enroll my face", systemImage: "arrow.triangle.2.circlepath.camera")
            }
            .buttonStyle(.mconnect(.primary))
        case .retakePoses(let poses):
            VStack(spacing: 0) {
                ForEach(Array(poses.enumerated()), id: \.element) { index, key in
                    if let pose = LensPose(rawValue: key) {
                        poseRow(pose)
                        if index < poses.count - 1 { Divider().padding(.leading, 66) }
                    }
                }
            }
            .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        case .contactAdmin:
            Text("Your admin hasn't chosen which photos to retake yet. Ask them to enable re-enroll again.")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color(hex: 0xB45309))
                .multilineTextAlignment(.center)
                .padding(14)
                .frame(maxWidth: .infinity)
                .background(Color.adaptiveTint(0xFEF3C7), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func poseRow(_ pose: LensPose) -> some View {
        let shot = store.me?.captures?.first { $0.pose == pose.rawValue }
        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.appFieldBackground)
                if let url = shot?.url.flatMap(URL.init(string:)) {
                    AsyncImage(url: url) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.clear
                    }
                    .frame(width: 42, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    Image(systemName: "person.crop.square")
                        .foregroundStyle(Color.appTertiaryText)
                }
            }
            .frame(width: 42, height: 54)
            .clipped()
            VStack(alignment: .leading, spacing: 2) {
                Text(pose.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.appPrimaryText)
                Text(shot == nil ? "No photo yet" : "Retake this photo")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.appSecondaryText)
            }
            Spacer()
            Button(shot == nil ? "Capture" : "Retake") { flow = .retake(pose) }
                .buttonStyle(.mconnect(.primary, compact: true))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func refreshNow() {
        Task { await store.refresh(authStore, force: true) }
    }
}
