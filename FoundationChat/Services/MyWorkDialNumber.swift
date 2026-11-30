import Foundation

// MMS-328: the number rules My Work's embedded keypad needs, ported from
// Aivida Airix eb1ecc5 (Utilities/IndianDialNumber.swift, DialerNumberInput
// and DialerDisplay in Services/DialerCallLogic.swift). Display and parsing
// only: the call itself always goes through the existing MMS DialerView.
// Foundation-only (tests/MyWorkKeypadTests.swift).

nonisolated enum MyWorkDialNumber {
    /// A typed / pasted / recent number as 10–15 digits, or nil when it is not
    /// a dialable number (letters, a misplaced `+`, too short or long).
    static func parse(_ raw: String?) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if text.hasPrefix("tel:") { text.removeFirst(4) }
        let allowed = Set("0123456789+()-. \t\r\n")
        guard !text.isEmpty, text.allSatisfy({ allowed.contains($0) }),
              text.filter({ $0 == "+" }).count <= 1,
              !text.contains("+") || text.hasPrefix("+") else { return nil }
        let digits = normalize(text).filter { ("0"..."9").contains($0) }
        return (10...15).contains(digits.count) ? digits : nil
    }

    /// Indian dialling form: `+91` / `91` / `0091` dropped to the national
    /// number, a 10-digit landline gets its trunk `0`, mobiles and toll-free
    /// numbers stay as they are, anything else is returned trimmed.
    static func normalize(_ raw: String?) -> String {
        let input = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = String(input.filter { ("0"..."9").contains($0) })
        if digits.isEmpty { return input }
        if isTollFree(digits) { return digits }
        guard let national = nationalPart(digits) else { return input }
        if isTollFree(national) { return national }
        let chars = Array(national)
        if chars.count == 11, chars[0] == "0", chars[1] != "0" { return national }
        if chars.count == 10, ("6"..."9").contains(chars[0]) { return national }
        if chars.count == 10, ("1"..."5").contains(chars[0]) { return "0" + national }
        return input
    }

    /// "9840032837" -> "98400 32837"; other values unchanged.
    static func groupDigits(_ value: String) -> String {
        guard value.count == 10, value.allSatisfy({ ("0"..."9").contains($0) }) else { return value }
        return String(value.prefix(5)) + " " + String(value.suffix(5))
    }

    /// Recent row: connected = completed / answered.
    static func isConnected(status: String) -> Bool {
        let s = status.lowercased()
        return s == "completed" || s == "answered"
    }

    /// "Outgoing · 26 Nov 10:05 · No answer · 0s".
    static func recentLine(incoming: Bool, time: String, status: String, duration: String) -> String {
        let result = status.replacingOccurrences(of: "_", with: " ")
        let pretty = result.prefix(1).uppercased() + result.dropFirst()
        return [incoming ? "Incoming" : "Outgoing", time, pretty, duration].joined(separator: " · ")
    }

    private static func nationalPart(_ digits: String) -> String? {
        let n = digits.count
        if n == 14, digits.hasPrefix("0091") { return String(digits.dropFirst(4)) }
        if n == 12, digits.hasPrefix("91") { return String(digits.dropFirst(2)) }
        if n == 13, digits.hasPrefix("091") { return String(digits.dropFirst(3)) }
        if n == 13, digits.hasPrefix("910") { return String(digits.dropFirst(2)) }
        if n == 10 || n == 11 { return digits }
        if (12...13).contains(n), digits.hasPrefix("91"), isTollFree(String(digits.dropFirst(2))) {
            return String(digits.dropFirst(2))
        }
        return nil
    }

    private static func isTollFree(_ digits: String) -> Bool {
        (digits.hasPrefix("1800") || digits.hasPrefix("1860")) && (10...11).contains(digits.count)
    }
}
