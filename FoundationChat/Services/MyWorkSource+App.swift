import Foundation

// MMS-328: app wiring for My Work and the outcome sheet. Every read and write
// goes through the app's existing telecaller-core client
// (TelecallerCoreService: MMS session → core JWT exchange, one retry on
// unauthorized, `callEnvelope`), like the Android port's TelecallerCore
// facade. Same core APIs as Airix eb1ecc5, all registered in MMS core
// (internal/app/app.go): mywork getMyMission / searchMyMission /
// getMyMissionStaffDirectory, dashboard overview, leads getPhoneTimeline /
// getCallVerificationById / update, followups availableSlots / createRow /
// updateRow, outcomes save (idempotencyKey inside `data`). No Airix
// bootstrap, Convex org-type catalogue, profile save or field-visit history.

/// Core calls for My Work: `data` is any Encodable (nil fields omitted), the
/// reply's `data` comes back as raw JSON (object, array, string or null).
nonisolated enum MyWorkCore {
    static func call<D: Encodable & Sendable>(
        _ auth: AuthStore,
        _ namespace: String,
        _ apiName: String,
        data: D,
        idempotencyKey: String? = nil
    ) async throws -> MyWorkJSON {
        let token = await MainActor.run { auth.currentSession?.token }
        return try await call(token: token, namespace, apiName, data: data, idempotencyKey: idempotencyKey)
    }

    /// eb1ecc5 request ownership: the read runs with the session it was
    /// started for, and only while that session is still the signed-in one.
    static func call<D: Encodable & Sendable>(
        _ auth: AuthStore,
        session: MyWorkSessionIdentity?,
        _ namespace: String,
        _ apiName: String,
        data: D
    ) async throws -> MyWorkJSON {
        guard let session else { throw MyWorkCoreError.notSignedIn }
        guard !Task.isCancelled, await MainActor.run(body: { MyWorkSessionIdentity.live(auth) == session }) else {
            throw CancellationError()
        }
        return try await call(token: session.token, namespace, apiName, data: data, idempotencyKey: nil)
    }

    private static func call<D: Encodable & Sendable>(
        token: String?,
        _ namespace: String,
        _ apiName: String,
        data: D,
        idempotencyKey: String?
    ) async throws -> MyWorkJSON {
        guard let token, !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MyWorkCoreError.notSignedIn
        }
        let encoded = try JSONEncoder().encode(data)
        var body = (try? JSONSerialization.jsonObject(with: encoded)) as? [String: Any] ?? [:]
        if let idempotencyKey { body["idempotencyKey"] = idempotencyKey }
        let reply: Data
        do {
            reply = try await TelecallerCoreService.shared.callEnvelope(
                session: token, namespace: namespace, apiName: apiName, data: body
            )
        } catch let failure as TelecallerCoreService.CoreError {
            switch failure {
            case .request(let message, let status, _, _):
                throw MyWorkCoreError.from(status: status, message: message)
            case .message(let message):
                throw MyWorkCoreError.from(status: nil, message: message)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let failure as URLError where failure.code == .cancelled {
            throw CancellationError()
        } catch {
            throw MyWorkCoreError.transient("Check your connection and try again.")
        }
        guard let envelope = MyWorkJSON.parse(reply)?.object else {
            throw MyWorkCoreError.transient("Telecaller is unavailable right now. Please try again.")
        }
        return envelope["data"] ?? .null
    }

    /// Staff id core uses for own-scope reads (MMS staff id, else the user id).
    static func staffId(_ auth: AuthStore) async -> String? {
        await MainActor.run { MyWorkSessionIdentity.staffID(auth) }
    }
}

extension MyWorkSessionIdentity {
    /// The signed-in MMS session (primary AuthStore only), or nil.
    @MainActor static func live(_ auth: AuthStore) -> MyWorkSessionIdentity? {
        create(token: auth.currentSession?.token, staffID: staffID(auth), authority: AppConfig.baseURL)
    }

    @MainActor static func staffID(_ auth: AuthStore) -> String? {
        let user = auth.currentSession?.user
        let staff = user?.staffId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !staff.isEmpty { return staff }
        let id = user?._id.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return id.isEmpty ? nil : id
    }
}

/// `data` for core calls that take no arguments: encodes to `{}`.
nonisolated struct MyWorkNoData: Encodable, Sendable {}

/// Core reads for My Work (Android CoreMyWorkSource; eb1ecc5 session-owned reads).
nonisolated struct CoreMyWorkSource: MyWorkSource {
    let auth: AuthStore

    func mission(_ request: MissionRequest) async throws -> MyWorkJSON {
        try await MyWorkCore.call(auth, "mywork", "getMyMission", data: request)
    }

    func search(_ request: MissionSearchRequest) async throws -> MyWorkJSON {
        try await MyWorkCore.call(auth, "mywork", "searchMyMission", data: request)
    }

    func timeline(_ request: LeadTimelineRequest) async throws -> MyWorkJSON {
        try await MyWorkCore.call(auth, "leads", "getPhoneTimeline", data: request)
    }

    func dayStats(_ request: DayStatsRequest) async throws -> MyWorkJSON {
        try await MyWorkCore.call(auth, "dashboard", "overview", data: request)
    }

    func mission(_ request: MissionRequest, session: MyWorkSessionIdentity?) async throws -> MyWorkJSON {
        try await MyWorkCore.call(auth, session: session, "mywork", "getMyMission", data: request)
    }

    func search(_ request: MissionSearchRequest, session: MyWorkSessionIdentity?) async throws -> MyWorkJSON {
        try await MyWorkCore.call(auth, session: session, "mywork", "searchMyMission", data: request)
    }

    func timeline(_ request: LeadTimelineRequest, session: MyWorkSessionIdentity?) async throws -> MyWorkJSON {
        try await MyWorkCore.call(auth, session: session, "leads", "getPhoneTimeline", data: request)
    }

    func dayStats(_ request: DayStatsRequest, session: MyWorkSessionIdentity?) async throws -> MyWorkJSON {
        try await MyWorkCore.call(auth, session: session, "dashboard", "overview", data: request)
    }

    /// Read-only call verification history for the selected lead.
    func verification(_ request: LeadVerificationRequest, session: MyWorkSessionIdentity?) async throws -> MyWorkJSON {
        guard !request.leadId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw LeadWorkspaceError.unavailable }
        return try await MyWorkCore.call(auth, session: session, "leads", "getCallVerificationById", data: request)
    }

    /// Core scopes the list (own / team subtree / all) from the JWT.
    func staffDirectory() async throws -> MyWorkJSON {
        try await MyWorkCore.call(auth, "mywork", "getMyMissionStaffDirectory", data: MyWorkNoData())
    }
}

