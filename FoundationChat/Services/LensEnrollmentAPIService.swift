import Foundation

// Lens staff face enrollment. The phone never talks to the Lens service and
// never sees its key: it sends the picked photos to our server, which checks
// `lens.enroll` (or super admin) and forwards them with the key.
//
//   GET  /api/lens/staff?search=&cursor=&limit=30
//   POST /api/lens/enroll   { staffId, replace, photos: [{ pose, mimeType, dataBase64 }] }
//   POST /api/lens/enroll/pending   { staffId }   (send photos saved while Lens was down)
//   GET  /api/lens/captures?staffId=   (saved photos)
//   POST /api/lens/captures/delete   { captureId } | { staffId, all: true }   (never Lens)
//   POST /api/lens/captures/retake   { staffId, photo: { pose, mimeType, dataBase64 } }
//
// Self-enrollment / controlled re-enroll (docs/lens-self-enrollment-web-api.md).
// 404 on GET /api/lens/me = not deployed: the apps hide all of this.
//   GET  /api/lens/me
//   POST /api/lens/reenroll/request          { all, poses, reason }
//   POST /api/lens/reenroll/request/cancel   { requestId }
//   GET  /api/lens/reenroll/requests?status=pending|all&cursor=&limit=
//   POST /api/lens/reenroll/requests/decide  { requestId, approve, note }
//   POST /api/lens/reenroll/grant            { items: [{ staffId, all, poses }], note }
//   POST /api/lens/reenroll/revoke           { staffIds }
// Every new field is optional so old / partial server JSON still decodes.

/// An open re-enroll grant (`reenroll` in /me, staff and captures).
nonisolated struct LensReenrollGrant: Decodable, Sendable, Equatable {
    let grantId: String?
    let all: Bool?
    let poses: [String]?
    let note: String?
    let grantedByName: String?
    let grantedAt: Double?

    var facts: LensGrantFacts { LensGrantFacts(all: all ?? false, poses: poses ?? []) }
    var summary: String { LensSelfEnrollRules.posesSummary(all: all ?? false, poses: poses ?? []) }
}

/// A re-enroll request (`request` in /me, `reenrollRequest` on staff / captures).
nonisolated struct LensReenrollRequest: Decodable, Sendable, Equatable {
    let requestId: String?
    let status: String?
    let all: Bool?
    let poses: [String]?
    let reason: String?
    let requestedAt: Double?
    let decidedByName: String?
    let decidedAt: Double?
    let decisionNote: String?

    var facts: LensRequestFacts {
        LensRequestFacts(status: status ?? "", all: all ?? false, poses: poses ?? [], decisionNote: decisionNote)
    }
    var isPending: Bool { facts.isPending }
    var summary: String { LensSelfEnrollRules.posesSummary(all: all ?? false, poses: poses ?? []) }
}

/// GET /api/lens/me: the signed-in staff member's own Lens state.
nonisolated struct LensMe: Decodable, Sendable, Equatable {
    let success: Bool?
    let staffId: String?
    let employeeCode: String?
    let name: String?
    let canManage: Bool?
    let selfEnrollRequired: Bool?
    let task: String?
    let enrollment: LensStaffEnrollment?
    let captures: [LensCapture]?
    let reenroll: LensReenrollGrant?
    let request: LensReenrollRequest?

    var normalizedTask: String? { LensSelfEnrollRules.task(task) }
}

/// One row of the managers' request queue.
nonisolated struct LensRequestQueueItem: Decodable, Sendable, Equatable, Identifiable {
    let requestId: String?
    let staffId: String?
    let employeeCode: String?
    let name: String?
    let department: String?
    let designation: String?
    let photoUrl: String?
    let all: Bool?
    let poses: [String]?
    let reason: String?
    let requestedAt: Double?
    let status: String?

    var id: String { requestId ?? "\(staffId ?? "?")-\(requestedAt ?? 0)" }
    var isPending: Bool { LensSelfEnrollRules.normalized(status) == "pending" }
    var summary: String { LensSelfEnrollRules.posesSummary(all: all ?? false, poses: poses ?? []) }
    var displayName: String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "Unnamed staff" : trimmed
    }
    var initials: String {
        let parts = displayName.split(whereSeparator: { $0 == " " || $0 == "." }).prefix(2)
        let letters = parts.compactMap { $0.first.map(String.init) }.joined()
        return letters.isEmpty ? "?" : letters.uppercased()
    }
}

nonisolated struct LensRequestsPage: Decodable, Sendable {
    let items: [LensRequestQueueItem]?
    let nextCursor: String?
    let pendingCount: Int?
}

