import Foundation

/// Presentation only: the server's refusal and numeric policy are unchanged.
nonisolated enum PermissionLimitMessage {
    private static let monthlyHours = try! NSRegularExpression(pattern:
        #"Monthly permission limit \(([0-9]+(?:\.[0-9]+)?) hours?\) exceeded\. You have used ([0-9]+(?:\.[0-9]+)?)h of ([0-9]+(?:\.[0-9]+)?)h\. Please apply for leave instead\."#)

    static func rewrite(_ message: String) -> String? {
        let range = NSRange(message.startIndex..<message.endIndex, in: message)
        guard let match = monthlyHours.firstMatch(in: message, range: range), match.range == range else { return nil }
        let values = (1...3).compactMap { index -> Double? in
            guard let part = Range(match.range(at: index), in: message) else { return nil }
            return Double(message[part])
        }
        guard values.count == 3, values.allSatisfy({ $0.isFinite && $0 >= 0 }), values[0] == values[2],
              let usedMinutes = displayMinutes(values[1]), let limitMinutes = displayMinutes(values[2]) else { return nil }
        let used = values[1], limit = values[2]
        let usage = "Used: \(duration(usedMinutes)) of \(duration(limitMinutes))."
        if used >= limit {
            return "Monthly permission limit reached. \(usage) Please apply for leave instead."
        }
        // Floor remaining time: display rounding must not promise an extra minute.
        let remainingMinutes = floor((limit - used) * 60 + 0.0000001)
        guard remainingMinutes.isFinite, remainingMinutes < Double(Int.max) else { return nil }
        let remaining = remainingMinutes < 1 ? "less than 1 min" : duration(Int(remainingMinutes))
        let advice = remainingMinutes < 1 ? "Please apply for leave instead." : "Choose a shorter duration or apply for leave."
        return "This request exceeds your monthly permission limit. \(usage) Remaining: \(remaining). \(advice)"
    }

    private static func displayMinutes(_ hours: Double) -> Int? {
        let minutes = (hours * 60).rounded()
        guard hours >= 0, minutes.isFinite, minutes < Double(Int.max) else { return nil }
        return Int(minutes)
    }

    private static func duration(_ minutes: Int) -> String {
        let hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return "\(rest) min" }
        if rest == 0 { return "\(hours) hr" }
        return "\(hours) hr \(rest) min"
    }
}
