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
        check(R.canSelfRetake(pose: "more_left", grant: all), "all grant allows any pose")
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
        check(R.posesSummary(all: false, poses: ["more_right", "slight_left"]) == "Slight left, More right", "pose summary")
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
        check(R.poseKeys.count == 5 && R.requiredPoseKeys.count == 3, "pose table")

        print("Lens self-enroll rules (\(count) checks): manager gate, Home task, self actions, request validation: passed")
    }
}
