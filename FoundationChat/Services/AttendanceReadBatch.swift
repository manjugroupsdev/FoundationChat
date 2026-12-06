import Foundation

/// One captured attendance snapshot for the several clock labels on a screen.
/// Only in-flight work is shared elsewhere; never turn these results into a
/// cross-refresh cache or reuse a pre-punch snapshot after a write.
enum AttendanceReadBatch {
    enum Snapshot<Today: Sendable, Sessions: Sendable, Receipt: Sendable>: Sendable {
        case receipt(Receipt)
        case remote(Result<Today, Error>, Result<Sessions, Error>)
    }

    nonisolated static func snapshot<Today: Sendable, Sessions: Sendable, Receipt: Sendable>(
        receipt: @escaping @Sendable () async -> Receipt?,
        today: @escaping @Sendable () async throws -> Today,
        sessions: @escaping @Sendable () async throws -> Sessions
    ) async throws -> Snapshot<Today, Sessions, Receipt> {
        try Task.checkCancellation()
        if let accepted = await receipt() {
            try Task.checkCancellation()
            return .receipt(accepted)
        }
        let values = try await read(today: today, sessions: sessions)
        // The write may have been accepted while either read was suspended.
        if let accepted = await receipt() {
            try Task.checkCancellation()
            return .receipt(accepted)
        }
        try Task.checkCancellation()
        return .remote(values.0, values.1)
    }

    nonisolated static func read<Today: Sendable, Sessions: Sendable>(
        today: @escaping @Sendable () async throws -> Today,
        sessions: @escaping @Sendable () async throws -> Sessions
    ) async throws -> (Result<Today, Error>, Result<Sessions, Error>) {
        try Task.checkCancellation()
        let todayTask = Task<Result<Today, Error>, Never> {
            do { return .success(try await today()) } catch { return .failure(error) }
        }
        let sessionsTask = Task<Result<Sessions, Error>, Never> {
            do { return .success(try await sessions()) } catch { return .failure(error) }
        }
        defer { todayTask.cancel(); sessionsTask.cancel() }
        return try await withTaskCancellationHandler {
            let values = await (todayTask.value, sessionsTask.value)
            try Task.checkCancellation()
            return values
        } onCancel: {
            todayTask.cancel()
            sessionsTask.cancel()
        }
    }
}
