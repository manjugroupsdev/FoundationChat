import Foundation

/// Whether the MMS server this app talks to has the SV & CP update flow
/// (MMS-278/279: counselling recording, meeting recording, outcome questions,
/// live text). Until it does, the app keeps its earlier behaviour: no On Site
/// mark at the scan, no recordings, no extra questions. Checked once and
/// remembered; a "not yet" answer is asked again after 10 minutes so a server
/// update is picked up without restarting the app.
enum SvFlowSupport {
    private static var cached: Bool?
    private static var checkedAt: Date?
    private static let recheckAfter: TimeInterval = 600

    /// The last known answer without asking (false until it is known).
    static var isKnownSupported: Bool { cached == true }

    static func isSupported(token: String?) async -> Bool {
        if cached == true { return true }
        if let cached, let checkedAt, Date().timeIntervalSince(checkedAt) < recheckAfter { return cached }
        guard let token, !token.isEmpty else { return cached ?? false }
        if let answer = await MarketingConvexAPIService.probeSvFlowSupport(token: token) {
            cached = answer
            checkedAt = Date()
            return answer
        }
        // Offline / server busy: unknown, so behave as before.
        return cached ?? false
    }
}