nonisolated struct LensGrantSkip: Decodable, Sendable, Equatable {
    let staffId: String?
    let reason: String?
}

nonisolated struct LensGrantResult: Decodable, Sendable {
    let granted: Int?
    let skipped: [LensGrantSkip]?
}

nonisolated struct LensRevokeResult: Decodable, Sendable {
    let revoked: Int?
}

nonisolated struct LensRequestResult: Decodable, Sendable {
    let request: LensReenrollRequest?
}

/// One staff member in POST /api/lens/reenroll/grant.
nonisolated struct LensGrantItem: Sendable, Equatable {
    let staffId: String
    let all: Bool
    let poses: [String]

    var json: [String: Any] {
        all ? ["staffId": staffId, "all": true] : ["staffId": staffId, "all": false, "poses": poses]
    }
}

nonisolated struct LensStaffEnrollment: Decodable, Sendable, Equatable {
    let faceSamples: Int?
    let enrolledAt: Double?
    let enrolledByName: String?
    let lastAddedSamples: Int?
}

nonisolated struct LensStaff: Decodable, Identifiable, Sendable, Equatable {
    let staffId: String
    let employeeCode: String?
    let name: String?
    let department: String?
    let designation: String?
    let photoUrl: String?
    let enrollment: LensStaffEnrollment?
    /// Live photos saved on the profile, and how many still wait for Lens.
    let savedPhotos: Int?
    let pendingPhotos: Int?
    /// Open re-enroll grant / pending request (new server only).
    var reenroll: LensReenrollGrant? = nil
    var reenrollRequest: LensReenrollRequest? = nil

    var id: String { staffId }
    var hasOpenReenroll: Bool { reenroll != nil }
    var hasPendingRequest: Bool { reenrollRequest?.isPending == true }
    var waitingPhotos: Int { pendingPhotos ?? 0 }

    var displayName: String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "Unnamed staff" : trimmed
    }

    var code: String? {
        let trimmed = employeeCode?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    var canEnroll: Bool { code != nil }
    var isEnrolled: Bool { (enrollment?.faceSamples ?? 0) > 0 }

    var initials: String {
        let parts = displayName.split(whereSeparator: { $0 == " " || $0 == "." }).prefix(2)
        let letters = parts.compactMap { $0.first.map(String.init) }.joined()
        return letters.isEmpty ? "?" : letters.uppercased()
    }
}

nonisolated struct LensStaffPage: Decodable, Sendable {
    let items: [LensStaff]
    let nextCursor: String?
    /// Pending re-enroll requests (new server only; managers).
    let pendingRequestCount: Int?
}

nonisolated struct LensFailedPhoto: Decodable, Sendable, Identifiable, Equatable {
    let pose: String?
    let code: String?
    let message: String?
    /// Lens's own reason (new servers only), shown as "(Lens: <reason>)".
    var reason: String? = nil

    var id: String { (pose ?? "") + (code ?? "") + (message ?? "") }
}

nonisolated struct LensEnrollResult: Decodable, Sendable, Equatable {
    let ok: Bool?
    let employeeCode: String?
    let addedSamples: Int
    let faceSamples: Int?
    let enrolledAt: Double?
    let failed: [LensFailedPhoto]?
    let needsRetake: Bool?
    /// Retake of one pose: the pose, "enrolled" / "lens_pending", and a sentence.
    let pose: String?
    let lensStatus: String?
    let message: String?

    var mustRetake: Bool { needsRetake ?? (addedSamples < 3) }
    var isWaitingForLens: Bool { lensStatus == "lens_pending" }
}

/// One saved photo on the staff profile.
nonisolated struct LensCapture: Decodable, Sendable, Identifiable, Equatable {
    let captureId: String
    let pose: String?
    let lensStatus: String?
    let capturedAt: Double?
    let capturedByName: String?
    let url: String?
    /// This pose is in the open re-enroll grant (new server only).
    var reenroll: Bool? = nil

    var id: String { captureId }
    var inLens: Bool { lensStatus == "enrolled" }
}

nonisolated struct LensCapturesPage: Decodable, Sendable {
    let enrollment: LensStaffEnrollment?
    let captures: [LensCapture]?
    /// Open grant / pending request for this staff member (new server only).
    let reenroll: LensReenrollGrant?
    let reenrollRequest: LensReenrollRequest?
}

nonisolated struct LensDeleteResult: Decodable, Sendable {
    let deleted: Int?
}

nonisolated struct LensPhotoUpload: Sendable {
    let pose: String
    let jpeg: Data
}

