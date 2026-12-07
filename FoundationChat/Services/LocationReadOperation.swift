import Foundation

enum LocationReadError: LocalizedError {
    case timedOut
    var errorDescription: String? {
        "Couldn't get your location. Move to an open area and try again."
    }
}

/// One location attempt, including its continuation and hardware cleanup.
/// A permission prompt is user-controlled; arm the deadline only on GPS start.
@MainActor
final class LocationReadOperation<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, Error>?
    private var deadline: Task<Void, Never>?
    private var stop: (() -> Void)?
    var isPending: Bool { continuation != nil }

    func value(start: () -> Void, stop: @escaping () -> Void) async throws -> Value {
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                self.stop = stop
                if Task.isCancelled { finish(.failure(CancellationError())) }
                else { start() }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(.failure(CancellationError())) }
        }
    }

    func armDeadline(nanoseconds: UInt64 = 8_000_000_000) {
        guard isPending, deadline == nil else { return }
        deadline = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: nanoseconds) }
            catch { return }
            self?.finish(.failure(LocationReadError.timedOut))
        }
    }

    func finish(_ result: Result<Value, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        deadline?.cancel()
        deadline = nil
        let cleanup = stop
        stop = nil
        cleanup?()
        continuation.resume(with: result)
    }
}

enum PunchLocationFix {
    /// The oldest fix accepted as "where the phone is now" is 30 s old, the
    /// same as Android (`PunchFixFreshness`). It was 120 s here, so an iPhone
    /// could send a two-minute-old place where Android waits for a new fix.
    nonisolated static func isUsable(latitude: Double, longitude: Double, accuracy: Double,
                                     timestamp: Date, now: Date = Date()) -> Bool {
        let age = now.timeIntervalSince(timestamp)
        return latitude.isFinite && longitude.isFinite && accuracy.isFinite && accuracy >= 0
            && (-90...90).contains(latitude) && (-180...180).contains(longitude)
            && !(latitude == 0 && longitude == 0) && age >= -5 && age <= 30
    }
}
