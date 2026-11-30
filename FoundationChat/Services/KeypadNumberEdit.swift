import Foundation

// MMS-328: ported from Aivida Airix eb1ecc5 (AX-296 lead workspace).

nonisolated struct KeypadEditState: Equatable {
    let text: String
    let selectionStart: Int
    let selectionEnd: Int
}

/// UTF-16 native selection; edits must preserve complete grapheme clusters. No clipboard access.
nonisolated enum KeypadNumberEdit {
    static func replace(_ state: KeypadEditState, with replacement: String) -> KeypadEditState {
        let range = selectionRange(state)
        let text = (state.text as NSString).replacingCharacters(in: range, with: replacement)
        let caret = range.location + replacement.utf16.count
        return KeypadEditState(text: text, selectionStart: caret, selectionEnd: caret)
    }
    static func backspace(_ state: KeypadEditState) -> KeypadEditState {
        let range = selectionRange(state)
        if range.length > 0 { return replace(state, with: "") }
        guard range.location > 0 else {
            return KeypadEditState(text: state.text, selectionStart: 0, selectionEnd: 0)
        }
        let previous = boundaries(state.text).last(where: { $0 < range.location }) ?? 0
        return replace(KeypadEditState(text: state.text, selectionStart: previous, selectionEnd: range.location), with: "")
    }
    static func clear(_ state: KeypadEditState) -> KeypadEditState {
        KeypadEditState(text: "", selectionStart: 0, selectionEnd: 0)
    }

    private static func boundaries(_ text: String) -> [Int] {
        var offsets = [0]
        for character in text { offsets.append(offsets.last! + String(character).utf16.count) }
        return offsets
    }

    private static func selectionRange(_ state: KeypadEditState) -> NSRange {
        let offsets = boundaries(state.text)
        let count = offsets.last ?? 0
        let start = max(0, min(count, min(state.selectionStart, state.selectionEnd)))
        let end = max(0, min(count, max(state.selectionStart, state.selectionEnd)))
        let lower = offsets.last(where: { $0 <= start }) ?? 0
        let upper = offsets.first(where: { $0 >= end }) ?? count
        return NSRange(location: lower, length: upper - lower)
    }
}
