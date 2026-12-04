import Foundation

@main struct HRRequestAccessTests {
    @MainActor static func main() async throws {
        let ownership = HRRequestAccess.Owner()
        let a = HRRequestAccess.Viewer(actor: "a", token: "synthetic", backend: "https://one.test")!
        let b = HRRequestAccess.Viewer(actor: "b", token: "other", backend: "https://one.test")!
        precondition(ownership.capture() == nil)
        ownership.activate(a)
        let original = ownership.capture()!
        var primary = a
        var posts = 0
        var commits = 0
        let isCurrent = { ownership.isCurrent(original, viewer: primary) }
        primary = b // Actual primary session changed; no view reload.
        do {
            try await HRRequestAccess.perform(isCurrent: isCurrent) { posts += 1 }
            preconditionFailure("Changed primary must not dispatch")
        } catch is CancellationError { }
        precondition(posts == 0)
        primary = a
        let queued = Task { @MainActor in
            try await HRRequestAccess.perform(isCurrent: isCurrent) { posts += 1 }
        }
        ownership.update(b); ownership.update(a)
        do { try await queued.value; preconditionFailure("ABA cannot revive queued intent") }
        catch is CancellationError { }
        precondition(posts == 0)
        let active = ownership.capture()!
        do {
            try await HRRequestAccess.perform(isCurrent: { ownership.isCurrent(active, viewer: primary) }) {
                posts += 1
                await Task.yield()
                ownership.update(b); ownership.update(a)
            }
            commits += 1
            preconditionFailure("ABA cannot revive an old reply")
        } catch is CancellationError { }
        precondition(posts == 1 && commits == 0)
        let current = ownership.capture()!
        ownership.update(a) // Same-owner refresh preserves the intent.
        try await HRRequestAccess.perform(isCurrent: { ownership.isCurrent(current, viewer: primary) }) { posts += 1 }
        commits += 1
        precondition(posts == 2 && commits == 1)
        ownership.retire()
        ownership.activate(a) // A new appearance cannot revive the old ticket.
        do {
            try await HRRequestAccess.perform(isCurrent: { ownership.isCurrent(current, viewer: primary) }) { posts += 1 }
            preconditionFailure("Retired view must not dispatch")
        } catch is CancellationError { }
        precondition(posts == 2)
        let reappeared = ownership.capture()!
        try await HRRequestAccess.perform(isCurrent: { ownership.isCurrent(reappeared, viewer: primary) }) { posts += 1 }
        commits += 1
        precondition(posts == 3 && commits == 2)
        do {
            try await HRRequestAccess.perform(isCurrent: { ownership.isCurrent(reappeared, viewer: primary) }) {
                posts += 1
                await Task.yield()
                ownership.retire()
            }
            commits += 1
            preconditionFailure("Retired view cannot publish an old reply")
        } catch is CancellationError { }
        precondition(posts == 4 && commits == 2)
        let viewer = HRRequestAccess.Viewer(actor: "a", token: "synthetic", backend: "https://one.test")!
        precondition(viewer.matches(actor: "a", token: "synthetic", backend: "https://one.test"))
        precondition(!viewer.matches(actor: "b", token: "synthetic", backend: "https://one.test"))
        precondition(!viewer.matches(actor: "a", token: "renewed", backend: "https://one.test"))
        precondition(!viewer.matches(actor: "a", token: "synthetic", backend: "https://two.test"))
        precondition(!String(describing: viewer).contains("synthetic"))
        precondition(HRRequestAccess.Viewer(actor: nil, token: "synthetic", backend: "https://one.test") == nil)
        precondition(!HRApplyAvailability.leave(loaded: true, unpaidLimit: 0, unpaidRemaining: 0).available)
        precondition(HRApplyAvailability.leaveEntry(loaded: true, unpaidLimit: 0, unpaidRemaining: 0).available)
        precondition(HRApplyAvailability.leaveEntry(loaded: true, unpaidLimit: 0, unpaidRemaining: 0, creditsFetched: true, creditCount: 1).available)
        precondition(!HRApplyAvailability.leaveEntry(loaded: true, unpaidLimit: 0, unpaidRemaining: 0, creditsFetched: true, creditCount: 0).available)
        let own = HRRequestAccess.Row(owner: "a", status: "pending", startsOn: "2026-12-03")
        precondition(HRRequestAccess.canCancelPermission(own, actor: "a"))
        precondition(HRRequestAccess.canCancelLeave(own, actor: "a", todayIST: "2026-12-02"))
        precondition(!HRRequestAccess.canCancelLeave(own, actor: "a", todayIST: "2026-12-03"))
        precondition(!HRRequestAccess.canAct(own, actor: "a", admin: true, kind: .permission))
        let assigned = HRRequestAccess.Row(owner: "b", status: "pending", pendingWith: "a", reportingTo: "c")
        precondition(HRRequestAccess.canAct(assigned, actor: "a", admin: false, kind: .permission))
        precondition(!HRRequestAccess.canAct(assigned, actor: "c", admin: false, kind: .permission))
        precondition(!HRRequestAccess.canCancelPermission(assigned, actor: "a"))
        let legacy = HRRequestAccess.Row(owner: "b", status: "pending")
        precondition(!HRRequestAccess.canAct(legacy, actor: "a", admin: false, kind: .permission, approveGrant: true))
        precondition(HRRequestAccess.canAct(legacy, actor: "a", admin: false, kind: .leave, approveGrant: true))
        precondition(!HRRequestAccess.isOwn(owner: nil, actor: "a"))
        precondition(!HRRequestAccess.isOwn(owner: "", actor: ""))
        let partlyApproved = HRRequestAccess.Row(owner: "a", status: "pending", startsOn: "2026-12-03", hasApprovedStep: true)
        precondition(!HRRequestAccess.canCancelLeave(partlyApproved, actor: "a", todayIST: "2026-12-02"))
        precondition(HRRequestAccess.cacheScope(actor: "a", backend: "https://one.test") != HRRequestAccess.cacheScope(actor: "a", backend: "https://two.test"))
        precondition(!HRRequestAccess.cacheScope(actor: "a", backend: "https://one.test").contains("/"))
        print("HRRequestAccessTests passed")
    }
}