nonisolated enum LensEnrollError: LocalizedError, Sendable {
    case server(status: Int, code: String?, message: String, failed: [LensFailedPhoto])
    case badURL

    var errorDescription: String? {
        switch self {
        case .badURL: return "Invalid Lens request."
        case .server(_, _, let message, _): return message
        }
    }

    var code: String? {
        if case .server(_, let code, _, _) = self { return code }
        return nil
    }

    var status: Int? {
        if case .server(let status, _, _, _) = self { return status }
        return nil
    }

    var failed: [LensFailedPhoto] {
        if case .server(_, _, _, let failed) = self { return failed }
        return []
    }

    /// Failures the staff member fixes by recording again (vs. admin / retry).
    var asksForRetake: Bool {
        switch code {
        case "NO_USABLE_FACE", "PHOTOS_SHOW_DIFFERENT_PEOPLE", "INVALID_REQUEST", "PHOTO_NOT_USED": return true
        default: return false
        }
    }

    /// Lens wasn't configured / reachable, but the server kept the photos on
    /// the staff profile ("Photos saved…"): not lost, waiting for Lens.
    var savedForLater: Bool {
        guard case .server(_, let code, let message, _) = self,
              code == "LENS_NOT_CONFIGURED" || code == "LENS_NOT_READY" else { return false }
        return message.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("photos saved")
    }

    var isRetryable: Bool {
        switch self {
        case .server(let status, let code, _, _):
            return status == 503 || code == "LENS_NOT_READY" || status >= 500 && code != "LENS_NOT_CONFIGURED"
        case .badURL: return false
        }
    }
}

