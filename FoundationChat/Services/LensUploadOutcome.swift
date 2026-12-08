import Foundation

/// How an enrollment upload went, for the result screen.
///
/// 8 Dec: all five angles are mandatory (straight, slight left, more left,
/// slight right, more right) and all five must be accepted. Anything less is
/// partial: the screen names the refused angles and why, and the only main
/// action is Record again (restart the head turn). `optionalPoses` is empty;
/// the optional-refusal path stays for a future policy change.
nonisolated struct LensUploadOutcome: Equatable, Sendable {
    struct Refusal: Equatable, Sendable {
        let pose: String?
        let title: String
        let reason: String
    }

    let isSuccess: Bool
    let accepted: Int
    let sent: Int
    let requiredRefused: [Refusal]
    let optionalRefused: [Refusal]

    /// 8 Dec: all five angles are mandatory; nothing is optional.
    static let requiredPoses: Set<String> = ["straight", "slight_left", "more_left", "slight_right", "more_right"]
    static let optionalPoses: Set<String> = []
    static let minAccepted = 5

    /// `failed`: per-photo refusals (pose key or nil, sentence already chosen).
    static func evaluate(
        sentPoses: [String],
        accepted: Int,
        needsRetake: Bool? = nil,
        failed: [(pose: String?, reason: String)]
    ) -> LensUploadOutcome {
        var required: [Refusal] = []
        var optional: [Refusal] = []
        for item in failed {
            let key = item.pose?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let reason = item.reason.trimmingCharacters(in: .whitespacesAndNewlines)
            let refusal = Refusal(
                pose: key,
                title: key.map(title) ?? "Photo",
                reason: reason.isEmpty ? "This photo couldn't be used." : reason
            )
            // Unknown / missing pose: treat as required (can't prove it was optional).
            if let key, optionalPoses.contains(key) { optional.append(refusal) } else { required.append(refusal) }
        }
        let order = ["straight", "slight_left", "more_left", "slight_right", "more_right"]
        func rank(_ r: Refusal) -> Int { r.pose.flatMap { order.firstIndex(of: $0) } ?? order.count }
        required.sort { rank($0) < rank($1) }
        optional.sort { rank($0) < rank($1) }
        let sentRequired = Set(sentPoses.map { $0.lowercased() }).intersection(requiredPoses)
        // The server's needsRetake is honoured unless only optional side views
        // were refused (the required angles went through: that is a success).
        let serverWantsRetake = needsRetake == true && optional.isEmpty
        let success = required.isEmpty && accepted >= minAccepted
            && sentRequired.count == requiredPoses.count && !serverWantsRetake
        return LensUploadOutcome(
            isSuccess: success,
            accepted: max(0, accepted),
            sent: sentPoses.count,
            requiredRefused: required,
            optionalRefused: optional
        )
    }

    var headline: String {
        isSuccess ? "Enrolled" : "Only \(accepted) of \(sent) photos were accepted"
    }

    /// Plain explanation for a partial upload.
    var partialExplanation: String {
        var parts: [String] = []
        if !requiredRefused.isEmpty {
            let names = requiredRefused.map { $0.title.lowercased() }
            parts.append("Lens refused the required \(names.joined(separator: ", ")) " + (names.count == 1 ? "photo." : "photos."))
        }
        parts.append("Lens needs all five photos: straight, slight left, more left, slight right and more right.")
        parts.append("Tap Record again to restart the head turn.")
        return parts.joined(separator: " ")
    }

    static func title(_ key: String) -> String {
        switch key {
        case "straight": return "Straight"
        case "slight_left": return "Slight left"
        case "more_left": return "More left"
        case "slight_right": return "Slight right"
        case "more_right": return "More right"
        default: return "Photo"
        }
    }
}
