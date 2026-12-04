import Foundation

/// Display hints only. The authenticated server remains the final authority.
nonisolated enum HRRequestAccess {
    struct Viewer: CustomStringConvertible, CustomDebugStringConvertible {
        private let actor: String
        private let token: String
        private let backend: String

        init?(actor: String?, token: String?, backend: String) {
            guard let actor, !actor.isEmpty, let token, !token.isEmpty else { return nil }
            self.actor = actor; self.token = token; self.backend = backend
        }

        func matches(actor: String?, token: String?, backend: String) -> Bool {
            self.actor == actor && self.token == token && self.backend == backend
        }

        fileprivate func matches(_ other: Viewer) -> Bool {
            actor == other.actor && token == other.token && backend == other.backend
        }

        var description: String { "HRViewer(redacted)" }
        var debugDescription: String { description }
    }

    /// A view lifetime and observed owner transitions cannot be revived by value equality.
    @MainActor final class Owner {
        struct Ticket {
            fileprivate let epoch: UInt64
            fileprivate let viewer: Viewer
        }
        private var epoch: UInt64 = 0
        private var viewer: Viewer?
        private var active = false

        func update(_ next: Viewer?) {
            let same: Bool
            switch (viewer, next) {
            case (nil, nil): same = true
            case let (old?, new?): same = old.matches(new)
            default: same = false
            }
            if !same { epoch &+= 1 }
            viewer = next
            if next == nil { active = false }
        }
        func activate(_ next: Viewer?) { update(next); active = next != nil }
        func retire() { epoch &+= 1; active = false }
        func capture() -> Ticket? {
            guard active, let viewer else { return nil }
            return Ticket(epoch: epoch, viewer: viewer)
        }
        func isCurrent(_ ticket: Ticket, viewer live: Viewer?) -> Bool {
            guard active, epoch == ticket.epoch, let live else { return false }
            return ticket.viewer.matches(live)
        }
    }

    @MainActor static func perform<Value>(isCurrent: @MainActor () -> Bool,
                                         submit: @MainActor () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        let value = try await submit()
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        return value
    }

    enum Kind: Equatable { case leave, permission }
    struct Row {
        let owner: String?
        let status: String?
        var pendingWith: String? = nil
        var currentApprover: String? = nil
        var reportingTo: String? = nil
        var startsOn: String? = nil
        var hasApprovedStep = false
    }

    static func isOwn(owner: String?, actor: String?) -> Bool {
        guard let actor, !actor.isEmpty else { return false }
        return owner == actor
    }
    static func canCancelPermission(_ row: Row, actor: String?) -> Bool {
        isOwn(owner: row.owner, actor: actor) && row.status == "pending"
    }
    static func canCancelLeave(_ row: Row, actor: String?, todayIST: String) -> Bool {
        guard canCancelPermission(row, actor: actor), let date = row.startsOn else { return false }
        return date > todayIST && !row.hasApprovedStep
    }
    static func canAct(_ row: Row, actor: String?, admin: Bool, kind: Kind, approveGrant: Bool = false) -> Bool {
        guard let actor, !actor.isEmpty, let owner = row.owner, !owner.isEmpty,
              row.status == "pending", !isOwn(owner: owner, actor: actor) else { return false }
        if admin { return true }
        if let assignee = row.pendingWith ?? row.currentApprover { return assignee == actor }
        return kind == .permission ? row.reportingTo == actor : approveGrant
    }
    static func cacheScope(actor: String?, backend: String) -> String {
        let value = "\(backend.utf8.count):\(backend)\(actor?.utf8.count ?? 0):\(actor ?? "")"
        return value.utf8.map { String(format: "%02x", $0) }.joined()
    }
}
