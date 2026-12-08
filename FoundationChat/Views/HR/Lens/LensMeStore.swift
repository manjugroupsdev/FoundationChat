import Foundation
import Network
import Observation

/// GET /api/lens/me for the signed-in staff member: drives the full-screen
/// enrollment gate, "My face enrollment" and whether the new Lens UI shows at all.
///
/// The route is new. Until the backend is deployed it answers 404: then
/// `supported` stays false and every new piece of UI stays hidden, quietly
/// (no error, no Floater). `supported` and the last `task` are cached per
/// staff member so Home paints the card instantly and the App Library tile
/// only appears once /me has succeeded at least once.
@MainActor
@Observable
final class LensMeStore {
    static let shared = LensMeStore()

    private(set) var me: LensMe?
    private(set) var supported = false
    /// Last known task ("enroll" / "reenroll" / nil), cached across launches.
    private(set) var task: String?
    private(set) var isLoading = false
    /// Set when the last read failed for a reason other than "not deployed".
    private(set) var lastError: String?
    /// A /me read failed this launch before any success (offline / server error).
    private(set) var readFailedThisLaunch = false
    /// Network path is usable (NWPathMonitor). False until the first update.
    private(set) var online = false

    @ObservationIgnored private var ownerStaffId: String?
    @ObservationIgnored private var lastSuccess: Date?
    @ObservationIgnored private var inFlight: Task<Void, Never>?
    private let defaults: UserDefaults
    @ObservationIgnored private let pathMonitor = NWPathMonitor()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let usable = path.status == .satisfied
            Task { @MainActor in
                guard let self, self.online != usable else { return }
                self.online = usable
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "com.manju.lens.me.path", qos: .utility))
    }

    /// The full-screen enrollment gate must cover the app now (LensSelfEnrollRules.gateRequired).
    var gateRequired: Bool {
        LensSelfEnrollRules.gateRequired(
            supported: supported,
            task: task,
            confirmedThisLaunch: me != nil,
            online: online,
            readFailedThisLaunch: readFailedThisLaunch
        )
    }

    var gateAction: LensGateAction {
        LensSelfEnrollRules.gateAction(task: task, grant: me?.reenroll?.facts, loaded: me != nil)
    }

    /// The signed-in staff member as the shared capture flow expects.
    func selfStaff(_ authStore: AuthStore) -> LensStaff {
        let user = authStore.currentSession?.user
        let captures = me?.captures ?? []
        return LensStaff(
            staffId: me?.staffId ?? Self.staffKey(authStore) ?? "",
            employeeCode: me?.employeeCode ?? user?.employeeId,
            name: me?.name ?? user?.name,
            department: user?.department,
            designation: user?.designation,
            photoUrl: user?.photo,
            enrollment: me?.enrollment,
            savedPhotos: captures.count,
            pendingPhotos: captures.filter { !$0.inLens }.count
        )
    }


    static func staffKey(_ authStore: AuthStore) -> String? {
        let user = authStore.currentSession?.user
        let id = (user?.staffId ?? user?._id)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return id.isEmpty ? nil : id
    }

    /// Switch the cached state to the signed-in staff member (cheap; call from body/onAppear).
    func bind(_ authStore: AuthStore) {
        let staffId = Self.staffKey(authStore)
        guard staffId != ownerStaffId else { return }
        inFlight?.cancel()
        inFlight = nil
        ownerStaffId = staffId
        me = nil
        lastSuccess = nil
        lastError = nil
        readFailedThisLaunch = false
        if let staffId {
            supported = defaults.bool(forKey: LensSelfEnrollRules.supportedCacheKey(staffId: staffId))
            task = supported ? LensSelfEnrollRules.task(defaults.string(forKey: LensSelfEnrollRules.taskCacheKey(staffId: staffId))) : nil
        } else {
            supported = false
            task = nil
        }
    }

    /// Reads /me. Non-forced calls within 20 s of a success reuse it.
    func refresh(_ authStore: AuthStore, force: Bool = false) async {
        bind(authStore)
        guard authStore.status == .signedIn, let token = authStore.currentSession?.token, let staffId = ownerStaffId else { return }
        if !force, let lastSuccess, Date().timeIntervalSince(lastSuccess) < 20 { return }
        if let inFlight {
            await inFlight.value
            if !force { return }
        }
        let work = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.load(token: token, staffId: staffId)
        }
        inFlight = work
        await work.value
        if ownerStaffId == staffId { inFlight = nil }
    }

    private func load(token: String, staffId: String) async {
        isLoading = true
        defer { isLoading = false }
        do {
            let value = try await LensEnrollmentAPIService.me(token: token)
            guard ownerStaffId == staffId, !Task.isCancelled else { return }
            me = value
            supported = true
            task = value.normalizedTask
            lastSuccess = Date()
            lastError = nil
            readFailedThisLaunch = false
            defaults.set(true, forKey: LensSelfEnrollRules.supportedCacheKey(staffId: staffId))
            defaults.set(task, forKey: LensSelfEnrollRules.taskCacheKey(staffId: staffId))
        } catch let error as LensEnrollError where error.status == 404 {
            // Not deployed (or rolled back): hide everything, quietly.
            guard ownerStaffId == staffId else { return }
            me = nil
            supported = false
            task = nil
            lastError = nil
            defaults.removeObject(forKey: LensSelfEnrollRules.supportedCacheKey(staffId: staffId))
            defaults.removeObject(forKey: LensSelfEnrollRules.taskCacheKey(staffId: staffId))
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            // Offline / busy: keep the cached state; the screens decide whether to say so.
            guard ownerStaffId == staffId else { return }
            lastError = error.localizedDescription
            if me == nil { readFailedThisLaunch = true }
        }
    }
}
