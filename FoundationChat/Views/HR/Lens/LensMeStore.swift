import Foundation
import Observation

/// GET /api/lens/me for the signed-in staff member: drives the pinned Home
/// task, "My face enrollment" and whether the new Lens UI shows at all.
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

    @ObservationIgnored private var ownerStaffId: String?
    @ObservationIgnored private var lastSuccess: Date?
    @ObservationIgnored private var inFlight: Task<Void, Never>?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var showsHomeTask: Bool { LensSelfEnrollRules.isHomeCardVisible(supported: supported, task: task) }
    var homeTaskTitle: String? { LensSelfEnrollRules.homeCardTitle(supported: supported, task: task) }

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
        }
    }
}
