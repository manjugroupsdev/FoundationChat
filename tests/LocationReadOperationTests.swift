import Foundation

@main
struct LocationReadOperationTests {
    @MainActor static func main() async throws {
        var starts = 0
        var stops = 0
        let successful = LocationReadOperation<Int>()
        let first = Task { @MainActor in
            try await successful.value(start: { starts += 1 }, stop: { stops += 1 })
        }
        while !successful.isPending { await Task.yield() }
        successful.armDeadline(nanoseconds: 1_000_000_000)
        successful.finish(.success(7))
        successful.finish(.success(9))
        let value = try await first.value
        precondition(value == 7 && starts == 1 && stops == 1, "Exactly one completion and cleanup")

        let expired = LocationReadOperation<Int>()
        let timeout = Task { @MainActor in try await expired.value(start: {}, stop: { stops += 1 }) }
        while !expired.isPending { await Task.yield() }
        expired.armDeadline(nanoseconds: 1_000_000)
        do { _ = try await timeout.value; preconditionFailure("Expected deadline") }
        catch LocationReadError.timedOut {}
        expired.finish(.success(8))
        precondition(!expired.isPending && stops == 2)

        let cancelled = LocationReadOperation<Int>()
        let task = Task { @MainActor in try await cancelled.value(start: {}, stop: { stops += 1 }) }
        while !cancelled.isPending { await Task.yield() }
        task.cancel()
        do { _ = try await task.value; preconditionFailure("Expected cancellation") }
        catch is CancellationError {}
        cancelled.finish(.success(4))
        precondition(stops == 3 && !cancelled.isPending)

        // A user-controlled permission prompt is not timed out as a GPS request.
        let permission = LocationReadOperation<Int>()
        let prompt = Task { @MainActor in try await permission.value(start: {}, stop: {}) }
        while !permission.isPending { await Task.yield() }
        try await Task.sleep(nanoseconds: 2_000_000)
        precondition(permission.isPending)
        permission.armDeadline(nanoseconds: 1_000_000_000)
        permission.finish(.success(3))
        let promptValue = try await prompt.value
        precondition(promptValue == 3)

        // Cancellation before admission must never start a hardware request.
        let neverStarted = LocationReadOperation<Int>()
        let early = Task { @MainActor in
            try await neverStarted.value(start: { starts += 1 }, stop: {})
        }
        early.cancel()
        do { _ = try await early.value; preconditionFailure("Expected early cancellation") }
        catch is CancellationError {}
        precondition(starts == 1)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func valid(_ lat: Double = 12.9, _ lng: Double = 80.2, accuracy: Double = 30, age: TimeInterval = 1) -> Bool {
            PunchLocationFix.isUsable(latitude: lat, longitude: lng, accuracy: accuracy,
                timestamp: now.addingTimeInterval(-age), now: now)
        }
        precondition(valid() && valid(0, 80.2) && valid(12.9, 0))
        precondition(!valid(0, 0) && !valid(.nan) && !valid(91) && !valid(12, 181))
        precondition(!valid(accuracy: -1) && !valid(accuracy: .infinity))
        // Same 30 s limit as Android: a 31 s or 2-minute-old fix is not "now".
        precondition(valid(age: 30) && !valid(age: 31) && !valid(age: 120))
        precondition(!valid(age: -30))
        print("LocationReadOperation: deadline, cancellation and fix validation cases passed")
    }
}
