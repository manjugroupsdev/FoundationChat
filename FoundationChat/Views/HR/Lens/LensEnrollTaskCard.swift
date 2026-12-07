import SwiftUI

/// Pinned at the top of Home while GET /api/lens/me says `task != nil`:
/// "Enroll your face for Lens" (first enrollment) or "Re-enroll your face
/// photos" (a manager enabled a re-enroll). It can't be dismissed; it goes
/// away once the server clears the task. The rest of Home stays usable.
/// Shows nothing until the backend is deployed (`LensMeStore.supported`).
struct LensEnrollTaskCard: View {
    /// Home is selected, visible and in the foreground: (re)read /me.
    let isActive: Bool

    @Environment(AuthStore.self) private var authStore
    @State private var store = LensMeStore.shared
    @State private var showSelf = false

    var body: some View {
        // Stable container: the cover stays up even when the task clears
        // (e.g. right after the staff member finishes enrolling).
        VStack(spacing: 0) {
            Color.clear.frame(height: 0)
            if let title = store.homeTaskTitle {
                card(title)
                    .padding(.top, 18)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: store.homeTaskTitle)
        .task(id: isActive) {
            guard isActive else { return }
            await store.refresh(authStore)
        }
        .fullScreenCover(isPresented: $showSelf, onDismiss: {
            Task { await store.refresh(authStore, force: true) }
        }) {
            NavigationStack {
                LensMyEnrollmentView(showsClose: true)
            }
            .environment(authStore)
        }
    }

    private func card(_ title: String) -> some View {
        Button {
            showSelf = true
        } label: {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: store.task == "reenroll" ? "arrow.triangle.2.circlepath.camera" : "faceid")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(MconnectButtonStyle.primaryColor)
                    .frame(width: 44, height: 44)
                    .background(MconnectButtonStyle.primaryColor.opacity(0.12), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.appPrimaryText)
                            .lineLimit(2)
                        Text("Task")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color(hex: 0xB45309))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.adaptiveTint(0xFEF3C7), in: Capsule())
                    }
                    Text(LensSelfEnrollRules.homeCardSubtitle(task: store.task))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.appSecondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.appTertiaryText)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(MconnectButtonStyle.primaryColor.opacity(0.35), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens My face enrollment")
    }
}
