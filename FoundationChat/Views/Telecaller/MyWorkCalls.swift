import Combine
import SwiftUI

// MMS-328: calling from My Work (iOS port of Android calls/MmsLeadCalls.kt).
// MMS uses its own Modern Dialer: tapping Call opens the app's existing
// DialerView with the number filled in and the agent presses Call there
// (Available status, mic permission and every dialer rule unchanged). The
// dialer's published call stage is only observed here, never driven.

/// Process-wide watcher of the Modern Dialer's call stage (Android CallManager).
@MainActor
final class MyWorkCallMonitor: ObservableObject {
    static let shared = MyWorkCallMonitor()

    @Published private(set) var snapshot = MyWorkCallSnapshot()

    private var tracker = MyWorkCallTracker()
    private var subscription: AnyCancellable?

    private init() {}

    /// Starts observing the dialer (once). Read-only: no dialer command is sent.
    func attach() {
        guard subscription == nil else { return }
        let bridge = ModernDialerBridge.shared
        subscription = bridge.$stage.sink { [weak self] stage in
            // @Published emits before the value is stored; the peer number is
            // set before the stage on every path, so it is already current.
            MainActor.assumeIsolated {
                self?.feed(stage, peer: bridge.peerNumber)
            }
        }
    }

    /// The next outgoing call to `request`'s number belongs to that My Work row.
    func expect(_ request: MyWorkCallRequest) {
        attach()
        tracker.expect(request, nowMs: MyWorkFormat.nowMillis())
    }

    private func feed(_ stage: ModernCallStage, peer: String?) {
        let mapped: MyWorkDialerStage
        switch stage {
        case .idle: mapped = .idle
        case .incoming: mapped = .incoming
        case .connecting: mapped = .connecting
        case .inCall: mapped = .inCall
        }
        if tracker.observe(stage: mapped, peer: peer, nowMs: MyWorkFormat.nowMillis()) {
            snapshot = tracker.snapshot
        }
    }
}

/// Opening the dialer from a My Work screen (`.navigationDestination(item:)`).
struct MyWorkDialRequest: Identifiable, Hashable {
    let id = UUID()
    /// Digits to fill in; empty opens the dialer as it is (an ongoing call shows there).
    let number: String
}

@MainActor
enum MyWorkCalls {
    /// Labels the next call and returns the dialer to open, or nil (with a
    /// notice) when there is no usable number (Android MmsCallLauncher.call).
    static func dial(_ request: MyWorkCallRequest) -> MyWorkDialRequest? {
        let phone = (request.knownPhone ?? "").filter { ("0"..."9").contains($0) }
        guard phone.count >= 10 else {
            Floater.shared.show("No valid phone number for this customer")
            return nil
        }
        MyWorkCallMonitor.shared.expect(request)
        return MyWorkDialRequest(number: phone)
    }

    /// The dialer screen as it is (the ongoing call's panel shows there).
    static func showDialer() -> MyWorkDialRequest {
        MyWorkCallMonitor.shared.attach()
        return MyWorkDialRequest(number: "")
    }
}
