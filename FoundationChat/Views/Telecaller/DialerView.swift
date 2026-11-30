import AVFAudio
import SwiftUI
import UIKit

/// Mobile Modern Dialer, matching the embedded web provider controls.
struct DialerView: View {
    @Environment(AuthStore.self) private var authStore
    @ObservedObject private var dialer = ModernDialerBridge.shared

    @State private var dialed: String = ""
    @State private var callError: String?
    @State private var statusMessage: String?
    @State private var isCalling: Bool = false
    /// Cached Modern Dialer mapping; `nil` until fetched, drives routing.
    @State private var dialerConfig: MobileDialerConfig?

    /// MMS-328 (additive): My Work opens the dialer with the customer's number
    /// filled in; the agent still presses Call. `DialerView()` is unchanged.
    init(initialNumber: String = "") {
        _dialed = State(initialValue: initialNumber)
    }

    private let keys: [[DialerKey]] = [
        [.digit("1"), .digit("2", subtitle: "ABC"), .digit("3", subtitle: "DEF")],
        [.digit("4", subtitle: "GHI"), .digit("5", subtitle: "JKL"), .digit("6", subtitle: "MNO")],
        [.digit("7", subtitle: "PQRS"), .digit("8", subtitle: "TUV"), .digit("9", subtitle: "WXYZ")],
        [.symbol("*"), .digit("0", subtitle: "+"), .symbol("#")],
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                modernDialerHeader
                displaySection
                keypad
                callRow
                recentCallsSection
            }
            .padding(.horizontal)
            .padding(.bottom, 12)
        }
        .navigationTitle("Dialer")
        .navigationBarTitleDisplayMode(.inline)
        .floaterAlert($callError)
        .overlay(alignment: .bottom) {
            if let statusMessage {
                Text(statusMessage)
                    .font(.footnote.weight(.medium))
                    .font(AppModuleFont.rowMetaSemibold)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 12)
                    .transition(.opacity)
            }
        }
        // In-call panel driven by the Modern Dialer bridge events.
        .overlay {
            if dialer.stage != .idle {
                CallPanelView(dialer: dialer)
                    .transition(.opacity)
            }
        }
        .task { await prefetchDialerConfig() }
        // Surface bridge toasts (placing/timeout) as the top capsule.
        .onChange(of: dialer.toast) { _, newValue in
            if let newValue { Floater.shared.show(newValue) }
        }
    }

    // MARK: - Sections

    private var modernDialerHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Modern Dialer").font(AppModuleFont.rowTitle)
                    Text(dialerIdentity)
                        .font(AppModuleFont.rowMeta)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(dialerConfig?.configured == true ? dialer.connectionStatus : "Unavailable")
                    .font(AppModuleFont.rowMetaSemibold)
                    .foregroundStyle(dialer.connectionStatus == "Ready" ? .green : .secondary)
            }

            Picker("Agent status", selection: Binding(
                get: { dialer.agentStatus },
                set: { dialer.setAgentStatus($0) }
            )) {
                Text("Available").tag("available")
                Text("Break").tag("break")
            }
            .pickerStyle(.segmented)
            .disabled(dialerConfig?.configured != true)
        }
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
        .padding(.top, 8)
    }

    private var dialerIdentity: String {
        guard let config = dialerConfig else { return "Checking your dialer access..." }
        guard config.configured == true else { return "Modern Dialer is not configured for this account" }
        return [config.staff?.name?.nonBlank, config.mapping?.extension?.nonBlank.map { "Extension \($0)" }]
            .compactMap { $0 }
            .joined(separator: " • ")
    }

    private var displaySection: some View {
        VStack(spacing: 4) {
            Text(dialed.isEmpty ? " " : dialed)
                .font(.system(size: 40, weight: .light, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            if !dialed.isEmpty {
                Text(formattedPreview(dialed))
                    .font(AppModuleFont.rowMeta)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var keypad: some View {
        VStack(spacing: 14) {
            ForEach(0..<keys.count, id: \.self) { row in
                HStack(spacing: 18) {
                    ForEach(keys[row]) { key in
                        DialerKeyButton(key: key) {
                            handleKey(key)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 8)
    }

    private var callRow: some View {
        ZStack {
            Button {
                placeCall()
            } label: {
                Group {
                    if isCalling {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .tint(.white)
                    } else {
                        Image(systemName: "phone.fill")
                            .font(.title.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 72, height: 72)
                .background(Circle().fill((callEnabled && !isCalling) ? Color.green : Color.green.opacity(0.4)))
            }
            .buttonStyle(.plain)
            .disabled(!callEnabled || isCalling)
            .accessibilityLabel("Call")

            HStack {
                Spacer()

                Button {
                    if !dialed.isEmpty { dialed.removeLast() }
                } label: {
                    Image(systemName: "delete.left.fill")
                        .font(.title3.weight(.regular))
                        .foregroundStyle(.secondary)
                        .frame(width: 56, height: 56)
                }
                .buttonStyle(.plain)
                .disabled(dialed.isEmpty)
                .accessibilityLabel("Backspace")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 12)
    }

    // MARK: - Actions

    private var callEnabled: Bool {
        !sanitizedNumberForCall.isEmpty && dialer.agentStatus == "available"
    }

    private var sanitizedNumberForCall: String {
        let allowed = Set("0123456789+*#")
        return dialed.filter { allowed.contains($0) }
    }

    private func handleKey(_ key: DialerKey) {
        switch key {
        case .digit(let value, _):
            dialed.append(value)
        case .symbol(let value):
            dialed.append(value)
        }
    }

    private func placeCall() {
        guard dialer.agentStatus == "available" else {
            callError = "Switch to Available before placing a call"
            return
        }
        let number = sanitizedNumberForCall
        let digits = number.filter(\.isNumber)
        guard digits.count >= 10 else {
            callError = "Enter a valid phone number (min 10 digits)"
            return
        }
        guard !isCalling else { return }
        isCalling = true
        statusMessage = "Checking dialer…"
        Task {
            let config: MobileDialerConfig?
            if let dialerConfig {
                config = dialerConfig
            } else {
                config = await fetchDialerConfig()
            }
            if let config { dialerConfig = config }
            await routeCall(digits: digits, config: config)
        }
    }

    /// Route exclusively through the Modern Dialer softphone.
    @MainActor
    private func routeCall(digits: String, config: MobileDialerConfig?) async {
        let token = config?.mapping?.token?.nonBlank
        let ext = config?.mapping?.`extension`?.nonBlank
        if config?.configured == true, token != nil, ext != nil, let config {
            let granted = await requestMicPermission()
            guard granted else {
                isCalling = false
                statusMessage = nil
                callError = "Microphone permission is required for Modern Dialer calls"
                return
            }
            isCalling = false
            statusMessage = nil
            dialer.startOutboundCall(destination: digits, config: config)
        } else if config == nil {
            // Couldn't reach the config service; tell the user to retry.
            isCalling = false
            statusMessage = nil
            callError = "Couldn't reach the dialer service. Check your connection and try again."
        } else {
            isCalling = false
            statusMessage = nil
            callError = "Modern Dialer is not configured for this account. Contact an administrator."
        }
    }

    private var recentCallsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recent calls")
                .font(AppModuleFont.rowTitle)
                .frame(maxWidth: .infinity, alignment: .leading)
            if dialer.recentCalls.isEmpty {
                Text("No recent calls")
                    .font(AppModuleFont.rowMeta)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(dialer.recentCalls.prefix(8)) { call in
                    Button {
                        dialed = call.number
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: call.direction == "incoming" ? "phone.arrow.down.left" : "phone.arrow.up.right")
                                .foregroundStyle(call.status == "failed" || call.status == "missed" ? .red : .green)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(call.number).font(AppModuleFont.rowTitle)
                                Text("\(call.startedAt.formatted(date: .abbreviated, time: .shortened)) • \(call.status) • \(durationText(call.durationSeconds))")
                                    .font(AppModuleFont.rowMeta)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(12)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.top, 18)
    }

    private func durationText(_ seconds: Int) -> String {
        seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m \(seconds % 60)s"
    }

    /// Fetch the Modern Dialer mapping with a small retry (mirrors Android's
    /// `fetchDialerConfigWithRetry` — a transient failure must not be mistaken
    /// for "no mapping" and wrongly report the user as unconfigured.
    private func fetchDialerConfig() async -> MobileDialerConfig? {
        guard let token = authStore.currentSession?.token else { return nil }
        for attempt in 0..<3 {
            if let result = try? await TelecallerConvexAPIService.getMobileDialerConfig(token: token) {
                return result
            }
            if attempt < 2 { try? await Task.sleep(nanoseconds: 1_500_000_000) }
        }
        return nil
    }

    private func prefetchDialerConfig() async {
        if dialerConfig == nil {
            dialerConfig = await fetchDialerConfig()
            if let dialerConfig, dialerConfig.configured == true {
                dialer.ensureLoaded(config: dialerConfig)
                dialer.requestState()
            }
        }
    }

    private func requestMicPermission() async -> Bool {
        if AVAudioApplication.shared.recordPermission == .granted { return true }
        return await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    private func formattedPreview(_ value: String) -> String {
        // Light-touch formatting hint — does not mutate the dialed value.
        let digits = value.filter(\.isNumber)
        switch digits.count {
        case 10:
            let a = digits.prefix(5)
            let b = digits.suffix(5)
            return "\(a) \(b)"
        case 11:
            let a = digits.prefix(1)
            let mid = digits.dropFirst(1).prefix(5)
            let last = digits.suffix(5)
            return "\(a) \(mid) \(last)"
        default:
            return value
        }
    }
}

// MARK: - Key

private enum DialerKey: Identifiable, Hashable {
    case digit(String, subtitle: String? = nil)
    case symbol(String)

    var id: String { primary }

    var primary: String {
        switch self {
        case .digit(let v, _): return v
        case .symbol(let v): return v
        }
    }

    var subtitle: String? {
        if case .digit(_, let s) = self { return s }
        return nil
    }
}

private struct DialerKeyButton: View {
    let key: DialerKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text(key.primary)
                    .font(.system(size: 30, weight: .regular, design: .rounded))
                    .foregroundStyle(.primary)
                if let subtitle = key.subtitle {
                    Text(subtitle)
                        .font(.caption2.weight(.semibold))
                        .font(AppModuleFont.rowMetaSemibold)
                        .foregroundStyle(.secondary)
                        .tracking(1)
                } else {
                    Text(" ")
                        .font(.caption2)
                        .font(AppModuleFont.rowMeta)
                }
            }
            .frame(width: 78, height: 78)
            .background(Circle().fill(Color(.tertiarySystemFill)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(key.primary))
    }
}

// MARK: - In-call panel

/// Modern Dialer in-call overlay. Driven entirely by `ModernDialerBridge` events.
/// Pickup/Reject are rendered for the (out-of-scope, never-triggered) incoming
/// case; outbound calls only ever reach Connecting → In call.
private struct CallPanelView: View {
    @ObservedObject var dialer: ModernDialerBridge

    private var statusText: String {
        switch dialer.stage {
        case .incoming: return "Incoming call"
        case .connecting: return "Connecting"
        case .inCall: return "In call"
        case .idle: return ""
        }
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
            VStack(spacing: 22) {
                VStack(spacing: 6) {
                    Text(statusText)
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Text(dialer.peerNumber?.nonBlank ?? "Modern Dialer")
                        .font(.system(size: 30, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                }

                if dialer.stage == .inCall {
                    HStack(spacing: 40) {
                        panelButton(
                            title: dialer.muted ? "Unmute" : "Mute",
                            systemImage: dialer.muted ? "mic.slash.fill" : "mic.fill",
                            tint: dialer.muted ? .orange : .gray
                        ) { dialer.toggleMute() }
                        panelButton(
                            title: dialer.held ? "Resume" : "Hold",
                            systemImage: dialer.held ? "play.fill" : "pause.fill",
                            tint: dialer.held ? .orange : .gray
                        ) { dialer.toggleHold() }
                    }

                    Picker("Audio route", selection: Binding(
                        get: { dialer.audioRoute },
                        set: { dialer.selectAudioRoute($0) }
                    )) {
                        ForEach(ModernDialerAudioRoute.allCases, id: \.self) { route in
                            Text(route.rawValue).tag(route)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                HStack(spacing: 40) {
                    if dialer.stage == .incoming {
                        panelButton(title: "Pickup", systemImage: "phone.fill", tint: .green) {
                            dialer.pickup()
                        }
                    }
                    panelButton(
                        title: dialer.stage == .incoming ? "Reject" : "Hang up",
                        systemImage: "phone.down.fill",
                        tint: .red
                    ) { dialer.hangup() }
                }
            }
            .padding(28)
            .frame(maxWidth: 340)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
            .padding()
        }
    }

    private func panelButton(
        title: String,
        systemImage: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 64, height: 64)
                    .background(Circle().fill(tint))
                Text(title)
                    .font(AppModuleFont.rowMetaSemibold)
                    .foregroundStyle(.primary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

#Preview {
    NavigationStack { DialerView() }
        .environment(AuthStore())
}
