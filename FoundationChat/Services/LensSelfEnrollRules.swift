import Foundation

// Lens self-enrollment / controlled re-enroll: pure decisions (no SwiftUI,
// no network). Contract: docs/lens-self-enrollment-web-api.md (§2, §5, §7, §9).
// The server decides `task`; the app only displays it and offers the actions
// the open grant / pending request allow.

/// The open re-enroll grant, as far as the app needs it.
nonisolated struct LensGrantFacts: Equatable, Sendable {
    let all: Bool
    let poses: [String]

    init(all: Bool, poses: [String]) {
        self.all = all
        self.poses = poses
    }
}

/// The staff member's latest re-enroll request.
nonisolated struct LensRequestFacts: Equatable, Sendable {
    let status: String
    let all: Bool
    let poses: [String]
    let decisionNote: String?

    init(status: String, all: Bool, poses: [String], decisionNote: String? = nil) {
        self.status = status
        self.all = all
        self.poses = poses
        self.decisionNote = decisionNote
    }

    var isPending: Bool { LensSelfEnrollRules.normalized(status) == "pending" }
    var isRejected: Bool { LensSelfEnrollRules.normalized(status) == "rejected" }
}

/// What "My face enrollment" offers the signed-in staff member.
nonisolated struct LensSelfActions: Equatable, Sendable {
    /// First enrollment: full guided head turn, replace = false.
    var canEnrollFirst = false
    /// Open grant for all photos: full head turn, replace = true.
    var canReenrollAll = false
    /// Open grant for some poses: single-pose retake of these (guided order).
    var retakePoses: [String] = []
    /// No open grant, nothing pending, not a first enrollment.
    var canRequest = false
    /// The pending request can be cancelled.
    var canCancelRequest = false
    /// Last rejection, shown as "Rejected: <note>" (empty note = no reason given).
    var rejectionNote: String?
}

nonisolated enum LensTileTarget: Equatable, Sendable {
    case staffList
    case myEnrollment
}

nonisolated enum LensRequestValidation: Equatable, Sendable {
    case valid(all: Bool, poses: [String], reason: String?)
    case noPoses
    case unknownPose
    case reasonTooLong
}