nonisolated enum LensEnrollmentAPIService {
    private nonisolated struct ErrorBody: Decodable {
        let error: String?
        let message: String?
        let code: String?
        let failed: [LensFailedPhoto]?
    }

    static func staff(token: String, search: String, cursor: String?, limit: Int = 30) async throws -> LensStaffPage {
        var items = [URLQueryItem(name: "limit", value: String(limit))]
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty { items.append(URLQueryItem(name: "search", value: query)) }
        if let cursor, !cursor.isEmpty { items.append(URLQueryItem(name: "cursor", value: cursor)) }
        let data = try await retryingBusy { try await send(path: "/api/lens/staff", token: token, queryItems: items) }
        return try JSONDecoder().decode(LensStaffPage.self, from: data)
    }

    static func enroll(token: String, staffId: String, replace: Bool, photos: [LensPhotoUpload]) async throws -> LensEnrollResult {
        let body: [String: Any] = [
            "staffId": staffId,
            "replace": replace,
            "photos": photos.map {
                ["pose": $0.pose, "mimeType": "image/jpeg", "dataBase64": $0.jpeg.base64EncodedString()]
            }
        ]
        let json = try JSONSerialization.data(withJSONObject: body)
        // Lens builds an embedding per photo; give it time on a slow network.
        let data = try await send(path: "/api/lens/enroll", token: token, method: "POST", body: json, timeout: 120)
        return try JSONDecoder().decode(LensEnrollResult.self, from: data)
    }

    /// Sends the photos already saved on the staff profile to Lens (no re-recording).
    static func sendPending(token: String, staffId: String) async throws -> LensEnrollResult {
        let json = try JSONSerialization.data(withJSONObject: ["staffId": staffId])
        let data = try await send(path: "/api/lens/enroll/pending", token: token, method: "POST", body: json, timeout: 120)
        return try JSONDecoder().decode(LensEnrollResult.self, from: data)
    }

    /// The staff member's saved photos (newest first) with viewable URLs.
    static func captures(token: String, staffId: String) async throws -> LensCapturesPage {
        let data = try await retryingBusy {
            try await send(
                path: "/api/lens/captures", token: token, queryItems: [URLQueryItem(name: "staffId", value: staffId)]
            )
        }
        return try JSONDecoder().decode(LensCapturesPage.self, from: data)
    }

    /// Deletes our saved photo (or all of them when `captureId` is nil). Never calls Lens.
    static func deleteCaptures(token: String, staffId: String, captureId: String?) async throws -> Int {
        let body: [String: Any] = captureId.map { ["captureId": $0] } ?? ["staffId": staffId, "all": true]
        let json = try JSONSerialization.data(withJSONObject: body)
        let data = try await send(path: "/api/lens/captures/delete", token: token, method: "POST", body: json)
        return (try? JSONDecoder().decode(LensDeleteResult.self, from: data))?.deleted ?? 0
    }

    /// Retake of one pose: added to Lens as a new sample (or kept waiting); the old photo of that pose goes.
    static func retake(token: String, staffId: String, photo: LensPhotoUpload) async throws -> LensEnrollResult {
        let body: [String: Any] = [
            "staffId": staffId,
            "photo": ["pose": photo.pose, "mimeType": "image/jpeg", "dataBase64": photo.jpeg.base64EncodedString()]
        ]
        let json = try JSONSerialization.data(withJSONObject: body)
        let data = try await send(path: "/api/lens/captures/retake", token: token, method: "POST", body: json, timeout: 120)
        return try JSONDecoder().decode(LensEnrollResult.self, from: data)
    }

    // MARK: Self-enrollment / re-enroll (new routes; 404 = not deployed)

    /// The signed-in staff member's own Lens state. A 404 means the route isn't deployed.
    static func me(token: String) async throws -> LensMe {
        let data = try await retryingBusy { try await send(path: "/api/lens/me", token: token) }
        return try JSONDecoder().decode(LensMe.self, from: data)
    }

    /// Staff asks for a re-enroll: all photos, or these poses; reason optional (≤300).
    static func requestReenroll(token: String, all: Bool, poses: [String], reason: String?) async throws -> LensReenrollRequest? {
        var body: [String: Any] = ["all": all, "poses": all ? [] : poses]
        if let reason, !reason.isEmpty { body["reason"] = reason }
        let json = try JSONSerialization.data(withJSONObject: body)
        let data = try await send(path: "/api/lens/reenroll/request", token: token, method: "POST", body: json)
        return (try? JSONDecoder().decode(LensRequestResult.self, from: data))?.request
    }

    static func cancelRequest(token: String, requestId: String) async throws {
        let json = try JSONSerialization.data(withJSONObject: ["requestId": requestId])
        _ = try await send(path: "/api/lens/reenroll/request/cancel", token: token, method: "POST", body: json)
    }

    /// Managers' queue: `pending` (default) or `all` (last 30 days).
    static func requests(token: String, status: String = "pending", cursor: String?, limit: Int = 50) async throws -> LensRequestsPage {
        var items = [URLQueryItem(name: "status", value: status), URLQueryItem(name: "limit", value: String(limit))]
        if let cursor, !cursor.isEmpty { items.append(URLQueryItem(name: "cursor", value: cursor)) }
        let data = try await retryingBusy {
            try await send(path: "/api/lens/reenroll/requests", token: token, queryItems: items)
        }
        return try JSONDecoder().decode(LensRequestsPage.self, from: data)
    }

    static func decide(token: String, requestId: String, approve: Bool, note: String?) async throws {
        var body: [String: Any] = ["requestId": requestId, "approve": approve]
        if let note, !note.isEmpty { body["note"] = note }
        let json = try JSONSerialization.data(withJSONObject: body)
        _ = try await send(path: "/api/lens/reenroll/requests/decide", token: token, method: "POST", body: json)
    }

    /// Managers enable re-enroll for one or many staff (1...200 items).
    static func grant(token: String, items: [LensGrantItem], note: String? = nil) async throws -> LensGrantResult {
        var body: [String: Any] = ["items": items.map(\.json)]
        if let note, !note.isEmpty { body["note"] = note }
        let json = try JSONSerialization.data(withJSONObject: body)
        let data = try await send(path: "/api/lens/reenroll/grant", token: token, method: "POST", body: json)
        return (try? JSONDecoder().decode(LensGrantResult.self, from: data)) ?? LensGrantResult(granted: nil, skipped: nil)
    }

    /// Managers turn re-enroll off for these staff.
    static func revoke(token: String, staffIds: [String]) async throws -> Int {
        let json = try JSONSerialization.data(withJSONObject: ["staffIds": staffIds])
        let data = try await send(path: "/api/lens/reenroll/revoke", token: token, method: "POST", body: json)
        return (try? JSONDecoder().decode(LensRevokeResult.self, from: data))?.revoked ?? staffIds.count
    }

    /// The prod server sometimes answers 429 (too many requests at once) or a
    /// gateway error for a moment. Reads retry those, and network drops, twice
    /// (0.8 s, 2 s) before the staff sees "busy". Never used for uploads.
    static func retryingBusy<T>(
        delays: [UInt64] = [800_000_000, 2_000_000_000],
        _ block: () async throws -> T
    ) async throws -> T {
        var attempt = 0
        while true {
            do {
                return try await block()
            } catch {
                if error is CancellationError || Task.isCancelled { throw error }
                guard attempt < delays.count, isBusy(error) else { throw error }
                try await Task.sleep(nanoseconds: delays[attempt])
                attempt += 1
            }
        }
    }

    static func isBusy(_ error: Error) -> Bool {
        if case LensEnrollError.server(let status, _, _, _) = error {
            return [429, 502, 503, 504].contains(status)
        }
        if let urlError = error as? URLError { return urlError.code != .cancelled }
        return false
    }

    private static func send(
        path: String,
        token: String,
        method: String = "GET",
        body: Data? = nil,
        queryItems: [URLQueryItem] = [],
        timeout: TimeInterval = 30
    ) async throws -> Data {
        guard var components = URLComponents(string: AppConfig.baseURL + path) else { throw LensEnrollError.badURL }
        if !queryItems.isEmpty { components.queryItems = queryItems }
        guard let url = components.url else { throw LensEnrollError.badURL }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (data, response) = try await MMSRequestTransport.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { await SessionInvalidationBus.emit(for: request, responseData: data) }
        guard (200..<300).contains(status) else {
            let parsed = try? JSONDecoder().decode(ErrorBody.self, from: data)
            let code = parsed?.code
            let message = parsed?.error ?? parsed?.message
            throw LensEnrollError.server(
                status: status,
                code: code,
                message: LensMessages.sentence(code: code, status: status, server: message),
                failed: parsed?.failed ?? []
            )
        }
        return data
    }
}

