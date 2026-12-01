import SwiftUI
import UIKit

/// MMS-328: My Work's embedded keypad + Recents (ported from Aivida Airix
/// eb1ecc5 `MyWorkKeypadSheet` in DialerView.swift), as a NEW My-Work-only
/// view. The existing MMS DialerView is untouched.
///
/// Differences from Airix: no Airix SIP line card / Available-Break switch /
/// line refresh (that stack is Airix-only), and Call never dials here. It
/// hands the number (and the lead the keypad matched, if any) to My Work,
/// which opens the app's EXISTING dialer with the number filled in through
/// MyWorkCalls; the agent presses Call there, under the dialer's own rules.
/// Recents are the MMS dialer's own recent calls, read-only; tapping one only
/// fills the keypad.
struct MyWorkKeypadSheet: View {
    @Environment(AuthStore.self) private var authStore
    @ObservedObject private var dialer = ModernDialerBridge.shared

    @Binding private var dialed: String
    @Binding private var presentation: EmbeddedKeypadState
    @State private var numberEdit = KeypadEditState(text: "", selectionStart: 0, selectionEnd: 0)
    @State private var leadLookup = KeypadLeadLookup()
    @State private var lookupTask: Task<Void, Never>?
    @State private var lookupSheetID = UUID()
    @State private var recentCalls: [ModernDialerRecentCall] = []
    @State private var panel = KeypadPanelState()
    private let lookupAllowed: Bool
    private let onCall: (MyWorkCallRequest) -> Void
    private let close: () -> Void

    init(draft: Binding<String>, presentation: Binding<EmbeddedKeypadState>, lookupAllowed: Bool,
         onCall: @escaping (MyWorkCallRequest) -> Void, close: @escaping () -> Void) {
        _dialed = draft; _presentation = presentation
        self.lookupAllowed = lookupAllowed
        self.onCall = onCall; self.close = close
    }