extension MyWorkFilterCatalog {
    static func live(_ auth: AuthStore) -> MyWorkFilterCatalog {
        MyWorkFilterCatalog(source: CoreMyWorkSource(auth: auth))
    }
}

extension MyWorkStore {
    static func live(_ auth: AuthStore) -> MyWorkStore {
        MyWorkStore(source: CoreMyWorkSource(auth: auth), cache: LocalMyWorkCache(auth: auth),
                    session: { MyWorkSessionIdentity.live(auth) })
    }
}

/// Page 1 per signed-in staff and API origin (eb1ecc5 ScopedMyWorkCache);
/// old unattributed keys are neither read nor changed.
struct LocalMyWorkCache: MyWorkCache {
    let auth: AuthStore

    private var scoped: ScopedMyWorkCache {
        ScopedMyWorkCache(current: { MyWorkSessionIdentity.live(auth) },
            read: { LocalCache.get($0, as: MyWorkJSON.self) },
            write: { LocalCache.put($0, $1) })
    }

    func load(_ viewKey: String) -> MyWorkJSON? { nil }
    func save(_ viewKey: String, _ page: MyWorkJSON) {}
    func load(_ viewKey: String, session: MyWorkSessionIdentity?) -> MyWorkJSON? {
        scoped.load(viewKey, session: session)
    }
    func save(_ viewKey: String, _ page: MyWorkJSON, session: MyWorkSessionIdentity?) {
        scoped.save(viewKey, page, session: session)
    }
}

/// The outcome sheet's core calls (Android CoreOutcomeSource).
nonisolated struct CoreOutcomeSource: OutcomeSource {
    let auth: AuthStore

    func staffId() async -> String? {
        await MyWorkCore.staffId(auth)
    }

    func sessionIdentity() async -> String? {
        await MainActor.run { auth.currentSession?.token }
    }

    func availableSlots(_ request: FollowUpSlotsRequest) async throws -> [FollowUpSlot] {
        OutcomeParsers.slots(try await MyWorkCore.call(auth, "followups", "availableSlots", data: request))
    }

    func createFollowUp(_ request: FollowUpCreateRequest) async throws -> String {
        let reply = try await MyWorkCore.call(auth, "followups", "createRow", data: request)
        guard let id = OutcomeParsers.followUpId(reply) else { throw OutcomeFollowUpNotCreated() }
        return id
    }

    func updateLeadStatus(_ request: LeadStatusUpdateRequest) async throws {
        _ = try await MyWorkCore.call(auth, "leads", "update", data: request)
    }

    func saveOutcome(_ request: OutcomeSaveRequest, idempotencyKey: String) async throws -> OutcomeReceipt {
        OutcomeParsers.receipt(try await MyWorkCore.call(
            auth, "outcomes", "save", data: request, idempotencyKey: idempotencyKey
        ))
    }

    func rescheduleFollowUp(_ request: FollowUpRescheduleRequest) async throws {
        _ = try await MyWorkCore.call(auth, "followups", "updateRow", data: request)
    }
}
