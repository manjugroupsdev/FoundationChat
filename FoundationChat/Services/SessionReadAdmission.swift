import Foundation

/// Admission for delayed READ replies. This never logs out a session, alters
/// authorization or substitutes credentials; it only retires old callbacks.
struct SessionReadAdmission: Sendable {
    private struct Owner: Sendable {
        let token: String?
        let subject: String?
        let principal: String?
    }
    struct Ticket: Sendable {
        fileprivate let instance: UUID
        fileprivate let generation: UInt
    }
    private let instance = UUID()
    private var owner = Owner(token: nil, subject: nil, principal: nil)
    private var generation: UInt = 0

    nonisolated mutating func observe(token: String?, subject: String?, principal: String? = nil) {
        let next = Owner(token: token, subject: subject, principal: principal ?? subject)
        if next.token != owner.token || next.subject != owner.subject || next.principal != owner.principal {
            generation &+= 1
            owner = next
        }
    }
    nonisolated func capture() -> Ticket { Ticket(instance: instance, generation: generation) }
    nonisolated func isCurrent(_ ticket: Ticket) -> Bool { ticket.instance == instance && ticket.generation == generation }
}
