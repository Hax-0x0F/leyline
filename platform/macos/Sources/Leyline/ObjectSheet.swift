import AppKit
import SwiftUI

/// The sheet that holds an object's form, with Cancel and Save (ADR 0033,
/// section 1; HIG, Sheets: a sheet "presents a scoped, context-related task
/// people complete before returning to the parent view"). The form is the
/// SwiftUI `ObjectFormView`; Save and Cancel are here, where the person is
/// looking, and keep the identifiers that the bar's buttons had.
@MainActor
final class ObjectFormSheet: NSWindowController {
    private let host: NSHostingView<AnyView>
    let saveButton = NSButton(title: "", target: nil, action: nil)
    let cancelButton = NSButton(title: "", target: nil, action: nil)
    private let onSave: () -> Void
    private let onCancel: () -> Void
    private(set) var parent: NSWindow?

    static let defaultSize = NSSize(width: 640, height: 680)

    init(form: AnyView, heading: String, onSave: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.onSave = onSave
        self.onCancel = onCancel
        host = NSHostingView(rootView: form)
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.defaultSize),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = heading
        window.minSize = NSSize(width: 520, height: 420)
        window.setAccessibilityIdentifier("object.sheet")
        super.init(window: window)

        for (button, title, id, action) in [
            (cancelButton, LO("Cancel"), "object.cancel", #selector(cancel)),
            (saveButton, LO("Save"), "object.save", #selector(save)),
        ] {
            button.title = title
            button.bezelStyle = .push
            button.target = self
            button.action = action
            button.setAccessibilityIdentifier(id)
            button.translatesAutoresizingMaskIntoConstraints = false
        }
        // Return in a field never saves by itself; Command-S saves, and
        // Escape cancels, as in a note's editor.
        ContentBar.makePrimary(saveButton)
        saveButton.keyEquivalent = "s"
        saveButton.keyEquivalentModifierMask = [.command]
        cancelButton.keyEquivalent = "\u{1b}"

        let root = NSView()
        // A macOS sheet shows no window title, so the form says what it is
        // for (HIG, Sheets).
        let title = NSTextField(labelWithString: heading)
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        title.setAccessibilityIdentifier("object.heading")
        title.translatesAutoresizingMaskIntoConstraints = false
        host.translatesAutoresizingMaskIntoConstraints = false
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        let buttons = NSStackView(views: [cancelButton, saveButton])
        buttons.orientation = .horizontal
        buttons.spacing = 12
        buttons.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(title)
        root.addSubview(host)
        root.addSubview(line)
        root.addSubview(buttons)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            title.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -20),
            host.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            host.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            host.bottomAnchor.constraint(equalTo: line.topAnchor),
            line.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -12),
            buttons.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            saveButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 80),
            cancelButton.widthAnchor.constraint(equalTo: saveButton.widthAnchor),
        ])
        window.contentView = root
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func save() { onSave() }
    @objc private func cancel() { onCancel() }

    /// Shows the sheet over `parent`, as tall as the parent allows.
    func present(over parent: NSWindow) {
        self.parent = parent
        guard let window else { return }
        let height = min(Self.defaultSize.height, max(window.minSize.height, parent.frame.height - 60))
        window.setContentSize(NSSize(width: Self.defaultSize.width, height: height))
        parent.beginSheet(window)
    }

    func dismiss() {
        guard let window, let parent else { return }
        parent.endSheet(window)
        window.orderOut(nil)
        self.parent = nil
    }

    /// The buttons take no input while a save runs.
    func setSaving(_ saving: Bool) {
        saveButton.isEnabled = !saving
        cancelButton.isEnabled = !saving
    }

    var isShown: Bool { parent != nil }
}
