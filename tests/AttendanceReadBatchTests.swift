import Foundation

@main
struct AttendanceReadBatchTests {
    actor Probe {
        var calls = 0
        var started = false
        private var continuation: CheckedContinuation<Int, Never>?
        func read() async -> Int {
            calls += 1
            started = true
            return await withCheckedContinuation { continuation = $0 }
        }
        func release(_ value: Int) { continuation?.resume(returning: value); continuation = nil }
    }
    enum Expected: Error { case rejected }
    actor Receipt {
        var value: Bool?
        func record(_ value: Bool) { self.value = value }
        func current() -> Bool? { value }
    }
    static func main() async throws {
        let today = Probe(), sessions = Probe()
        let batch = Task { try await AttendanceReadBatch.read(
            today: { await today.read() }, sessions: { await sessions.read() }) }
        while true {
            let a = await today.started, b = await sessions.started
            if a && b { break }
            await Task.yield()
        }
        let todayCount = await today.calls, sessionsCount = await sessions.calls
        precondition(todayCount == 1 && sessionsCount == 1, "One concurrent read per endpoint")
        await sessions.release(2)
        await today.release(1)
        let result = try await batch.value
        let first = try result.0.get(), second = try result.1.get()
        precondition(first == 1 && second == 2)

        let partial: (Result<Int?, Error>, Result<Int, Error>) = try await AttendanceReadBatch.read(
            today: { nil }, sessions: { throw Expected.rejected })
        let empty = try partial.0.get()
        precondition(empty == nil, "Successful empty day remains distinct from failure")
        do { _ = try partial.1.get(); preconditionFailure("Expected sessions failure") }
        catch Expected.rejected {}

        let blocked = Probe(), cancelledSessions = Probe()
        let cancelled = Task { try await AttendanceReadBatch.read(
            today: { await blocked.read() }, sessions: { await cancelledSessions.read() }) }
        while true {
            let a = await blocked.started, b = await cancelledSessions.started
            if a && b { break }
            await Task.yield()
        }
        cancelled.cancel()
        await blocked.release(5)
        await cancelledSessions.release(6)
        do { _ = try await cancelled.value; preconditionFailure("Cancelled snapshot must not publish") }
        catch is CancellationError {}

        // A write accepted while old GETs are suspended wins when they return.
        for clockedIn in [true, false] {
            let receipt = Receipt(), slowToday = Probe(), slowSessions = Probe()
            let snapshot = Task { try await AttendanceReadBatch.snapshot(
                receipt: { await receipt.current() }, today: { await slowToday.read() },
                sessions: { await slowSessions.read() }) }
            while !(await slowToday.started) { await Task.yield() }
            await receipt.record(clockedIn)
            await slowToday.release(0)
            while !(await slowSessions.started) { await Task.yield() }
            await slowSessions.release(0)
            switch try await snapshot.value {
            case .receipt(let accepted): precondition(accepted == clockedIn)
            case .remote: preconditionFailure("Stale reads overwrote an accepted punch")
            }
        }
        let existing = try await AttendanceReadBatch.snapshot(receipt: { true },
            today: { () -> Int in preconditionFailure("Unnecessary read after recent punch") },
            sessions: { () -> Int in preconditionFailure("Unnecessary read after recent punch") })
        if case .receipt(true) = existing {} else { preconditionFailure("Expected local receipt") }
        print("AttendanceReadBatch: concurrency, receipt, error and cancellation cases passed")
    }
}
