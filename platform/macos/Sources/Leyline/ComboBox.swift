import AppKit
import LeylineKit
import SwiftUI

/// The system's combo box (HIG, Combo boxes): one control where a person
/// types a value or chooses one that the workspace already has. SwiftUI has
/// none of its own.
struct ComboBox: NSViewRepresentable {
    /// Read by VoiceOver; the label next to it is drawn by the form.
    let label: String
    @Binding var text: String
    let choices: [String]
    let identifier: String

    /// Values from shared data are offered only as they can be shown
    /// safely, so that what is chosen is what is read.
    static func offered(_ values: [String]) -> [String] {
        Set(values.filter { !$0.isEmpty && SafeText.line($0) == $0 })
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func makeNSView(context: Context) -> NSComboBox {
        let box = NSComboBox()
        box.completes = true
        box.numberOfVisibleItems = 8
        box.delegate = context.coordinator
        box.setContentHuggingPriority(.defaultLow, for: .horizontal)
        box.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return box
    }

    func updateNSView(_ box: NSComboBox, context: Context) {
        context.coordinator.text = $text
        if box.objectValues as? [String] != choices {
            box.removeAllItems()
            box.addItems(withObjectValues: choices)
        }
        if box.stringValue != text { box.stringValue = text }
        box.isEnabled = context.environment.isEnabled
        box.setAccessibilityLabel(label)
        box.setAccessibilityIdentifier(identifier)
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    @MainActor
    final class Coordinator: NSObject, NSComboBoxDelegate {
        var text: Binding<String>

        init(text: Binding<String>) { self.text = text }

        func controlTextDidChange(_ notification: Notification) {
            guard let box = notification.object as? NSComboBox else { return }
            text.wrappedValue = box.stringValue
        }

        func comboBoxSelectionDidChange(_ notification: Notification) {
            guard let box = notification.object as? NSComboBox,
                  let chosen = box.objectValueOfSelectedItem as? String else { return }
            text.wrappedValue = chosen
        }
    }
}