    private let keys: [[MyWorkKey]] = [
        [.digit("1"), .digit("2", subtitle: "ABC"), .digit("3", subtitle: "DEF")],
        [.digit("4", subtitle: "GHI"), .digit("5", subtitle: "JKL"), .digit("6", subtitle: "MNO")],
        [.digit("7", subtitle: "PQRS"), .digit("8", subtitle: "TUV"), .digit("9", subtitle: "WXYZ")],
        [.symbol("*"), .digit("0", subtitle: "+"), .symbol("#")],
    ]

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Keypad").font(AppModuleFont.rowTitle)
                Spacer()
                Button(action: close) { Image(systemName: "xmark") }
                    .frame(width: 44, height: 44)
                    .accessibilityLabel("Close keypad")
            }
            .padding(.horizontal)
            // Full page (parity with Android): nothing on the keypad scrolls. The
            // number field, lookup and the four key rows share the height above the
            // Call row and the keys are sized to fit it (MyWorkKeyGeometry). Only
            // Recents scrolls.
            VStack(spacing: 0) {
                Text("Call opens the dialer with this number. Press Call there.")
                    .font(AppModuleFont.rowMeta)
                    .foregroundStyle(Color.appSecondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
                panelSelector
                if panel.mode == .keypad {
                    displaySection
                    lookupSection
                    keypad
                } else {
                    ScrollView {
                        recentCallsSection
                            .padding(.bottom, 12)
                    }
                }
            }
            .padding(.horizontal)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .safeAreaInset(edge: .bottom) {
            if panel.mode == .keypad { callRow.padding(.bottom, 8).background(Color.appElevatedSurface) }
        }
        .background(Color.appScreenBackground.ignoresSafeArea())
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onAppear { scheduleLookup() }
        .onDisappear { invalidateLookup() }
        .onChange(of: presentation.hostVisible) { _, visible in
            if !visible { recentCalls = []; panel = KeypadPanelState(); invalidateLookup() } else { scheduleLookup() }
        }
        .onChange(of: authStore.currentSession?.token) { _, _ in
            invalidateLookup(); recentCalls = []; panel = KeypadPanelState()
        }
        .onChange(of: lookupAllowed) { _, _ in invalidateLookup(); scheduleLookup() }
        .onChange(of: dialed) { _, _ in scheduleLookup() }
    }

    // MARK: - Number + keypad

    private var panelSelector: some View {
        let actor = authStore.currentSession?.token
        let receipt = presentation.viewReceipt()
        return HStack(spacing: 8) {
            panelButton(.keypad, title: "Keypad", icon: "circle.grid.3x3.fill", actor: actor, receipt: receipt)
            panelButton(.recents, title: "Recents", icon: "clock.arrow.circlepath", actor: actor, receipt: receipt)
        }
        .padding(.vertical, 8)
    }

    private func panelButton(_ mode: KeypadPanelMode, title: String, icon: String, actor: String?, receipt: Int) -> some View {
        Button {
            guard actor == authStore.currentSession?.token, presentation.ownsView(receipt, actor: actor) else { return }
            if panel.select(mode) { recentCalls = Array(dialer.recentCalls.prefix(8)) }
            if mode == .keypad { recentCalls = []; scheduleLookup() }
            else if leadLookup.retirePending() { lookupTask?.cancel(); lookupTask = nil }
        } label: {
            Label(title, systemImage: icon)
                .font(AppModuleFont.rowMetaSemibold)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(panel.mode == mode ? Color.appElevatedSurface : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(panel.mode == mode ? Color.appPrimaryText : Color.appSecondaryText)
        .accessibilityAddTraits(panel.mode == mode ? .isSelected : [])
    }

    private var displaySection: some View {
        let actor = authStore.currentSession?.token
        let receipt = presentation.viewReceipt()
        return KeypadNumberField(edit: Binding(
            get: { currentNumberEdit },
            set: { value in
                guard actor == authStore.currentSession?.token, presentation.ownsView(receipt, actor: actor) else { return }
                let changed = value.text != dialed
                numberEdit = value
                dialed = value.text
                if changed { scheduleLookup() }
            }), editable: panel.mode == .keypad && presentation.hostVisible && presentation.modal == .keypad)
            .frame(minHeight: 64)
    }

    private var keypad: some View {
        let actor = authStore.currentSession?.token
        let receipt = presentation.viewReceipt()
        return GeometryReader { proxy in
            let side = MyWorkKeyGeometry.side(width: proxy.size.width, height: proxy.size.height)
            VStack(spacing: 0) {
                ForEach(0..<keys.count, id: \.self) { row in
                    // Rows share the keys area equally; keys are centred in their cells.
                    HStack(spacing: 0) {
                        ForEach(keys[row]) { key in
                            MyWorkKeyButton(key: key, side: side) {
                                editNumber(insert: key.primary, actor: actor, receipt: receipt)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
            }
        }
        // Four rows of the 40pt minimum key plus their 12pt gaps.
        .frame(minHeight: 4 * (MyWorkKeyGeometry.minimumSide + 12))
        .padding(.top, 4)
    }

    private var callRow: some View {
        let actor = authStore.currentSession?.token
        let receipt = presentation.viewReceipt()
        return ZStack {
            Button {
                placeCall()
            } label: {
                Image(systemName: "phone.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 60, height: 60)
                    .background(Circle().fill(MconnectButtonStyle.successColor))
                    .shadow(color: MconnectButtonStyle.successColor.opacity(0.4), radius: 12, y: 6)
                    .opacity(callEnabled ? 1 : 0.45)
            }
            .buttonStyle(.plain)
            .disabled(!callEnabled)
            .accessibilityLabel("Call")
            .accessibilityHint("Opens the dialer with this number")

            HStack {
                Spacer()
                Image(systemName: "delete.left")
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(dialed.isEmpty ? Color.appTertiaryText : Color.appSecondaryText)
                    .frame(width: 60, height: 60)
                    .contentShape(Rectangle())
                    .onTapGesture { editNumber(backspace: true, actor: actor, receipt: receipt) }
                    .onLongPressGesture(minimumDuration: 0.5) { editNumber(clear: true, actor: actor, receipt: receipt) }
                    .accessibilityElement()
                    .accessibilityLabel("Delete")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { editNumber(backspace: true, actor: actor, receipt: receipt) }
                    .accessibilityAction(named: "Clear number") { editNumber(clear: true, actor: actor, receipt: receipt) }
                    .padding(.trailing, 16)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 16)
    }

    // MARK: - Actions

    private var callEnabled: Bool {
        panel.mode == .keypad && MyWorkDialNumber.parse(dialed) != nil && presentation.hostVisible &&
            presentation.modal == .keypad && !leadLookup.loading && !leadLookup.requiresChoice && !dialer.hasLiveCall
    }

    private var currentNumberEdit: KeypadEditState {
        numberEdit.text == dialed ? numberEdit : KeypadEditState(text: dialed,
            selectionStart: dialed.utf16.count, selectionEnd: dialed.utf16.count)
    }

    private func editNumber(insert: String = "", backspace: Bool = false, clear: Bool = false, actor: String?, receipt: Int) {
        guard panel.mode == .keypad, actor == authStore.currentSession?.token, presentation.ownsView(receipt, actor: actor) else { return }
        let value = clear ? KeypadNumberEdit.clear(currentNumberEdit)
            : (backspace ? KeypadNumberEdit.backspace(currentNumberEdit) : KeypadNumberEdit.replace(currentNumberEdit, with: insert))
        let changed = value.text != dialed
        numberEdit = value
        dialed = value.text
        if changed { scheduleLookup() }
    }

    private var lookupSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !lookupAllowed {
                Text("Lead search is unavailable for this account.")
                    .font(AppModuleFont.rowMeta)
                    .foregroundStyle(Color.appSecondaryText)
            } else {
                lookupResult
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var lookupResult: some View {
        let choiceReceipt = leadLookup.choiceReceipt(current: lookupContext())
        switch leadLookup.status {
        case .idle: EmptyView()
        case .loading:
            Label("Finding matching lead…", systemImage: "magnifyingglass")
                .font(AppModuleFont.rowMeta)
                .foregroundStyle(Color.appSecondaryText)
        case .found:
            if let lead = leadLookup.selected {
                Label(lead.name, systemImage: "person.crop.circle.badge.checkmark")
                    .font(AppModuleFont.rowMetaSemibold)
            }
        case .choose:
            Text("Choose the matching lead").font(AppModuleFont.rowMetaSemibold)
            ForEach(leadLookup.candidates) { lead in
                Button(lead.name) { leadLookup.select(lead.coreLeadID, receipt: choiceReceipt, current: lookupContext()) }
                    .buttonStyle(.bordered)
            }
        case .noMatch:
            Text("No matching lead in accessible work").font(AppModuleFont.rowMeta)
        case .failed(let failure):
            Text(failure == .forbidden ? "Lead search is not permitted for this account." :
                (failure == .malformed ? "Lead match returned an unusable reply." : "Lead match is unavailable."))
                .font(AppModuleFont.rowMeta)
                .foregroundStyle(Color.appSecondaryText)
        }
    }

    private func lookupContext() -> KeypadLookupContext? {
        guard panel.mode == .keypad, lookupAllowed, presentation.hostVisible, presentation.modal == .keypad,
              let session = MyWorkSessionIdentity.live(authStore),
              presentation.ownsView(presentation.viewReceipt(), actor: session.token) else { return nil }
        return KeypadLookupContext(session: session, sheetID: lookupSheetID,
            viewReceipt: presentation.viewReceipt(), draft: dialed)
    }

    private func scheduleLookup() {
        guard let receipt = leadLookup.edited(context: lookupContext(), allowed: lookupAllowed, purposeful: false) else {
            if !leadLookup.loading { lookupTask?.cancel(); lookupTask = nil }
            return
        }
        lookupTask?.cancel()
        let source = CoreMyWorkSource(auth: authStore)
        lookupTask = Task {
            await leadLookup.performDebounced(receipt, now: MyWorkFormat.nowMillis(), current: { lookupContext() }, fetch: { request, session in
                try await source.search(request, session: session)
            })
        }
    }

    private func invalidateLookup() {
        lookupTask?.cancel(); lookupTask = nil; leadLookup.clear()
    }

    /// Hands the number (and the matched lead, if any) to My Work, which opens
    /// the existing MMS dialer with it filled in. Nothing is dialled here.
    private func placeCall() {
        guard callEnabled, let digits = MyWorkDialNumber.parse(dialed) else { return }
        let selected = leadLookup.snapshot(current: lookupContext())
        guard leadLookup.selected == nil || selected != nil else { invalidateLookup(); return }
        if let selected {
            guard lookupAllowed, leadLookup.acceptsCall(selected, session: MyWorkSessionIdentity.live(authStore),
                sheetID: lookupSheetID, draft: dialed) else { return }
        }
        onCall(MyWorkCallRequest(
            leadId: selected?.lead.coreLeadID,
            knownPhone: MyWorkDialNumber.normalize(digits),
            displayName: selected?.lead.name
        ))
    }

    // MARK: - Recent calls

    private var recentCallsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Recent calls")
                .font(AppModuleFont.rowTitle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 4)
            if recentCalls.isEmpty {
                Text("No recent calls")
                    .font(AppModuleFont.rowMeta)
                    .foregroundStyle(Color.appSecondaryText)
            } else {
                ForEach(recentCalls) { call in
                    recentRow(call)
                }
            }
        }
        .padding(.top, 8)
    }

    /// One recent call: direction icon, grouped number, time · result ·
    /// duration; selecting it only fills the keypad, never places a call.
    private func recentRow(_ call: ModernDialerRecentCall) -> some View {
        let actor = authStore.currentSession?.token
        let receipt = presentation.viewReceipt()
        let incoming = call.direction == "incoming"
        let connected = MyWorkDialNumber.isConnected(status: call.status)
        let tint = connected ? MconnectButtonStyle.successColor : MyWorkPalette.error
        let digits = String(MyWorkDialNumber.normalize(call.number).filter(\.isNumber).prefix(15))
        return HStack(spacing: 12) {
            Image(systemName: incoming ? "arrow.down.left" : "arrow.up.right")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 38, height: 38)
                .background(tint.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(MyWorkDialNumber.groupDigits(digits))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.appPrimaryText)
                Text(MyWorkDialNumber.recentLine(
                    incoming: incoming,
                    time: call.startedAt.formatted(date: .abbreviated, time: .shortened),
                    status: call.status,
                    duration: durationText(call.durationSeconds)
                ))
                .font(.system(size: 12))
                .foregroundStyle(Color.appSecondaryText)
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "arrow.up.left")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.appSecondaryText)
                .frame(width: 44, height: 44)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture { fillRecent(call, actor: actor, receipt: receipt) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Fill keypad")
        .accessibilityAction { fillRecent(call, actor: actor, receipt: receipt) }
    }

    private func fillRecent(_ call: ModernDialerRecentCall, actor: String?, receipt: Int) {
        guard panel.mode == .recents, actor == authStore.currentSession?.token,
              presentation.ownsView(receipt, actor: actor),
              let number = MyWorkDialNumber.parse(call.number) else { return }
        _ = panel.select(.keypad); recentCalls = []
        dialed = number
        numberEdit = KeypadEditState(text: number, selectionStart: number.utf16.count, selectionEnd: number.utf16.count)
        scheduleLookup()
    }

    private func durationText(_ seconds: Int) -> String {
        seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m \(seconds % 60)s"
    }
}

private extension ModernDialerBridge {
    /// Read-only: a dialer call is up (any stage but idle).
    var hasLiveCall: Bool { stage != .idle }
}

// MARK: - Key

private enum MyWorkKey: Identifiable, Hashable {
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

/// Full-page key size, parity with Android `KeypadKeyGeometry.metrics(width, height, …)`:
/// a key is as large as its column (a third of the width, less a 20pt gap) and its
/// row (a quarter of the keys area, less a 12pt gap) allow, between a 40pt floor
/// and an 88pt cap. Short phones get compact keys that still fit above the Call
/// row; tall phones get large keys instead of empty space.
enum MyWorkKeyGeometry {
    static let minimumSide: CGFloat = 40
    static let maximumSide: CGFloat = 88

    static func side(width: CGFloat, height: CGFloat) -> CGFloat {
        let column = width / 3 - 20
        let row = height / 4 - 12
        let side = min(column, row, maximumSide)
        return max(side, min(minimumSide, width / 3), 1)
    }
}

/// A round key sized by the page (`MyWorkKeyGeometry`); its labels scale with the key.
private struct MyWorkKeyButton: View {
    let key: MyWorkKey
    let side: CGFloat
    let action: () -> Void
    /// Dynamic Type grows the labels a little (capped at 1.13×, like Android).
    @ScaledMetric(relativeTo: .title) private var textScale = 1.0

    var body: some View {
        let font = min(max(textScale, 1), 1.13)
        Button(action: action) {
            VStack(spacing: 2) {
                Text(key.primary)
                    .font(.system(size: side * 0.38 * font, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.appPrimaryText)
                Text(key.subtitle ?? " ")
                    .font(.system(size: side * 0.15 * font, weight: .semibold))
                    .tracking(1.8)
                    .foregroundStyle(Color.appSecondaryText)
            }
            .frame(width: side, height: side)
            .background(Circle().fill(Color.appSurface))
            .overlay(Circle().stroke(Color.appSeparator, lineWidth: 0.5))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(key.primary))
    }
}
