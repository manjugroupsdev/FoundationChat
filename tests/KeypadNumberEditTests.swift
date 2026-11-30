import Foundation

// MMS-328: ported from Aivida Airix eb1ecc5 tests and adapted to the MMS layers.

@main struct KeypadNumberEditTests {
    static func main() {
        var count = 0
        func check(_ actual: KeypadEditState, _ expected: KeypadEditState, _ message: String) {
            precondition(actual == expected, message); count += 1
        }
        func state(_ text: String, _ start: Int, _ end: Int) -> KeypadEditState {
            KeypadEditState(text: text, selectionStart: start, selectionEnd: end)
        }
        check(KeypadNumberEdit.replace(state("124", 2, 2), with: "3"), state("1234", 3, 3), "insert at caret")
        check(KeypadNumberEdit.replace(state("1234", 2, 2), with: "+91 56"), state("12+91 5634", 8, 8), "native paste inserts without forced normalization")
        check(KeypadNumberEdit.replace(state("1234", 1, 2), with: "9"), state("1934", 2, 2), "replace selection")
        check(KeypadNumberEdit.replace(state("1234", 3, 1), with: "9"), state("194", 2, 2), "reversed selection")
        check(KeypadNumberEdit.replace(state("1234", -8, 99), with: "9"), state("9", 1, 1), "clamp native offsets")
        check(KeypadNumberEdit.replace(state("", 0, 0), with: "+91 (12)"), state("+91 (12)", 8, 8), "draft retains formatting until call validation")
        check(KeypadNumberEdit.clear(state("1234", 2, 2)), state("", 0, 0), "clear is local")
        check(KeypadNumberEdit.backspace(state("1234", 1, 3)), state("14", 1, 1), "delete selected range")
        check(KeypadNumberEdit.backspace(state("1234", 2, 2)), state("134", 1, 1), "delete preceding digit")
        check(KeypadNumberEdit.backspace(state("1234", 0, 0)), state("1234", 0, 0), "start is no-op")
        for cluster in ["😀", "e\u{0301}", "👩‍👩‍👧‍👦"] {
            let end = 1 + cluster.utf16.count
            check(KeypadNumberEdit.backspace(state("1\(cluster)2", end, end)), state("12", 1, 1), "delete entire composed character")
        }
        check(KeypadNumberEdit.replace(state("1😀2", 2, 2), with: "9"), state("192", 2, 2), "never split surrogate pair")
        check(KeypadNumberEdit.replace(state("1e\u{0301}2", 2, 3), with: "9"), state("192", 2, 2), "never split combining cluster")
        print("KeypadNumberEditTests: \(count) checks passed")
    }
}
