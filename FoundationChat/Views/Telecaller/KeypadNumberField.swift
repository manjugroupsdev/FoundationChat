import SwiftUI
import UIKit

// MMS-328: ported from Aivida Airix eb1ecc5 (My Work embedded keypad).

/// A normal native editing menu with the app's existing keypad as its input view.
/// This never reads the clipboard; long-press Paste is handled by UITextField.
struct KeypadNumberField: UIViewRepresentable {
    @Binding var edit: KeypadEditState
    var editable: Bool

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        field.placeholder = "Enter number"
        field.textAlignment = .center
        field.font = UIFontMetrics(forTextStyle: .title1).scaledFont(for: .monospacedDigitSystemFont(ofSize: 32, weight: .semibold))
        field.adjustsFontForContentSizeCategory = true
        field.adjustsFontSizeToFitWidth = true
        field.minimumFontSize = 18
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.keyboardType = .phonePad
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // Preserve native selection/editing menu and hardware typing without a second keyboard.
        field.inputView = UIView(frame: .zero)
        field.accessibilityLabel = "Phone number"
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.parent = self
        context.coordinator.applying = true
        defer { context.coordinator.applying = false }
        field.isUserInteractionEnabled = editable
        if !editable { field.resignFirstResponder() }
        field.textColor = UIColor(Color.appPrimaryText)
        field.tintColor = UIColor(MyWorkPalette.brand)
        let textChanged = field.text != edit.text
        if textChanged { field.text = edit.text }
        let selection = context.coordinator.selection(field)
        let sameSelection = selection.map { $0.0 == edit.selectionStart && $0.1 == edit.selectionEnd } ?? false
        if textChanged || !sameSelection {
            let count = (field.text ?? "").utf16.count
            let lower = max(0, min(count, min(edit.selectionStart, edit.selectionEnd)))
            let upper = max(0, min(count, max(edit.selectionStart, edit.selectionEnd)))
            if let start = field.position(from: field.beginningOfDocument, offset: lower),
               let end = field.position(from: field.beginningOfDocument, offset: upper) {
                field.selectedTextRange = field.textRange(from: start, to: end)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: KeypadNumberField
        var applying = false
        init(_ parent: KeypadNumberField) { self.parent = parent }

        func selection(_ field: UITextField) -> (Int, Int)? {
            guard let range = field.selectedTextRange else { return nil }
            return (field.offset(from: field.beginningOfDocument, to: range.start),
                    field.offset(from: field.beginningOfDocument, to: range.end))
        }

        @objc func changed(_ field: UITextField) {
            guard !applying, parent.editable else { return }
            let text = field.text ?? ""
            let range = selection(field) ?? (text.utf16.count, text.utf16.count)
            let next = KeypadEditState(text: text, selectionStart: range.0, selectionEnd: range.1)
            if next != parent.edit { parent.edit = next }
        }

        func textFieldDidChangeSelection(_ textField: UITextField) { changed(textField) }
        func textFieldShouldReturn(_ textField: UITextField) -> Bool { false }
    }
}
