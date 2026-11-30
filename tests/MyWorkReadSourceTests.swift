import Foundation

@main
struct MyWorkReadSourceTests {
    @MainActor static func main() async throws {
        let original = MyWorkReadActor.capture(staffId: "staff-a", session: "synthetic-a", apiBase: "https://synthetic.invalid/")!
        precondition(!String(describing: original).contains("synthetic-a"))
        precondition(MyWorkReadActor.capture(staffId: "staff-a", session: "", apiBase: "https://synthetic.invalid") == nil)
        precondition(MyWorkReadActor.capture(staffId: "staff-a", session: "synthetic", apiBase: "http://synthetic.invalid") == nil)
        let other = MyWorkReadActor.capture(staffId: "staff-b", session: "synthetic-b", apiBase: "https://synthetic.invalid")!
        var current = other
        var reads = 0
        let source = MyWorkReadSource(currentActor: { current }, request: { _, name, _ in
            reads += 1
            precondition(name == "searchMyMission")
            current = other
            return Data("[]".utf8)
        })
        do {
            _ = try await source.search(actor: original, query: "Synthetic", nowMs: 1000)
            preconditionFailure("Stale actor dispatched")
        } catch is CancellationError { }
        precondition(reads == 0)
        current = original
        do {
            _ = try await source.search(actor: original, query: "Synthetic", nowMs: 1000)
            preconditionFailure("Late reply escaped")
        } catch is CancellationError { }
        precondition(reads == 1)
        current = original
        let positive = MyWorkReadSource(currentActor: { current }, request: { token, name, data in
            precondition(token == "synthetic-a" && name == "searchMyMission")
            precondition(data["query"] as? String == "Synthetic")
            precondition(data["limit"] as? Int == 30)
            return Data("[{\"id\":\"synthetic-work\"}]".utf8)
        })
        let rows = try await positive.search(actor: original, query: " Synthetic ", nowMs: 1000)
        precondition(rows.count == 1 && rows[0].id == "synthetic-work")
        var retryReads = 0
        var clock = Date(timeIntervalSince1970: 1)
        let admission = MyWorkReadAdmission()
        let limited = MyWorkReadSource(currentActor: { current }, admission: admission, clock: { clock }, request: { _, _, _ in
            retryReads += 1
            if retryReads == 1 { throw MyWorkReadFailure.from(status: 429, code: nil, message: nil, retryAfter: "10", now: clock) }
            return Data("[]".utf8)
        })
        for _ in 0..<2 {
            do { _ = try await limited.search(actor: original, query: "Synthetic", nowMs: 1000); preconditionFailure("Expected rate limit") }
            catch is MyWorkReadFailure { }
        }
        precondition(retryReads == 1)
        clock = Date(timeIntervalSince1970: 11)
        _ = try await limited.search(actor: original, query: "Synthetic", nowMs: 11000)
        precondition(retryReads == 2)
        print("MyWorkReadSource: synthetic ownership and backoff checks passed")
    }
}
