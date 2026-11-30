import Foundation

// MMS-328: knowing when a call placed from My Work ended, and whether it was
// answered, without touching the dialer (iOS port of Android
// calls/MmsLeadCalls.kt CallManager).
//
// MMS calls go through the app's existing Modern Dialer screen: My Work opens
// it with the customer's number filled in and the agent presses Call there.
// The dialer's own published call stage (ModernDialerBridge.stage: idle /
// incoming / connecting / inCall) is only READ (MyWorkCallMonitor feeds it to
// this tracker). `expect(_:)` labels the next outgoing call to that number
// (within 10 minutes) with the My Work row; every call gets a sequence number
// and an ended call stays `.ended` until the next one, so a screen that was
// covered by the dialer during the call still handles it exactly once.
//
// Foundation-only: tests/MmsMyWorkLogicTests.swift drives it.

/// The dialer's call stage, as My Work reads it (ModernCallStage).
nonisolated enum MyWorkDialerStage: Sendable, Equatable {
    case idle, incoming, connecting, inCall
}

nonisolated enum MyWorkCallPhase: Sendable, Equatable {
    case idle, dialing, ringing, active, ended

    var isLive: Bool { self == .dialing || self == .ringing || self == .active }
}

/// What a My Work row asks to call.
nonisolated struct MyWorkCallRequest: Sendable, Equatable {
    let leadId: String?
    let knownPhone: String?
    var displayName: String? = nil
    var isFollowUp = false
}

/// The current (or last) dialer call.
nonisolated struct MyWorkCallSnapshot: Sendable, Equatable {
    /// Grows by one per call.
    var seq: Int64 = 0
    var phase: MyWorkCallPhase = .idle
    var isIncoming = false
    var title = ""
    var number: String? = nil
    var leadId: String? = nil
    var startedAt: Int64 = 0
    var answeredAt: Int64? = nil
    var endedAt: Int64? = nil
    var failed = false

    var isLive: Bool { phase.isLive }
}

nonisolated struct MyWorkCallTracker: Sendable, Equatable {
    /// Pending requests older than this don't label a later call.
    static let pendingTtlMs: Int64 = 10 * 60_000
    /// A row's call matches the ended call when it started no earlier than this before the tap.
    static let placedSlackMs: Int64 = 5_000

    private(set) var snapshot = MyWorkCallSnapshot()
    private var pending: MyWorkCallRequest?
    private var pendingAt: Int64 = 0

    init() {}

    /// The next outgoing call to `request`'s number belongs to that My Work row.
    mutating func expect(_ request: MyWorkCallRequest, nowMs: Int64) {
        pending = request
        pendingAt = nowMs
    }

    static func digits(_ value: String?) -> String {
        String((value ?? "").filter { ("0"..."9").contains($0) }.suffix(10))
    }

    /// Feeds one dialer stage change. Returns true when the snapshot changed.
    @discardableResult
    mutating func observe(stage: MyWorkDialerStage, peer: String?, nowMs: Int64) -> Bool {
        let before = snapshot
        let current = snapshot
        let peerNumber = MyWorkFormat.nonBlank(peer)
        if !current.isLive {
            switch stage {
            case .idle:
                break
            case .incoming:
                snapshot = MyWorkCallSnapshot(
                    seq: current.seq + 1, phase: .ringing, isIncoming: true,
                    title: peerNumber ?? "Incoming call", number: peerNumber, startedAt: nowMs
                )
            case .connecting, .inCall:
                // An outgoing call started (the dialer goes straight to connecting).
                let request = pending.flatMap { candidate -> MyWorkCallRequest? in
                    guard nowMs - pendingAt <= Self.pendingTtlMs else { return nil }
                    let wanted = Self.digits(candidate.knownPhone)
                    let dialled = Self.digits(peerNumber)
                    return wanted.isEmpty || dialled.isEmpty || wanted == dialled ? candidate : nil
                }
                pending = nil
                snapshot = MyWorkCallSnapshot(
                    seq: current.seq + 1,
                    phase: stage == .inCall ? .active : .dialing,
                    isIncoming: false,
                    title: MyWorkFormat.nonBlank(request?.displayName) ?? peerNumber ?? "Customer",
                    number: peerNumber ?? request?.knownPhone,
                    leadId: request?.leadId,
                    startedAt: nowMs,
                    answeredAt: stage == .inCall ? nowMs : nil
                )
            }
            return snapshot != before
        }
        switch stage {
        case .inCall:
            snapshot.phase = .active
            if snapshot.answeredAt == nil { snapshot.answeredAt = nowMs }
        case .connecting:
            // An incoming call being picked up stays incoming until it is in call.
            break
        case .incoming:
            break
        case .idle:
            snapshot.phase = .ended
            snapshot.endedAt = nowMs
            snapshot.failed = snapshot.answeredAt == nil
        }
        return snapshot != before
    }

    /// The ended call is the one a screen placed at `placedAt` (ms) for `leadId`.
    static func isPlaced(_ call: MyWorkCallSnapshot, placedAt: Int64, leadId: String?) -> Bool {
        !call.isIncoming && call.startedAt >= placedAt - placedSlackMs
            && (call.leadId == nil || leadId == nil || call.leadId == leadId)
    }
}
