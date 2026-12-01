import Foundation

/// The text of one Airix live session (Android `DictationTranscript`, MMS-279):
/// final sentences ("segment") plus the words still being spoken ("partial").
/// Airix events:
///   {"type":"partial","text":"…"}
///   {"type":"segment","segment":{"text":"…"}}
/// Standalone (Foundation only) so tests/DictationTranscriptTests.swift can
/// check it without the app.
nonisolated struct DictationTranscript: Equatable, Sendable {
    private(set) var sentences: [String] = []
    private(set) var partial = ""

    /// Applies one Airix event. True when the text changed.
    @discardableResult
    mutating func apply(_ event: [String: Any]) -> Bool {
        switch event["type"] as? String {
        case "partial":
            let next = (event["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let changed = next != partial
            partial = next
            return changed
        case "segment":
            let segment = event["segment"] as? [String: Any]
            let line = ((segment?["text"] as? String) ?? (event["text"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            partial = ""
            if !line.isEmpty { sentences.append(line) }
            return true
        default:
            return false
        }
    }

    /// No final sentence came for the last words: keep them.
    mutating func finish() {
        if !partial.isEmpty { sentences.append(partial) }
        partial = ""
    }

    var isEmpty: Bool { sentences.isEmpty && partial.isEmpty }

    var text: String {
        (sentences + (partial.isEmpty ? [] : [partial]))
            .joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Adds dictated [spoken] text to what is already typed in a field.
    static func appending(_ spoken: String, to existing: String, limit: Int? = nil) -> String {
        let said = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty else { return existing }
        let base = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        let joined = base.isEmpty ? said : "\(base) \(said)"
        guard let limit, joined.count > limit else { return joined }
        return String(joined.prefix(limit))
    }
}
