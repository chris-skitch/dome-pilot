import SwiftUI
import UIKit

/// A single-line text field that refuses letters past a limit as they are typed.
///
/// SwiftUI's own `TextField` cannot do this reliably: shortening the bound text while a
/// keystroke is being handled leaves the refused letters on screen.
struct LimitedTextField: UIViewRepresentable {
    let placeholder: String
    @Binding var text: String
    let limit: Int
    var isEnabled = true
    var focusOnAppear = false
    var onSubmit: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.placeholder = placeholder
        field.delegate = context.coordinator
        field.returnKeyType = .done
        field.clearButtonMode = .whileEditing
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        if focusOnAppear {
            DispatchQueue.main.async { field.becomeFirstResponder() }
        }
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.parent = self
        if field.text != text { field.text = text }
        field.isEnabled = isEnabled
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: LimitedTextField

        init(_ parent: LimitedTextField) { self.parent = parent }

        func textField(_ field: UITextField, shouldChangeCharactersIn range: NSRange,
                       replacementString string: String) -> Bool {
            guard let current = field.text, let swiftRange = Range(range, in: current) else { return true }
            let proposed = current.replacingCharacters(in: swiftRange, with: string)
            if proposed.count <= parent.limit { return true }
            // Too long: keep what fits (a paste is cut, a keystroke is refused).
            let room = parent.limit - (current.count - current[swiftRange].count)
            guard room > 0, string.count > 1 else { return false }
            field.text = current.replacingCharacters(in: swiftRange, with: String(string.prefix(room)))
            changed(field)
            return false
        }

        @objc func changed(_ field: UITextField) {
            // Dictation and marked text can still overshoot: cut here as the last word.
            if let value = field.text, value.count > parent.limit, field.markedTextRange == nil {
                field.text = String(value.prefix(parent.limit))
            }
            let value = field.text ?? ""
            if parent.text != value { parent.text = value }
        }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            parent.onSubmit()
            return false
        }
    }
}