nonisolated enum LensSelfEnrollRules {
    /// §7 pose keys in the guided order (straight, left, right).
    static let poseKeys = ["straight", "slight_left", "more_left", "slight_right", "more_right"]
    static let requiredPoseKeys: Set<String> = ["straight", "slight_left", "slight_right"]
    static let maxReasonLength = 300
    static let managePermission = "lens.reenroll"

    static func normalized(_ value: String?) -> String {
        value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    }

    /// Super admin, or the explicit `lens.reenroll` grant. Never the blanket
    /// isAdmin flag, and `lens.enroll` alone no longer shows other staff.
    static func isManager(role: String?, permissions: Set<String>) -> Bool {
        let role = normalized(role)
        return role == "super-admin" || permissions.contains(managePermission)
    }

    static let legacyEnrollPermission = "lens.enroll"

    /// Apps -> HR -> Lens opens the staff list for managers always, and for
    /// legacy `lens.enroll` holders only while /api/lens/me isn't deployed
    /// (`selfSupported` false). Once /me works, `lens.enroll` alone no longer
    /// lists other staff (web doc section 9 "Until this backend is deployed").
    static func showsStaffList(role: String?, permissions: Set<String>, selfSupported: Bool) -> Bool {
        if isManager(role: role, permissions: permissions) { return true }
        return !selfSupported && permissions.contains(legacyEnrollPermission)
    }

    /// Lens tile destination: staff list, "My face enrollment", or no tile.
    static func lensTile(role: String?, permissions: Set<String>, selfSupported: Bool) -> LensTileTarget? {
        if showsStaffList(role: role, permissions: permissions, selfSupported: selfSupported) { return .staffList }
        return selfSupported ? .myEnrollment : nil
    }

    /// "enroll" / "reenroll" / nil (anything else is treated as no task).
    static func task(_ raw: String?) -> String? {
        switch normalized(raw) {
        case "enroll": return "enroll"
        case "reenroll", "re-enroll", "re_enroll": return "reenroll"
        default: return nil
        }
    }

    /// Title of the pinned Home card, or nil when it must not show
    /// (feature not deployed, or `task` is nil).
    static func homeCardTitle(supported: Bool, task raw: String?) -> String? {
        guard supported else { return nil }
        switch task(raw) {
        case "enroll": return "Enroll your face for Lens"
        case "reenroll": return "Re-enroll your face photos"
        default: return nil
        }
    }

    static func homeCardSubtitle(task raw: String?) -> String {
        task(raw) == "reenroll"
            ? "Your manager enabled a re-enroll. Retake your face photos so the cameras keep recognising you."
            : "One-time task: record a short head turn so the office cameras can recognise you."
    }

    static func isHomeCardVisible(supported: Bool, task raw: String?) -> Bool {
        homeCardTitle(supported: supported, task: raw) != nil
    }

    /// Known pose keys only, de-duplicated, in the guided order.
    static func orderedPoses(_ poses: [String]) -> [String] {
        let wanted = Set(poses.map { normalized($0) })
        return poseKeys.filter { wanted.contains($0) }
    }

    /// The poses an open grant lets the staff member retake one by one.
    /// An all-photos grant is a full head turn instead, so none here.
    static func retakeablePoses(grant: LensGrantFacts?) -> [String] {
        guard let grant, !grant.all else { return [] }
        return orderedPoses(grant.poses)
    }

    static func canSelfRetake(pose: String, grant: LensGrantFacts?) -> Bool {
        guard let grant else { return false }
        if grant.all { return poseKeys.contains(normalized(pose)) }
        return retakeablePoses(grant: grant).contains(normalized(pose))
    }

    /// Self actions from /me. `hasPhotosOrEnrollment`: live captures or Lens samples exist.
    static func selfActions(
        task raw: String?,
        grant: LensGrantFacts?,
        request: LensRequestFacts?,
        hasPhotosOrEnrollment: Bool
    ) -> LensSelfActions {
        var actions = LensSelfActions()
        let task = task(raw)
        if let grant {
            if grant.all {
                actions.canReenrollAll = true
            } else {
                // Only the server-enabled poses; the server refuses anything else (NOT_ENABLED).
                actions.retakePoses = retakeablePoses(grant: grant)
            }
        } else if task == "enroll" {
            actions.canEnrollFirst = true
        }
        let pending = request?.isPending == true
        actions.canCancelRequest = pending
        if grant == nil && !pending && task != "enroll" && hasPhotosOrEnrollment {
            actions.canRequest = true
        }
        if let request, request.isRejected, grant == nil, !pending {
            actions.rejectionNote = request.decisionNote?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        return actions
    }

    /// Request body check (§6.3): all photos, or a non-empty set of known
    /// poses; reason optional, trimmed, at most 300 characters.
    static func validateRequest(all: Bool, poses: [String], reason: String) -> LensRequestValidation {
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= maxReasonLength else { return .reasonTooLong }
        let note: String? = trimmed.isEmpty ? nil : trimmed
        if all { return .valid(all: true, poses: [], reason: note) }
        guard !poses.isEmpty else { return .noPoses }
        let known = orderedPoses(poses)
        guard known.count == Set(poses.map { normalized($0) }).count else { return .unknownPose }
        guard !known.isEmpty else { return .noPoses }
        return .valid(all: false, poses: known, reason: note)
    }

    /// Characters left for the reason (negative = over the limit).
    static func reasonCharactersLeft(_ reason: String) -> Int {
        maxReasonLength - reason.trimmingCharacters(in: .whitespacesAndNewlines).count
    }

    /// "All photos" or the pose names, e.g. "Straight, Slight left".
    static func posesSummary(all: Bool, poses: [String]) -> String {
        if all { return "All photos" }
        let names = orderedPoses(poses).map(poseTitle)
        return names.isEmpty ? "No photos" : names.joined(separator: ", ")
    }

    static func poseTitle(_ key: String) -> String {
        switch normalized(key) {
        case "straight": return "Straight"
        case "slight_left": return "Slight left"
        case "more_left": return "More left"
        case "slight_right": return "Slight right"
        case "more_right": return "More right"
        default: return key
        }
    }

    /// Manager bulk select: grant items for staff ids (all photos), de-duplicated, order kept.
    static func bulkGrantStaffIds(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.compactMap { raw in
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, seen.insert(id).inserted else { return nil }
            return id
        }
    }

    /// The grant route takes 1...200 items.
    static let maxGrantItems = 200

    static func grantBatches(_ ids: [String]) -> [[String]] {
        let clean = bulkGrantStaffIds(ids)
        return stride(from: 0, to: clean.count, by: maxGrantItems).map {
            Array(clean[$0..<min($0 + maxGrantItems, clean.count)])
        }
    }

    /// Cached "feature deployed" flag key, per staff member.
    static func supportedCacheKey(staffId: String) -> String { "lens.me.supported.\(staffId)" }
    static func taskCacheKey(staffId: String) -> String { "lens.me.task.\(staffId)" }
}
