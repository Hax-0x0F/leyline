import AppKit
import LeylineFFI
import LeylineKit

/// The Debug bridge's actions for the styled note editor (scripts/ui-notes.sh
/// step 11). Release builds contain none of it. A box or a link is named by
/// its place in the text, from 0, so a script needs no character offsets.
@MainActor
enum NotesDebug {
    #if DEBUG
    static func handle(_ action: String, _ info: [String: String], request id: String, main: MainWindowController) -> Bool {
        func log(_ message: String) { DebugBridge.log(message, request: id) }
        switch action {
        case "note-info":
            // More › Info of the selected note, as the menu item runs it.
            guard let document = main.selectedDocument else { log("error the selected tab is not a note"); return true }
            document.showInfo(nil)
            log("note info asked")
            return true
        case "editor-tick", "editor-command-click", "editor-click":
            guard let document = main.selectedDocument, document.editing, let editor = document.editor else {
                log("error the selected note is not being edited"); return true
            }
            let n = Int(info["value"] ?? "") ?? -1
            switch action {
            case "editor-tick":
                // The tick itself, as a click on the box calls it.
                guard let box = boxes(in: editor).dropFirst(max(n, 0)).first, n >= 0 else { log("error no box \(info["value"] ?? "")"); return true }
                let done = editor.tickCheckbox(at: box.location)
                log("editor tick \(n) ticked=\(done) box=\(editor.text(box).debugDescription) \(document.debugState)")
            case "editor-command-click":
                // What Command-click on the link calls, without the mouse.
                guard let range = links(of: document, editor)[safe: n] else { log("error no link \(info["value"] ?? "")"); return true }
                let followed = document.followLink(inEditorAt: range.location + 1, point: .zero)
                log("editor command-click \(n) followed=\(followed) selected=\(main.selected?.title.debugDescription ?? "-")")
            default:
                // A real click: a mouse-down event through the text view's
                // own hit test, at the centre of the character. `kind` is box
                // or link; `modifiers` is none or command.
                let kind = info["kind"] ?? "box"
                let range: NSRange?
                switch kind {
                case "box": range = boxes(in: editor)[safe: n]
                case "link": range = links(of: document, editor)[safe: n]
                default: range = nil
                }
                guard let range, let window = editor.window else { log("error no \(kind) \(info["value"] ?? "")"); return true }
                // The second character: inside the box's brackets, on a link's label.
                let index = range.location + 1
                let screen = editor.firstRect(forCharacterRange: NSRange(location: index, length: 1), actualRange: nil)
                guard screen != .zero else { log("error the character is not on screen"); return true }
                let spot = window.convertFromScreen(screen)
                let point = NSPoint(x: spot.midX, y: spot.midY)
                let flags: NSEvent.ModifierFlags = info["modifiers"] == "command" ? [.command] : []
                func event(_ type: NSEvent.EventType) -> NSEvent? {
                    NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                }
                guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { log("error cannot make the event"); return true }
                // A click that misses falls to AppKit's tracking loop, which
                // waits for the button to come up: it is queued first.
                window.postEvent(up, atStart: false)
                editor.mouseDown(with: down)
                log("editor click \(kind) \(n) modifiers=\(info["modifiers"] ?? "none") selected=\(main.selected?.title.debugDescription ?? "-") \(document.debugState)")
            }
            return true
        default:
            return false
        }
    }

    /// The checklist boxes of the text, in order, as the styler marked them.
    private static func boxes(in editor: NoteTextView) -> [NSRange] {
        guard let storage = editor.textStorage else { return [] }
        var found: [NSRange] = []
        storage.enumerateAttribute(NoteStyler.checkbox, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if value != nil, range.length == 3 { found.append(range) }
        }
        return found
    }

    /// The links of the text as it is now, as the core reads them, in order.
    private static func links(of document: DocumentTabController, _ editor: NoteTextView) -> [NSRange] {
        guard let core = WorkspaceStore.shared.workspace(document.workspaceID)?.core else { return [] }
        return core.linksInText(note: document.path, text: editor.string)
            .map { NSRange(location: Int($0.utf16Start), length: Int($0.utf16End) - Int($0.utf16Start)) }
    }
    #else
    static func handle(_ action: String, _ info: [String: String], request id: String, main: MainWindowController) -> Bool { false }
    #endif
}

#if DEBUG
private extension NoteTextView {
    func text(_ range: NSRange) -> String { (string as NSString).substring(with: range) }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
#endif
