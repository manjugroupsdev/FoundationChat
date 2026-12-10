import Foundation

@main
struct LensSelfEnrollRulesTests {
    static func main() {
        typealias R = LensSelfEnrollRules
        var count = 0
        func check(_ condition: Bool, _ message: String) {
            precondition(condition, message)
            count += 1
        }

        // Managers: super admin (any case / spacing) or the explicit lens.reenroll grant.
        check(R.isManager(role: "super-admin", permissions: []), "super admin manages")
        check(R.isManager(role: " Super-Admin ", permissions: []), "role is case-insensitive")
        check(R.isManager(role: "staff", permissions: ["lens.reenroll"]), "lens.reenroll manages")
        check(!R.isManager(role: "admin", permissions: ["lens.enroll"]), "lens.enroll no longer shows others")
        check(!R.isManager(role: "hr-manager", permissions: ["staff.view"]), "other roles don't")
        check(!R.isManager(role: nil, permissions: []), "no role")

        // Staff list / tile: managers always; legacy lens.enroll only until /me is deployed.
        let legacy: Set<String> = ["lens.enroll"]
        check(R.showsStaffList(role: "staff", permissions: legacy, selfSupported: false), "legacy holder, unsupported: list")
        check(!R.showsStaffList(role: "staff", permissions: legacy, selfSupported: true), "legacy holder, supported: no list")
        check(R.showsStaffList(role: "super-admin", permissions: [], selfSupported: false), "super admin, unsupported: list")
        check(R.showsStaffList(role: "super-admin", permissions: [], selfSupported: true), "super admin, supported: list")
        check(R.showsStaffList(role: "staff", permissions: ["lens.reenroll"], selfSupported: false), "lens.reenroll, unsupported: list")
        check(R.showsStaffList(role: "staff", permissions: ["lens.reenroll"], selfSupported: true), "lens.reenroll, supported: list")
        check(!R.showsStaffList(role: "staff", permissions: [], selfSupported: false), "plain staff: no list")
        check(R.lensTile(role: "staff", permissions: legacy, selfSupported: false) == .staffList, "legacy tile before deploy")
        check(R.lensTile(role: "staff", permissions: legacy, selfSupported: true) == .myEnrollment, "legacy tile after deploy")
        check(R.lensTile(role: "staff", permissions: ["lens.reenroll"], selfSupported: true) == .staffList, "manager tile after deploy")
        check(R.lensTile(role: "staff", permissions: [], selfSupported: true) == .myEnrollment, "staff tile after deploy")
        check(R.lensTile(role: "staff", permissions: [], selfSupported: false) == nil, "staff: no tile before deploy")

        // Full-screen gate: when it blocks.
        func gate(_ supported: Bool, _ task: String?, confirmed: Bool, online: Bool, failed: Bool = false) -> Bool {
            R.gateRequired(supported: supported, task: task, confirmedThisLaunch: confirmed, online: online, readFailedThisLaunch: failed)
        }
        check(gate(true, "enroll", confirmed: true, online: true), "confirmed enroll task blocks")
        check(gate(true, "reenroll", confirmed: true, online: false), "confirmed task blocks even offline")
        check(!gate(true, nil, confirmed: true, online: true), "no task, no gate")
        check(!gate(false, "enroll", confirmed: true, online: true), "unsupported never blocks")
        check(!gate(false, "enroll", confirmed: false, online: true), "404 / unsupported cached never blocks")
        check(gate(true, "enroll", confirmed: false, online: true), "cached task blocks before /me answers when online")
        check(!gate(true, "enroll", confirmed: false, online: false), "offline + unconfirmed never blocks")
        check(!gate(true, "reenroll", confirmed: false, online: true, failed: true), "/me failed this launch, unconfirmed: no block")
        check(!gate(true, "done", confirmed: true, online: true), "unknown task no gate")

        // Full-screen gate: which capture it offers.
        check(R.gateAction(task: "enroll", grant: nil, loaded: false) == .loading, "not loaded yet")
        check(R.gateAction(task: "enroll", grant: nil, loaded: true) == .enrollFull, "first enrollment full turn")
        check(R.gateAction(task: "reenroll", grant: LensGrantFacts(all: true, poses: []), loaded: true) == .reenrollAll, "all grant")
        check(R.gateAction(task: "reenroll", grant: LensGrantFacts(all: false, poses: ["slight_right", "straight", "x"]), loaded: true)
              == .retakePoses(["straight", "slight_right"]), "granted poses, guided order")
        check(R.gateAction(task: "reenroll", grant: LensGrantFacts(all: false, poses: []), loaded: true) == .contactAdmin, "empty grant")
        check(R.gateAction(task: "reenroll", grant: nil, loaded: true) == .contactAdmin, "reenroll without grant")
        check(R.gateTitle(task: "enroll") == "Enroll your face" && R.gateTitle(task: "reenroll") == "Re-enroll your face", "gate titles")
        check(R.gateHelpLine.contains("Apps → HR → Lens"), "help line")

        // 10 Dec: 3 shutter photos (straight, left, right), all mandatory.
        check(R.fullSessionPoses() == ["straight", "slight_left", "slight_right"], "full session = straight, left, right")
        check(R.fullSessionSkipped().isEmpty, "nothing skipped")
        check(R.requiredPoseKeys == Set(R.capturePoseKeys), "all three required")
        check(!R.requiredPoseKeys.contains("more_left") && !R.requiredPoseKeys.contains("more_right"), "more_* never asked")

        // Shutter angles: straight |yaw| <= 8; left / right 12..30 toward that side.
        check(R.shutterFits(pose: "straight", absYaw: 0, side: 0), "straight centre")
        check(R.shutterFits(pose: "straight", absYaw: 8, side: -1), "straight edge 8, side ignored")
        check(!R.shutterFits(pose: "straight", absYaw: 8.5, side: 1), "straight past 8")
        check(R.shutterFits(pose: "slight_left", absYaw: 12, side: -1), "left from 12")
        check(R.shutterFits(pose: "slight_left", absYaw: 30, side: -1), "left up to 30")
        check(!R.shutterFits(pose: "slight_left", absYaw: 11.9, side: -1), "left below 12")
        check(!R.shutterFits(pose: "slight_left", absYaw: 30.5, side: -1), "left past 30")
        check(!R.shutterFits(pose: "slight_left", absYaw: 20, side: 1), "left needs the left side")
        check(R.shutterFits(pose: "slight_right", absYaw: 20, side: 1), "right 20")
        check(!R.shutterFits(pose: "slight_right", absYaw: 20, side: -1), "right needs the right side")
        check(!R.shutterFits(pose: "slight_right", absYaw: 20, side: 0), "no side, no turn")
        check(!R.shutterFits(pose: "bogus", absYaw: 0, side: 0), "unknown pose")
        check(R.shutterFits(pose: "more_left", absYaw: 30, side: -1, ease: 0), "old more_left keeps the side window")
        check(R.shutterTurnHint(pose: "straight", absYaw: 3, side: 1) == nil, "straight fits: no hint")
        check(R.shutterTurnHint(pose: "straight", absYaw: 15, side: 1) == "less", "straight turned: less")
        check(R.shutterTurnHint(pose: "slight_left", absYaw: 5, side: 0) == "more", "left from straight: more")
        check(R.shutterTurnHint(pose: "slight_left", absYaw: 20, side: 1) == "other", "left turned right: other way")
        check(R.shutterTurnHint(pose: "slight_right", absYaw: 35, side: 1) == "less", "right too far: less")
        check(R.shutterTurnHint(pose: "slight_right", absYaw: 18, side: 1) == nil, "right fits")
        check(R.shutterNeedsTurnLess(absYaw: 31, landmarksOK: true, noseBetweenEyes: true), "past 30: turn less")
        check(R.shutterNeedsTurnLess(absYaw: 20, landmarksOK: false, noseBetweenEyes: false), "turned, no landmarks: turn less")
        check(R.shutterNeedsTurnLess(absYaw: 20, landmarksOK: true, noseBetweenEyes: false), "turned, nose outside eyes: turn less")
        check(!R.shutterNeedsTurnLess(absYaw: 20, landmarksOK: true, noseBetweenEyes: true), "good small turn")
        check(!R.shutterNeedsTurnLess(absYaw: 5, landmarksOK: false, noseBetweenEyes: false), "straight: not this rule")

        // Saved photos: three capture poses, old more_* only while a photo exists.
        check(R.displayPoseKeys(savedPoses: []) == ["straight", "slight_left", "slight_right"], "new: three slots")
        check(R.displayPoseKeys(savedPoses: ["more_right", nil, " More_Left "]) == R.poseKeys, "old five-photo enrollment shows all")
        check(R.capturablePoses(["more_left", "slight_right", "straight"]) == ["straight", "slight_right"], "never capture more_*")
        // Single retake refused: never "Not enrolled"; side views read like any required pose.
        check(R.retakeRefusedTitle == "This photo could not be used", "refused title")
        for pose in R.poseKeys {
            check(R.retakeRefusedBody(pose: pose).hasPrefix("Lens could not use this photo. Face the camera"), "required body \(pose)")
            check(!R.isOptionalPose(pose), "\(pose) not optional")
        }
        // Side-view window, target, separation and the wider crop.
        check(R.sideWindowMinYaw == 24 && R.sideWindowMaxYaw == 34 && R.sideTargetYaw == 37, "side window 24..34, target 37")
        check(R.slightWindowMinYaw == 15 && R.slightWindowMaxYaw == 26, "slight window 15..26")
        check(R.poseSeparationDegrees == 6, "separation 6")
        check(R.cropFactors(absYaw: 27.9) == (width: 1.45, height: 1.6), "normal crop below 28")
        check(R.cropFactors(absYaw: 28) == (width: 1.8, height: 1.7), "wide crop from 28")
        check(R.cropFactors(absYaw: -30) == (width: 1.8, height: 1.7), "wide crop either side")

        // Self-adjusting side window.
        check(R.sideWindow(ease: 0) == (min: 24, max: 34), "base window")
        check(R.sideWindow(ease: 8) == (min: 16, max: 26), "eased window")
        check(R.sideWindow(ease: 20) == (min: 16, max: 26), "ease capped at 8")
        check(R.easedAfterSideRefusal(0) == 8 && R.easedAfterSideRefusal(8) == 8, "+8, max 8")
        check(R.refusedSideView(failedPoses: [nil, "more_right"]) && !R.refusedSideView(failedPoses: ["straight", "slight_left"]), "side refusal")
        let ease = LensSideEase.shared
        ease.reset()
        check(ease.degrees == 0 && ease.window == (min: 24, max: 34), "ease starts 0")
        ease.noteSideRefusal()
        check(ease.degrees == 8 && ease.window == (min: 16, max: 26), "one refusal eases 8")
        ease.noteSideRefusal()
        check(ease.degrees == 8, "never beyond 8")
        ease.reset()
        check(ease.degrees == 0, "reset")

        // Pose for an angle; the asked side view wins the overlap with slight.
        check(R.poseFor(absYaw: 3, side: -1, asked: "more_left", ease: 0) == "straight", "straight")
        check(R.poseFor(absYaw: 20, side: -1, asked: "slight_left", ease: 0) == "slight_left", "slight")
        check(R.poseFor(absYaw: 25, side: -1, asked: "slight_left", ease: 0) == "slight_left", "overlap, slight asked")
        check(R.poseFor(absYaw: 25, side: -1, asked: "more_left", ease: 0) == "more_left", "overlap, side asked wins")
        check(R.poseFor(absYaw: 25, side: 1, asked: "more_left", ease: 0) == "slight_right", "asked side must match")
        check(R.poseFor(absYaw: 30, side: 1, asked: "slight_right", ease: 0) == "more_right", "side window only")
        check(R.poseFor(absYaw: 35, side: 1, asked: "more_right", ease: 0) == nil, "above window")
        check(R.poseFor(absYaw: 18, side: -1, asked: "more_left", ease: 8) == "more_left", "eased window, asked side wins")
        check(R.poseFor(absYaw: 18, side: -1, asked: "slight_left", ease: 8) == "slight_left", "eased overlap, slight asked")
        check(R.poseFor(absYaw: 30, side: -1, asked: "more_left", ease: 8) == nil, "eased window top 26")
        check(R.poseFor(absYaw: 10, side: 0, asked: nil, ease: 0) == nil, "no side")

        // Side views still need both eyes and the nose between them.
        check(R.sideViewNeedsTurnLess(absYaw: 30, landmarksOK: false, noseBetweenEyes: false, ease: 0), "no landmarks: turn less")
        check(R.sideViewNeedsTurnLess(absYaw: 30, landmarksOK: true, noseBetweenEyes: false, ease: 0), "nose outside eyes: turn less")
        check(!R.sideViewNeedsTurnLess(absYaw: 30, landmarksOK: true, noseBetweenEyes: true, ease: 0), "good side view")
        check(!R.sideViewNeedsTurnLess(absYaw: 20, landmarksOK: false, noseBetweenEyes: false, ease: 0), "below side start: not this rule")
        check(R.sideViewNeedsTurnLess(absYaw: 20, landmarksOK: false, noseBetweenEyes: false, ease: 8), "eased start 16")

        // Lens reason suffix.
        check(R.withLensReason("Too blurred.", reason: " face_yaw_too_large ") == "Too blurred. (Lens: face_yaw_too_large)", "reason appended")
        check(R.withLensReason("Too blurred.", reason: nil) == "Too blurred.", "old server unchanged")
        check(R.withLensReason("Too blurred.", reason: "  ") == "Too blurred.", "blank reason ignored")
        check(R.cropFactors(absYaw: 0) == (width: 1.45, height: 1.6), "straight normal crop")
        check(R.isPhotoRefusal(code: "NO_USABLE_FACE", failedCodes: []), "refusal code")
        check(R.isPhotoRefusal(code: nil, failedCodes: [nil, "no_face"]), "per-photo refusal code")
        check(!R.isPhotoRefusal(code: "LENS_NOT_READY", failedCodes: []), "busy is not a refusal")
        check(!R.isPhotoRefusal(code: "FACE_MATCHES_ANOTHER_PERSON", failedCodes: []), "contact-admin is not a refusal")

        // Manager captures grid: the three capture slots offer Capture / Retake;
        // an old more_* photo is delete-only.
        for pose in R.capturePoseKeys {
            check(R.managerCanRetake(pose: pose, hasPhoto: false), "\(pose) empty: Capture")
            check(R.managerCanRetake(pose: pose, hasPhoto: true), "\(pose) with photo: Retake")
        }
        check(!R.managerCanRetake(pose: "more_left", hasPhoto: true), "old more_left: no retake")

        // Approver's strip: guided order, one per pose (newest first), highlight / dim.
        let caps: [String?] = ["slight_right", "straight", "bogus", nil, "straight", "more_left"]
        var strip = R.requestStrip(capturePoses: caps, requestAll: false, requestPoses: ["straight", "more_right"])
        check(strip.map(\.pose) == ["straight", "more_left", "slight_right"], "strip guided order, unknown dropped")
        check(strip.map(\.captureIndex) == [1, 5, 0], "first (newest) capture per pose")
        check(strip[0].highlighted && !strip[0].dimmed, "asked pose highlighted")
        check(!strip[1].highlighted && strip[1].dimmed && strip[2].dimmed, "other poses dimmed")
        strip = R.requestStrip(capturePoses: caps, requestAll: true, requestPoses: [])
        check(strip.allSatisfy { $0.highlighted && !$0.dimmed }, "all request: every photo highlighted")
        check(R.requestStrip(capturePoses: [], requestAll: true, requestPoses: []).isEmpty, "no saved photos")
        strip = R.requestStrip(capturePoses: [" Slight_Left "], requestAll: false, requestPoses: ["SLIGHT_LEFT"])
        check(strip.count == 1 && strip[0].highlighted, "pose keys normalised")
        check(R.stripDimOpacity > 0.5 && R.stripDimOpacity < 0.6, "dim ~55%")

        // Task normalisation and the pinned Home card.
        check(R.task("enroll") == "enroll", "enroll")
        check(R.task(" Reenroll ") == "reenroll", "reenroll trimmed")
        check(R.task(nil) == nil && R.task("") == nil && R.task("done") == nil, "unknown = no task")
        check(R.homeCardTitle(supported: true, task: "enroll") == "Enroll your face for Lens", "enroll card")
        check(R.homeCardTitle(supported: true, task: "reenroll") == "Re-enroll your face photos", "reenroll card")
        check(R.homeCardTitle(supported: true, task: nil) == nil, "no task, no card")
        check(R.homeCardTitle(supported: false, task: "enroll") == nil, "not deployed, no card")
        check(R.isHomeCardVisible(supported: true, task: "reenroll"), "visible")
        check(!R.isHomeCardVisible(supported: false, task: "reenroll"), "hidden until deployed")
        check(R.homeCardSubtitle(task: "reenroll").contains("re-enroll"), "reenroll subtitle")
        check(R.homeCardSubtitle(task: "enroll").contains("One-time"), "enroll subtitle")

        // Self actions: first enrollment.
        var a = R.selfActions(task: "enroll", grant: nil, request: nil, hasPhotosOrEnrollment: false)
        check(a.canEnrollFirst && !a.canReenrollAll && a.retakePoses.isEmpty, "first enroll only")
        check(!a.canRequest && !a.canCancelRequest && a.rejectionNote == nil, "no request on first enroll")

        // Enrolled, nothing open: may request.
        a = R.selfActions(task: nil, grant: nil, request: nil, hasPhotosOrEnrollment: true)
        check(!a.canEnrollFirst && !a.canReenrollAll && a.retakePoses.isEmpty, "no self re-enroll without grant")
        check(a.canRequest, "can request")
        // Nothing enrolled and no task (rollout paused): nothing to request.
        a = R.selfActions(task: nil, grant: nil, request: nil, hasPhotosOrEnrollment: false)
        check(!a.canRequest && !a.canEnrollFirst, "rollout paused, nothing to do")

        // Open all-photos grant: full re-enroll with replace.
        let all = LensGrantFacts(all: true, poses: [])
        a = R.selfActions(task: "reenroll", grant: all, request: nil, hasPhotosOrEnrollment: true)
        check(a.canReenrollAll && a.retakePoses.isEmpty && !a.canRequest && !a.canEnrollFirst, "all grant")

        // Partial grant: retake only the granted poses, guided order, unknown dropped.
        let some = LensGrantFacts(all: false, poses: ["slight_right", "STRAIGHT", "bogus", "straight"])
        a = R.selfActions(task: "reenroll", grant: some, request: nil, hasPhotosOrEnrollment: true)
        check(!a.canReenrollAll && a.retakePoses == ["straight", "slight_right"], "granted poses only")
        check(!a.canRequest, "no request while grant open")
        check(R.retakeablePoses(grant: some) == ["straight", "slight_right"], "retakeable poses")
        check(R.retakeablePoses(grant: all).isEmpty, "all grant is a full turn, not retakes")
        check(R.retakeablePoses(grant: nil).isEmpty, "no grant")
        check(R.canSelfRetake(pose: "straight", grant: some), "granted pose")
        check(!R.canSelfRetake(pose: "slight_left", grant: some), "not granted pose")
        check(R.canSelfRetake(pose: "slight_left", grant: all), "all grant allows the capture poses")
        check(!R.canSelfRetake(pose: "more_left", grant: all), "never an old more_* pose")
        check(R.retakeablePoses(grant: LensGrantFacts(all: false, poses: ["more_left", "straight"])) == ["straight"], "grant drops more_*")
        check(R.gateAction(task: "reenroll", grant: LensGrantFacts(all: false, poses: ["more_right"]), loaded: true) == .contactAdmin,
              "only more_* granted: ask the admin")
        check(!R.canSelfRetake(pose: "straight", grant: nil), "no grant no retake")
        // Partial grant whose poses are all unknown offers nothing (server would refuse).
        a = R.selfActions(task: "reenroll", grant: LensGrantFacts(all: false, poses: []), request: nil, hasPhotosOrEnrollment: true)
        check(!a.canReenrollAll && a.retakePoses.isEmpty, "empty partial grant offers nothing")

        // Pending request: cancel, no new request.
        let pending = LensRequestFacts(status: "Pending", all: false, poses: ["straight"])
        a = R.selfActions(task: nil, grant: nil, request: pending, hasPhotosOrEnrollment: true)
        check(a.canCancelRequest && !a.canRequest && a.rejectionNote == nil, "pending request")

        // Rejected: may ask again; the note shows.
        let rejected = LensRequestFacts(status: "rejected", all: true, poses: [], decisionNote: "  Photos look fine ")
        a = R.selfActions(task: nil, grant: nil, request: rejected, hasPhotosOrEnrollment: true)
        check(a.canRequest && !a.canCancelRequest && a.rejectionNote == "Photos look fine", "rejected note")
        let rejectedNoNote = LensRequestFacts(status: "rejected", all: true, poses: [])
        a = R.selfActions(task: nil, grant: nil, request: rejectedNoNote, hasPhotosOrEnrollment: true)
        check(a.rejectionNote == "", "rejected without note")
        // A rejection is not shown once a grant is open.
        a = R.selfActions(task: "reenroll", grant: all, request: rejected, hasPhotosOrEnrollment: true)
        check(a.rejectionNote == nil, "grant hides old rejection")

        // Request validation.
        check(R.validateRequest(all: true, poses: [], reason: "  ") == .valid(all: true, poses: [], reason: nil), "all, no reason")
        check(R.validateRequest(all: true, poses: ["bogus"], reason: "Beard") == .valid(all: true, poses: [], reason: "Beard"), "all ignores poses")
        check(R.validateRequest(all: false, poses: [], reason: "") == .noPoses, "empty poses")
        check(R.validateRequest(all: false, poses: ["sideways"], reason: "") == .unknownPose, "unknown pose")
        check(R.validateRequest(all: false, poses: ["slight_right", "straight"], reason: " Blurry ")
              == .valid(all: false, poses: ["straight", "slight_right"], reason: "Blurry"), "ordered + trimmed")
        let long = String(repeating: "a", count: 301)
        check(R.validateRequest(all: true, poses: [], reason: long) == .reasonTooLong, "301 too long")
        let edge = "  " + String(repeating: "b", count: 300) + "  "
        check(R.validateRequest(all: true, poses: [], reason: edge) == .valid(all: true, poses: [], reason: String(repeating: "b", count: 300)), "300 trimmed ok")
        check(R.reasonCharactersLeft(" abc ") == 297, "chars left")
        check(R.reasonCharactersLeft(long) == -1, "over limit")

        // Summaries and titles.
        check(R.posesSummary(all: true, poses: ["straight"]) == "All photos", "all summary")
        check(R.posesSummary(all: false, poses: ["more_right", "slight_left"]) == "Left, More right", "pose summary")
        check(R.poseTitle("slight_left") == "Left" && R.poseTitle("slight_right") == "Right", "left / right titles")
        check(R.posesSummary(all: false, poses: []) == "No photos", "empty summary")
        check(R.poseTitle("more_left") == "More left", "pose title")

        // Bulk grant ids: trimmed, unique, batched to 200.
        check(R.bulkGrantStaffIds([" a", "b", "a", "", "c "]) == ["a", "b", "c"], "dedupe ids")
        let many = (0..<450).map { "s\($0)" }
        let batches = R.grantBatches(many)
        check(batches.count == 3 && batches[0].count == 200 && batches[2].count == 50, "batches of 200")
        check(R.grantBatches([]).isEmpty, "no batches")

        // Cache keys are per staff member.
        check(R.supportedCacheKey(staffId: "j9") != R.supportedCacheKey(staffId: "k1"), "per staff cache")
        check(R.poseKeys.count == 5 && R.capturePoseKeys.count == 3 && R.requiredPoseKeys.count == 3, "pose table")
        check(R.homeCardSubtitle(task: "enroll").contains("take 3 photos (straight, left and right)"), "home card copy")

        print("Lens self-enroll rules (\(count) checks): manager gate, Home task, self actions, request validation: passed")
    }
}
