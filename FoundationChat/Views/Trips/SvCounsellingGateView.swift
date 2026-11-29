import SwiftUI

/// The SV outcome area after the client's QR scan (Android SV page, MMS-278):
/// Start Counselling → Outcome (stops the recording; no recording screen) →
/// Booking / Not Booking with the AI suggestion line. An SV never QR scanned
/// shows the two outcomes directly.
struct SvCounsellingGateView: View {
    let controller: SvCounsellingController
    let step: SvCounsellingGate.Step
    /// Start Counselling / Outcome belong to this SV's Site Incharge (admin as backup).
    let isSiteIncharge: Bool
    let token: String?
    /// "converted_to_booking" or "follow_up".
    let onChoose: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch step {
            case .none:
                EmptyView()
            case .startCounselling:
                actionButton(
                    title: controller.isBusy ? "Starting…" : "Start Counselling",
                    icon: "mic.fill",
                    dimmed: !isSiteIncharge
                ) { Task { await startTapped() } }
            case .outcome:
                actionButton(
                    title: controller.isBusy ? "Saving…" : "Outcome",
                    icon: "checklist",
                    dimmed: !(controller.stopped || isSiteIncharge)
                ) { Task { await outcomeTapped() } }
            case .choices:
                if let line = controller.aiLine {
                    Text(line)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color(hex: 0x5925DC))
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    choiceButton("Booking", icon: "briefcase.fill", tint: Color(hex: 0x16A34A), outcome: "converted_to_booking")
                    choiceButton("Not Booking", icon: "calendar.badge.clock", tint: Color(hex: 0xD97706), outcome: "follow_up")
                }
            }
        }
    }

    private func startTapped() async {
        guard isSiteIncharge else {
            Floater.shared.info("The Site Incharge starts counselling on their phone.")
            return
        }
        guard let token else { return }
        if let message = await controller.start(token: token) {
            Floater.shared.warning(message)
        }
    }

    private func outcomeTapped() async {
        guard let token else { return }
        if !controller.stopped && !isSiteIncharge {
            Floater.shared.info("The Site Incharge taps Outcome on their phone to end the counselling.")
            return
        }
        if !(await controller.stopForOutcome(token: token)) {
            Floater.shared.error("Couldn't save. Check the connection and tap Outcome again.")
        }
    }

    private func actionButton(title: String, icon: String, dimmed: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 15, weight: .semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(Color(hex: 0x0B61CA))
        .disabled(controller.isBusy)
        .opacity(dimmed ? 0.5 : 1)
    }

    private func choiceButton(_ title: String, icon: String, tint: Color, outcome: String) -> some View {
        Button {
            onChoose(outcome)
        } label: {
            Label(title, systemImage: icon)
                .font(.system(size: 14, weight: .semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(tint)
    }
}
