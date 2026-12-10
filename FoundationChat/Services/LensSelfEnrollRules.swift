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
    /// First enrollment: take the 3 photos, replace = false.
    var canEnrollFirst = false
    /// Open grant for all photos: take the 3 photos, replace = true.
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

/// What the full-screen enrollment gate offers.
nonisolated enum LensGateAction: Equatable, Sendable {
    /// Cached task; /me details not in yet (button waits).
    case loading
    /// First enrollment: take the 3 photos, replace = false.
    case enrollFull
    /// Grant for all photos: take the 3 photos, replace = true.
    case reenrollAll
    /// Grant for some poses: Capture / Retake each (single-pose path).
    case retakePoses([String])
    /// Task set but nothing the app can capture (no usable grant): ask the admin.
    case contactAdmin
}

/// One thumbnail in the approver's strip of a re-enroll request.
nonisolated struct LensRequestStripItem: Equatable, Sendable {
    let pose: String
    /// Index into the captures array the strip was built from.
    let captureIndex: Int
    /// The person asked to redo this photo (every photo when all = true).
    let highlighted: Bool
    /// A selected-poses request: photos not asked for are dimmed.
    let dimmed: Bool
}

/// Process-wide side-window ease (degrees), shared by the capture engine and
/// the upload paths. Starts 0; +8 (max 8) per Lens refusal of a side view.
nonisolated final class LensSideEase: @unchecked Sendable {
    static let shared = LensSideEase()
    private let lock = NSLock()
    private var value = 0.0

    var degrees: Double {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    var window: (min: Double, max: Double) { LensSelfEnrollRules.sideWindow(ease: degrees) }

    func noteSideRefusal() {
        lock.lock(); defer { lock.unlock() }
        value = LensSelfEnrollRules.easedAfterSideRefusal(value)
    }

    /// For tests.
    func reset() {
        lock.lock(); defer { lock.unlock() }
        value = 0
    }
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
    /// §7 pose keys the server knows, in the guided order. The more_* keys stay
    /// only so old five-photo enrollments still show and delete; new captures
    /// never ask for them.
    static let poseKeys = ["straight", "slight_left", "more_left", "slight_right", "more_right"]
    /// 10 Dec: the person takes 3 photos with the shutter: straight, left
    /// (sent as slight_left) and right (sent as slight_right).
    static let capturePoseKeys = ["straight", "slight_left", "slight_right"]
    /// All three are mandatory.
    static let requiredPoseKeys: Set<String> = ["straight", "slight_left", "slight_right"]

    // Shutter angle windows (|yaw| degrees as the engine reads it).
    /// Straight: |yaw| <= 8.
    static let straightMaxYaw = 8.0
    /// Left / right: a small turn, |yaw| 12..30 toward that side.
    static let turnMinYaw = 12.0
    static let turnMaxYaw = 30.0

    /// Does a head angle fit the asked pose (shutter enabled)? `side`: -1
    /// subject's left, +1 right, 0 none. Old more_* keys use the side window.
    static func shutterFits(pose: String?, absYaw yaw: Double, side: Int, ease: Double = 0) -> Bool {
        let yaw = abs(yaw)
        switch normalized(pose) {
        case "straight": return yaw <= straightMaxYaw
        case "slight_left": return side < 0 && yaw >= turnMinYaw && yaw <= turnMaxYaw
        case "slight_right": return side > 0 && yaw >= turnMinYaw && yaw <= turnMaxYaw
        case "more_left", "more_right":
            let window = sideWindow(ease: ease)
            let wanted = normalized(pose) == "more_left" ? -1 : 1
            return side == wanted && yaw >= window.min && yaw <= window.max
        default: return false
        }
    }

    /// Which way to guide the head for the asked pose: "less", "more",
    /// "other" (turned to the wrong side) or nil when the angle fits.
    static func shutterTurnHint(pose: String?, absYaw yaw: Double, side: Int, ease: Double = 0) -> String? {
        let yaw = abs(yaw)
        if shutterFits(pose: pose, absYaw: yaw, side: side, ease: ease) { return nil }
        let key = normalized(pose)
        if key == "straight" { return "less" }
        let wanted = key.hasSuffix("_left") ? -1 : 1
        if side == -wanted && yaw > straightMaxYaw { return "other" }
        let (lo, hi) = isSidePose(key) ? sideWindow(ease: ease) : (turnMinYaw, turnMaxYaw)
        if yaw < lo { return "more" }
        if yaw > hi { return "less" }
        return nil
    }

    /// Turned beyond the shutter window, or turned with the eyes / nose no
    /// longer both visible: "turn less".
    static func shutterNeedsTurnLess(absYaw: Double, landmarksOK: Bool, noseBetweenEyes: Bool) -> Bool {
        let yaw = abs(absYaw)
        if yaw > turnMaxYaw { return true }
        return yaw > straightMaxYaw && (!landmarksOK || !noseBetweenEyes)
    }

    /// Pose keys a saved-photos screen shows: the three capture poses, plus an
    /// old more_* pose only while a saved photo of it exists (guided order).
    static func displayPoseKeys(savedPoses: [String?]) -> [String] {
        let saved = Set(savedPoses.map { normalized($0) })
        return poseKeys.filter { capturePoseKeys.contains($0) || saved.contains($0) }
    }

    /// Known capture poses only (never the old more_* keys), guided order.
    static func capturablePoses(_ poses: [String]) -> [String] {
        orderedPoses(poses).filter { capturePoseKeys.contains($0) }
    }

    // Capture angle windows (8 Dec final, Android parity after the K13 test:
    // Lens answers NO_FACE for deep 3/4 turns, so side views capture small).
    /// Slight left / right: |yaw| 15..26.
    static let slightWindowMinYaw = 15.0
    static let slightWindowMaxYaw = 26.0
    /// More left / right base window: |yaw| 24..34; "turn less" above it.
    static let sideWindowMinYaw = 24.0
    static let sideWindowMaxYaw = 34.0
    static let sideTargetYaw = 37.0
    /// A new photo must differ this much in head angle from the ones already taken.
    static let poseSeparationDegrees = 6.0
    /// From this |yaw| the crop sent to Lens is wider (keeps the ear and back of the head).
    static let wideCropFromYaw = 28.0

    /// Self-adjusting side window: each Lens refusal of a side view eases the
    /// window down by `sideEaseStep`, at most `sideEaseMax` in total.
    static let sideEaseStep = 8.0
    static let sideEaseMax = 8.0

    static func sideWindow(ease: Double) -> (min: Double, max: Double) {
        let e = min(max(0, ease), sideEaseMax)
        return (sideWindowMinYaw - e, sideWindowMaxYaw - e)
    }

    static func easedAfterSideRefusal(_ ease: Double) -> Double {
        min(sideEaseMax, max(0, ease) + sideEaseStep)
    }

    static func isSidePose(_ pose: String?) -> Bool {
        let key = normalized(pose)
        return key == "more_left" || key == "more_right"
    }

    /// An upload where Lens refused at least one side view (eases the window).
    static func refusedSideView(failedPoses: [String?]) -> Bool {
        failedPoses.contains { isSidePose($0) }
    }

    /// Pose for a head angle (|yaw| degrees, side -1 left / +1 right / 0).
    /// When the asked pose is a side view and the angle is inside its (eased)
    /// window on the right side, the asked pose wins over the overlapping
    /// slight window.
    static func poseFor(absYaw yaw: Double, side: Int, asked: String?, ease: Double) -> String? {
        if yaw <= 5 { return "straight" }
        guard side != 0 else { return nil }
        let window = sideWindow(ease: ease)
        let inSide = yaw >= window.min && yaw <= window.max
        let sideKey = side < 0 ? "more_left" : "more_right"
        if inSide, normalized(asked) == sideKey { return sideKey }
        if yaw >= slightWindowMinYaw && yaw <= slightWindowMaxYaw { return side < 0 ? "slight_left" : "slight_right" }
        if inSide { return sideKey }
        return nil
    }

    /// Above the side-window start the face must still show both eyes with
    /// the nose between them; otherwise the head is turned too far: "turn less".
    static func sideViewNeedsTurnLess(absYaw: Double, landmarksOK: Bool, noseBetweenEyes: Bool, ease: Double) -> Bool {
        absYaw > sideWindow(ease: ease).min && (!landmarksOK || !noseBetweenEyes)
    }

    /// Per-photo message plus Lens's own reason when the server sends one.
    static func withLensReason(_ message: String, reason: String?) -> String {
        let raw = reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? message : "\(message) (Lens: \(raw))"
    }
    static let normalCropFactors = (width: 1.45, height: 1.6)
    static let sideCropFactors = (width: 1.8, height: 1.7)

    static func cropFactors(absYaw: Double) -> (width: Double, height: Double) {
        abs(absYaw) >= wideCropFromYaw ? sideCropFactors : normalCropFactors
    }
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
            : "One-time task: take 3 photos (straight, left and right) so the office cameras can recognise you."
    }

    static func isHomeCardVisible(supported: Bool, task raw: String?) -> Bool {
        homeCardTitle(supported: supported, task: raw) != nil
    }

    // MARK: Full-screen enrollment gate

    /// The gate covers the whole app while the signed-in staff member has a
    /// Lens task. Never when the feature isn't deployed (404 / unsupported).
    /// A task only remembered from an earlier launch blocks only while the
    /// phone is online and /me hasn't failed this launch: enrollment needs the
    /// network, and offline attendance must keep working. Once /me confirmed
    /// the task this launch, it blocks until the server clears it.
    static func gateRequired(
        supported: Bool,
        task raw: String?,
        confirmedThisLaunch: Bool,
        online: Bool,
        readFailedThisLaunch: Bool
    ) -> Bool {
        guard supported, task(raw) != nil else { return false }
        if confirmedThisLaunch { return true }
        return online && !readFailedThisLaunch
    }

    /// The capture the gate offers. `loaded`: /me answered this launch.
    static func gateAction(task raw: String?, grant: LensGrantFacts?, loaded: Bool) -> LensGateAction {
        guard loaded else { return .loading }
        if let grant {
            if grant.all { return .reenrollAll }
            let poses = capturablePoses(grant.poses)
            return poses.isEmpty ? .contactAdmin : .retakePoses(poses)
        }
        switch task(raw) {
        case "enroll": return .enrollFull
        case "reenroll": return .contactAdmin
        default: return .loading
        }
    }

    static func gateTitle(task raw: String?) -> String {
        task(raw) == "reenroll" ? "Re-enroll your face" : "Enroll your face"
    }

    static func gateReason(task raw: String?) -> String {
        task(raw) == "reenroll"
            ? "Your admin asked you to retake your face photos so the office cameras keep recognising you."
            : "Mconnect needs your face photos once so the office cameras can recognise you for attendance."
    }

    static let gateHelpLine = "Can't finish? Ask your admin to enroll you from Apps → HR → Lens."

    // MARK: Capture session targets

    /// All three photos are mandatory, so a full session (and Take photos
    /// again) skips nothing. Kept as a named rule so the policy is in one place.
    static let optionalPosesSkippedByDefault: Set<String> = []

    /// Poses a fresh full session asks for: straight, left, right.
    static func fullSessionPoses() -> [String] {
        capturePoseKeys.filter { !optionalPosesSkippedByDefault.contains($0) }
    }

    /// Poses already skipped when a full session starts.
    static func fullSessionSkipped() -> Set<String> { optionalPosesSkippedByDefault }

    /// Manager captures grid: the three capture poses offer Capture (empty) or
    /// Retake (has a photo); an old more_* photo can only be deleted.
    static func managerCanRetake(pose: String, hasPhoto: Bool) -> Bool {
        capturePoseKeys.contains(normalized(pose))
    }

    // MARK: Single-photo retake refused by Lens

    /// Error / per-photo codes meaning "Lens couldn't use this photo" (the
    /// staff member retakes), as opposed to network / busy / contact-admin.
    static let photoRefusalCodes: Set<String> = [
        "NO_USABLE_FACE", "PHOTO_NOT_USED", "PHOTOS_SHOW_DIFFERENT_PEOPLE", "NO_FACE",
        "BLURRY_OR_POOR_QUALITY_FACE", "FACE_TOO_SMALL", "INVALID_IMAGE", "NOT_SAME_PERSON"
    ]

    static func isPhotoRefusal(code: String?, failedCodes: [String?]) -> Bool {
        if let code, photoRefusalCodes.contains(code.uppercased()) { return true }
        return failedCodes.contains { $0.map { photoRefusalCodes.contains($0.uppercased()) } ?? false }
    }

    static let retakeRefusedTitle = "This photo could not be used"

    /// Never "Not enrolled": one refused retake doesn't touch the enrollment.
    static func retakeRefusedBody(pose: String) -> String {
        optionalPosesSkippedByDefault.contains(normalized(pose))
            ? "Lens could not use this side view (the head is turned too far or the face is not clear). It is optional, so your enrollment is not affected. Close this screen, or try again facing the camera."
            : "Lens could not use this photo. Face the camera in good light, keep other people out of the frame and take it again."
    }

    static func isOptionalPose(_ pose: String) -> Bool { optionalPosesSkippedByDefault.contains(normalized(pose)) }

    // MARK: Approver's photo strip

    /// Opacity of photos the request doesn't cover (selected-poses requests).
    static let stripDimOpacity = 0.55

    /// The person's saved photos for a request row: one per pose (the first
    /// capture of each pose: captures come newest first), guided order,
    /// unknown poses dropped. Requested poses highlighted (all when `all`);
    /// the others dimmed when only some poses were asked for.
    static func requestStrip(capturePoses: [String?], requestAll: Bool, requestPoses: [String]) -> [LensRequestStripItem] {
        var firstIndex: [String: Int] = [:]
        for (i, raw) in capturePoses.enumerated() {
            let key = normalized(raw)
            if poseKeys.contains(key), firstIndex[key] == nil { firstIndex[key] = i }
        }
        let asked = Set(orderedPoses(requestPoses))
        return poseKeys.compactMap { key in
            guard let index = firstIndex[key] else { return nil }
            let highlighted = requestAll || asked.contains(key)
            return LensRequestStripItem(pose: key, captureIndex: index, highlighted: highlighted, dimmed: !requestAll && !highlighted)
        }
    }

    /// Known pose keys only, de-duplicated, in the guided order.
    static func orderedPoses(_ poses: [String]) -> [String] {
        let wanted = Set(poses.map { normalized($0) })
        return poseKeys.filter { wanted.contains($0) }
    }

    /// The poses an open grant lets the staff member retake one by one.
    /// An all-photos grant is a full session instead, so none here.
    static func retakeablePoses(grant: LensGrantFacts?) -> [String] {
        guard let grant, !grant.all else { return [] }
        return capturablePoses(grant.poses)
    }

    static func canSelfRetake(pose: String, grant: LensGrantFacts?) -> Bool {
        guard let grant else { return false }
        if grant.all { return capturePoseKeys.contains(normalized(pose)) }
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

    /// "All photos" or the pose names, e.g. "Straight, Left".
    static func posesSummary(all: Bool, poses: [String]) -> String {
        if all { return "All photos" }
        let names = orderedPoses(poses).map(poseTitle)
        return names.isEmpty ? "No photos" : names.joined(separator: ", ")
    }

    static func poseTitle(_ key: String) -> String {
        switch normalized(key) {
        case "straight": return "Straight"
        case "slight_left": return "Left"
        case "more_left": return "More left"
        case "slight_right": return "Right"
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
