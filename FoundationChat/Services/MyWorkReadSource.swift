import Foundation

/// In-memory only; bearer credentials never participate in printed diagnostics.
struct MyWorkReadActor: Equatable, CustomStringConvertible, Sendable {
    let staffId: String
    let apiOrigin: String
    fileprivate let session: String
    var description: String { "MyWorkReadActor(redacted)" }

    static func capture(staffId: String?, session: String?, apiBase: String) -> Self? {
        guard let staffId, !staffId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let session, !session.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let url = URLComponents(string: apiBase), url.scheme == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              ["", "/"].contains(url.path) else { return nil }
        let port = (url.port == nil || url.port == 443) ? "" : ":\(url.port!)"
        return Self(staffId: staffId, apiOrigin: "https://\(host.lowercased())\(port)", session: session)
    }
}

/// Uses the current MMS exchange client; no new phone or business-write owner.
@MainActor final class MyWorkReadAdmission {
    private var owner: MyWorkReadActor?
    private var failure: MyWorkReadFailure?
    func check(actor: MyWorkReadActor, now: Date) throws {
        if owner != actor { owner = nil; failure = nil }
        if let failure, let date = failure.retryAt, date > now { throw failure }
    }
    func hold(actor: MyWorkReadActor, failure: MyWorkReadFailure, now: Date) {
        if let date = failure.retryAt, date > now { owner = actor; self.failure = failure }
    }
}

@MainActor final class MyWorkReadSource {
    typealias Request = @MainActor (String, String, [String: Any]) async throws -> Data
    private let currentActor: () -> MyWorkReadActor?
    private let request: Request
    private let admission: MyWorkReadAdmission
    private let clock: () -> Date

    init(currentActor: @escaping () -> MyWorkReadActor?, admission: MyWorkReadAdmission? = nil,
         clock: @escaping () -> Date = Date.init, request: @escaping Request) {
        self.currentActor = currentActor
        self.request = request
        self.admission = admission ?? MyWorkReadAdmission()
        self.clock = clock
    }

    private func read(actor: MyWorkReadActor, name: String, data: [String: Any]) async throws -> Data {
        guard currentActor() == actor else { throw CancellationError() }
        try admission.check(actor: actor, now: clock())
        let result: Data
        do { result = try await request(actor.session, name, data) }
        catch let failure as MyWorkReadFailure {
            guard currentActor() == actor else { throw CancellationError() }
            try Task.checkCancellation()
            admission.hold(actor: actor, failure: failure, now: clock())
            throw failure
        }
        try Task.checkCancellation()
        guard currentActor() == actor else { throw CancellationError() }
        return result
    }

    func mission(actor: MyWorkReadActor, query: MyWorkReadQuery, page: Int, nowMs: Int64) async throws -> MyWorkReadPage {
        let data = try await read(actor: actor, name: "getMyMission", data: query.mission(page: page, nowMs: nowMs))
        let result = try MyWorkReadContract.page(data)
        guard result.page == page else { throw MyWorkReadError.invalidData }
        return result
    }

    func search(actor: MyWorkReadActor, query: String, nowMs: Int64) async throws -> [MyWorkReadItem] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.unicodeScalars.count >= 2, nowMs >= 0 else { throw MyWorkReadError.invalidData }
        let data = try await read(actor: actor, name: "searchMyMission", data: ["query": text, "now": nowMs, "limit": 30])
        return try MyWorkReadContract.search(data)
    }

    func summary(actor: MyWorkReadActor, query: MyWorkReadQuery) async throws -> MyWorkReadSummary {
        let data = try await read(actor: actor, name: "getWorkSummary", data: query.summary())
        return try MyWorkReadContract.summary(data)
    }
}
