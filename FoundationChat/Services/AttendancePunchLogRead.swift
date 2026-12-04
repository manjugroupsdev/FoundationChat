import Foundation

/// Detail reads for an already authorized row. A missing row owner is never "me".
nonisolated enum AttendancePunchLogRead {
    struct Target: Equatable, Sendable {
        let staffID: String
        let date: String

        init?(staffID: String?, date: String?) {
            guard let staffID, staffID.range(of: "^[A-Za-z0-9:_-]{1,256}$", options: .regularExpression) == staffID.startIndex..<staffID.endIndex,
                  let date, date.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}$", options: .regularExpression) == date.startIndex..<date.endIndex else { return nil }
            let parts = date.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3, parts[0] > 0 else { return nil }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0)!
            let components = DateComponents(year: parts[0], month: parts[1], day: parts[2])
            guard let parsed = calendar.date(from: components) else { return nil }
            let roundTrip = calendar.dateComponents([.year, .month, .day], from: parsed)
            guard roundTrip.year == parts[0], roundTrip.month == parts[1], roundTrip.day == parts[2] else { return nil }
            self.staffID = staffID
            self.date = date
        }

        var path: String {
            var parts = URLComponents()
            parts.path = "/api/hr/attendance/day-sessions"
            parts.queryItems = [URLQueryItem(name: "date", value: date), URLQueryItem(name: "staffId", value: staffID)]
            return parts.string!
        }
    }

    struct Viewer: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        private let staffID: String
        private let token: String
        private let backend: String

        init?(staffID: String?, token: String?, backend: String) {
            guard let staffID, !staffID.isEmpty, let token, !token.isEmpty else { return nil }
            self.staffID = staffID; self.token = token; self.backend = backend
        }

        func matches(staffID: String?, token: String?, backend: String) -> Bool {
            self.staffID == staffID && self.token == token && self.backend == backend
        }

        var description: String { "AttendancePunchLogViewer(redacted)" }
        var debugDescription: String { description }
    }

    struct Refused: LocalizedError {
        var errorDescription: String? { "Unable to load punch logs. Please try again." }
    }

    static func requireSuccess(_ success: Bool) throws {
        guard success else { throw Refused() }
    }

    @MainActor static func read<Value>(isCurrent: @MainActor () -> Bool, fetch: @MainActor () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        let value = try await fetch()
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        return value
    }
}
