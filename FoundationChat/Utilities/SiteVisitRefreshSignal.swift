import Foundation

/// Tells the screens that list visits that a site visit's outcome was just
/// saved, so they show a skeleton on that card until their reload lands.
///
/// Without it, Home and the Site Visits list kept the old status ("In
/// progress", "On Counselling") on screen while they reloaded, so the result
/// seemed to appear late. Screens that are not open miss the signal, which is
/// fine: they load fresh data when they open.
enum SiteVisitRefreshSignal {
    static let outcomeSaved = Notification.Name("SiteVisitRefreshSignal.outcomeSaved")
    private static let visitIdsKey = "visitIds"

    /// Posts the ids a card may be keyed by (a trip passes both its field
    /// visit id and its site visit id). Call it on the main thread: the
    /// screens update their state as the signal arrives.
    static func post(_ ids: [String?]) {
        let clean = Set(ids.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty })
        guard !clean.isEmpty else { return }
        NotificationCenter.default.post(
            name: outcomeSaved,
            object: nil,
            userInfo: [visitIdsKey: Array(clean)]
        )
    }

    static func visitIds(in notification: Notification) -> Set<String> {
        Set(notification.userInfo?[visitIdsKey] as? [String] ?? [])
    }
}