/// Staff-facing sentences (contract). The server already sends these; the
/// local copy covers old servers / bodies without `error`.
nonisolated enum LensMessages {
    static func sentence(code: String?, status: Int, server: String?) -> String {
        // Keep the server's "Photos saved…" wording: it tells the staff the photos weren't lost.
        if code == "LENS_NOT_CONFIGURED" || code == "LENS_NOT_READY",
           let server, server.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("photos saved") {
            return server
        }
        if let local = byCode(code) { return local }
        if let server, !server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return server }
        switch status {
        case 403: return "You don't have permission to enroll staff faces."
        // A 404 with no code means the Lens routes themselves are missing on the server
        // (Convex "No matching routes found"); STAFF_NOT_FOUND is matched by code above.
        case 404: return "Lens enrollment isn't set up on the server yet. Ask the admin to deploy it."
        case 429, 502, 503, 504: return "The face service is busy right now. Wait a moment and try again."
        default: return "Couldn't enroll the photos (\(status)). Try again."
        }
    }

    static func byCode(_ code: String?) -> String? {
        switch code {
        case "FACE_MATCHES_ANOTHER_PERSON":
            return "This face is already enrolled for another staff member. Contact admin."
        case "FACE_DOES_NOT_MATCH_EXISTING_ENROLLMENT":
            return "These photos don't match this staff member's existing enrollment. Contact admin, or re-enroll with Replace."
        case "NO_USABLE_FACE":
            return "None of the photos could be used. Take the photos again in good light, facing the camera."
        case "PHOTOS_SHOW_DIFFERENT_PEOPLE":
            return "The photos don't match each other. Take the photos again, alone in the frame, turning only slightly."
        case "NO_EMPLOYEE_CODE":
            return "This staff member has no employee code, so they can't be enrolled."
        case "STAFF_NOT_FOUND":
            return "This staff member was not found."
        case "FORBIDDEN":
            return "You don't have permission to enroll staff faces."
        case "LENS_NOT_CONFIGURED":
            return "Lens enrollment is not configured yet."
        case "LENS_REJECTED":
            return "The face service rejected the request. Contact admin."
        case "LENS_NOT_READY":
            return "The face service is starting up. Try again in a few seconds."
        case "REENROLL_PENDING":
            return "A re-enroll request is already waiting for approval."
        case "REENROLL_OPEN":
            return "Re-enroll is already enabled. Retake your photos from My face enrollment."
        case "NOT_ENABLED":
            return "Re-enroll isn't enabled for this photo. Request a re-enroll first."
        default:
            return nil
        }
    }

    /// Per-photo reason → sentence (server message preferred).
    static func photoReason(_ failure: LensFailedPhoto) -> String {
        LensSelfEnrollRules.withLensReason(basePhotoReason(failure), reason: failure.reason)
    }

    private static func basePhotoReason(_ failure: LensFailedPhoto) -> String {
        if let message = failure.message, !message.isEmpty { return message }
        switch failure.code {
        case "NO_FACE": return "No face found, or the head is turned too far."
        case "BLURRY_OR_POOR_QUALITY_FACE": return "Too blurred."
        case "FACE_TOO_SMALL": return "The face is too small. Move closer."
        case "NOT_SAME_PERSON": return "This photo doesn't match the others."
        case "TOO_SIMILAR_TO_ANOTHER_PERSON": return "Too similar to another enrolled person."
        case "INVALID_IMAGE": return "The photo couldn't be read."
        default: return "This photo couldn't be used."
        }
    }
}
