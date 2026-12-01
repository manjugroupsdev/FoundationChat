import Foundation

/// Whether the MMS server this app talks to has the SV & CP update flow
/// (MMS-278/279: counselling recording, meeting recording, outcome questions,
/// live text). Like Android, the app uses the new flow; it falls back to the
/// earlier behaviour only when the server clearly predates it (the probe route
/// answers a plain 404). An unknown answer (offline, server busy, no token)
/// keeps the new flow, so a weak network no longer drops staff into the old
/// screens. A "not yet" answer is asked again after 10 minutes so a server
/// update is picked up without restarting the app.
enum SvFlowSupport {
    private static var cached: Bool?
    private static var checkedAt: Date?
    private static let recheckAfter: TimeInterval = 600

    /// The last known answer without asking (true unless the server is known to be old).
    static var isKnownSupported: Bool { cached != false }

    static func isSupported(token: String?) async -> Bool {
        if cached == true { return true }
        if let cached, let checkedAt, Date().timeIntervalSince(checkedAt) < recheckAfter { return cached }
        guard let token, !token.isEmpty else { return cached ?? true }
        if let answer = await MarketingConvexAPIService.probeSvFlowSupport(token: token) {
            cached = answer
            checkedAt = Date()
            return answer
        }
        // Offline / server busy: unknown. Keep the new flow unless the server was
        // already found to be old.
        return cached ?? true
    }
}
