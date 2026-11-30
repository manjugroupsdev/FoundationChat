import Foundation

// MMS-328: ported from Aivida Airix eb1ecc5 (AX-296 lead workspace). Read-only core
// leads/getCallVerificationById (registered in MMS core).
import Observation

nonisolated enum LeadVerificationStatus: Sendable { case idle, loading, ready, unavailable, forbidden }
nonisolated struct LeadVerificationState: Sendable { var status: LeadVerificationStatus = .idle; var data: LeadVerification?; var message: String? }
@MainActor @Observable final class LeadVerificationStore {
    private(set) var state = LeadVerificationState()
    @ObservationIgnored private let source: any MyWorkSource
    @ObservationIgnored private let leadID: String
    @ObservationIgnored private let session: (() -> MyWorkSessionIdentity?)?
    @ObservationIgnored private let allowed: () -> Bool
    @ObservationIgnored private var actor: MyWorkSessionIdentity?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var attempted = false
    @ObservationIgnored private var visible = false
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    init(source: any MyWorkSource, leadID: String, session: (() -> MyWorkSessionIdentity?)?, allowed: @escaping () -> Bool) {
        self.source = source; self.leadID = leadID; self.session = session; self.allowed = allowed; actor = session?()
    }
    func sessionChanged() {
        let next = session?()
        if next == actor && allowed() { return }
        generation += 1; task?.cancel(); task = nil; actor = next; attempted = false; state = .init()
    }
    func deactivate() {
        visible = false
        if task != nil && state.status == .loading {
            generation += 1; task?.cancel(); task = nil; attempted = false; state = .init()
        }
    }
    /// A queued state notification may arrive after the panel disappeared.
    func resumeIfVisible() { if visible { activate() } }
    func refreshIfVisible() { if visible { activate(force: true) } }
    func canOpenCall(_ id: String) -> Bool {
        visible && state.status == .ready && allowed() &&
            (session == nil || (actor != nil && session?() == actor)) && state.data?.calls.contains(where: { $0.id == id }) == true
    }
    func activate(force: Bool = false) {
        sessionChanged(); visible = true
        guard allowed(), session == nil || actor != nil, state.status != .loading, !attempted || force else { return }
        generation += 1
        let receipt = generation; let initiating = actor
        attempted = true; state = .init(status: .loading)
        task = Task { [weak self] in
            guard let self else { return }
            @MainActor func current() -> Bool {
                self.visible && receipt == self.generation && self.allowed() && !Task.isCancelled &&
                    (self.session == nil || (initiating != nil && self.session?() == initiating))
            }
            do {
                let raw = try await self.source.verification(LeadVerificationRequest(leadId: self.leadID), session: initiating)
                let data = try LeadVerification.parse(raw, leadID: self.leadID)
                guard current() else { return }
                self.state = data.map { .init(status: .ready, data: $0) } ?? .init(status: .unavailable, message: "Call verification isn't available for this customer.")
            } catch {
                guard current(), !MyWorkStore.isCancellation(error) else { return }
                let forbidden = MyWorkErrors.isForbidden(error)
                self.state = .init(status: forbidden ? .forbidden : .unavailable, message: forbidden
                    ? "You don't have access to this customer's call verification." : "Couldn't load call verification. Try again.")
            }
        }
    }
}
