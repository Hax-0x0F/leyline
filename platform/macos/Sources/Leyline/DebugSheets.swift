import AppKit

/// What the Debug bridge sees of the alerts and sheets that are open in
/// every window (GUI round 5b, O1 and O2). `ui.sh alert` used to read only
/// the newest alert that `Alerts.run` showed: an alert on another tab, a
/// SwiftUI confirmation in Settings, or a sheet shown without `Alerts.run`
/// was invisible to it, and `quit` then did nothing without saying why.
/// Release builds contain none of it.
#if DEBUG
@MainActor
enum DebugSheets {
    enum State: String {
        /// On screen, with nothing on top of it: it can be answered.
        case shown
        /// On screen, under a sheet of its own.
        case covered
        /// Not on screen yet: its window shows another sheet first.
        case waiting
    }

    /// One alert or sheet, as the bridge reports it.
    struct Sheet {
        /// The window it belongs to: its identifier, such as `main.window` or
        /// `settings`, or `app-modal` for an alert without a window.
        var window: String
        /// The tab whose flow asked, when the flow named it.
        var tab: String?
        var state: State
        var title: String
        var text: String
        var facts: [String]
        var buttons: [String]
        /// Presses button `index`.
        var press: (Int) -> Void = { _ in }
        /// The field a person types into, if it has one.
        var field: NSTextField?
        /// The root window it blocks, nil for an app-modal alert.
        weak var root: NSWindow?
    }

    // MARK: Reading

    /// Every open alert and sheet: the sheets attached to each window, in
    /// window order with a sheet's own sheets after it, then alerts that
    /// wait for their window or run app-modal.
    static func all() -> [Sheet] {
        var result: [Sheet] = []
        var covered = Set<ObjectIdentifier>()
        func visit(_ sheet: NSWindow, root: NSWindow) {
            covered.insert(ObjectIdentifier(sheet))
            // A sheet that AppKit holds back until the window's current one
            // ends is not on screen yet, whether or not it is listed.
            let state: State = !sheet.isVisible ? .waiting : sheet.attachedSheet != nil ? .covered : .shown
            if let entry = Alerts.open.first(where: { $0.alert.window === sheet }) {
                result.append(describe(entry, state: state, root: root))
            } else {
                result.append(describe(sheet, state: state, root: root))
            }
            for child in sheet.sheets { visit(child, root: root) }
        }
        for window in NSApp.windows where window.sheetParent == nil && !window.isSheet {
            for sheet in window.sheets { visit(sheet, root: window) }
        }
        for entry in Alerts.open where !covered.contains(ObjectIdentifier(entry.alert.window)) {
            covered.insert(ObjectIdentifier(entry.alert.window))
            let state: State = entry.window == nil && entry.alert.window.isVisible ? .shown : .waiting
            result.append(describe(entry, state: state, root: entry.window))
        }
        if let modal = NSApp.modalWindow, !covered.contains(ObjectIdentifier(modal)) {
            result.append(describe(modal, state: modal.attachedSheet != nil ? .covered : .shown, root: nil))
        }
        return result
    }

    /// An alert that `Alerts.run` shows: its own text, facts and buttons.
    private static func describe(_ entry: Alerts.Entry, state: State, root: NSWindow?) -> Sheet {
        let alert = entry.alert
        return Sheet(window: root.map(name) ?? "app-modal", tab: entry.owner, state: state,
                     title: alert.messageText, text: alert.informativeText,
                     facts: DebugBridge.accessoryFacts(of: alert), buttons: alert.buttons.map(\.title),
                     press: { alert.buttons[$0].performClick(nil) },
                     field: alert.accessoryView.flatMap(firstTextField), root: root)
    }

    /// Any other sheet (a SwiftUI confirmation, an open panel, an alert shown
    /// without `Alerts.run`): read from its views. The title is the window's
    /// title, or else its first label; the other labels are its facts.
    private static func describe(_ sheet: NSWindow, state: State, root: NSWindow?) -> Sheet {
        let view = sheet.contentView
        var labels = view.map(DebugSheets.labels(in:)) ?? []
        let title = sheet.title.isEmpty ? (labels.isEmpty ? "" : labels.removeFirst()) : sheet.title
        let buttons = view.map(DebugSheets.buttons(in:)) ?? []
        return Sheet(window: root.map(name) ?? "app-modal", tab: nil, state: state, title: title, text: "",
                     facts: labels, buttons: buttons.map(\.title),
                     press: { buttons[$0].performClick(nil) },
                     field: view.flatMap(firstTextField), root: root)
    }

    static func name(_ window: NSWindow) -> String {
        if let id = window.identifier?.rawValue, !id.isEmpty { return id }
        return window.title.isEmpty ? "window" : window.title
    }

    /// Labels only: a field a person types into, or a secure one, never
    /// reaches the log.
    private static func labels(in view: NSView) -> [String] {
        if let field = view as? NSTextField {
            guard !(field is NSSecureTextField), !field.isBezeled, !field.isEditable, !field.isHiddenOrHasHiddenAncestor
            else { return [] }
            return field.stringValue.isEmpty ? [] : [field.stringValue]
        }
        return view.subviews.flatMap(labels(in:))
    }

    private static func buttons(in view: NSView) -> [NSButton] {
        if let button = view as? NSButton {
            return button.title.isEmpty || button.isHiddenOrHasHiddenAncestor ? [] : [button]
        }
        return view.subviews.flatMap(buttons(in:))
    }

    static func firstTextField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        for sub in view.subviews { if let found = firstTextField(in: sub) { return found } }
        return nil
    }

    // MARK: Answers

    /// The line for sheet `number`. It starts as the earlier one-alert line
    /// did, so loops that grep for a title or a fact still match.
    static func line(_ sheet: Sheet, number: Int) -> String {
        "alert title=\(sheet.title.debugDescription) text=\(sheet.text.debugDescription) facts=\(sheet.facts.debugDescription)"
            + " buttons=\(sheet.buttons) sheet=\(number) window=\(sheet.window.debugDescription)"
            + (sheet.tab.map { " tab=\($0.debugDescription)" } ?? "") + " state=\(sheet.state.rawValue)"
    }

    /// The answer to `alert`: one line per sheet and a last line with the
    /// count, or `alert none`.
    static func lines(_ sheets: [Sheet]) -> [String] {
        guard !sheets.isEmpty else { return ["alert none"] }
        return sheets.enumerated().map { line($1, number: $0) } + ["alert done count=\(sheets.count)"]
    }

    /// The sheet that `alert-press` and `alert-field` act on: sheet `number`
    /// when given, otherwise the only one that is shown. Never one that
    /// waits or is covered, which a person cannot answer either.
    static func target(_ sheets: [Sheet], number: Int?) -> Result<Sheet, Refusal> {
        if let number {
            guard sheets.indices.contains(number) else { return .failure(.noSuchSheet(number, list: summary(sheets))) }
            let sheet = sheets[number]
            guard sheet.state == .shown else { return .failure(.notShown(number, sheet.state, list: summary(sheets))) }
            return .success(sheet)
        }
        let shown = sheets.filter { $0.state == .shown }
        switch shown.count {
        case 1: return .success(shown[0])
        case 0: return .failure(.noneShown(list: summary(sheets)))
        default: return .failure(.severalShown(list: summary(sheets)))
        }
    }

    enum Refusal: Error, Equatable {
        case noSuchSheet(Int, list: String)
        case notShown(Int, State, list: String)
        case noneShown(list: String)
        case severalShown(list: String)

        var message: String {
            switch self {
            case let .noSuchSheet(n, list): "error no sheet \(n); open: \(list)"
            case let .notShown(n, state, list): "error sheet \(n) is \(state.rawValue), not shown; open: \(list)"
            case let .noneShown(list): "error no alert is shown; open: \(list)"
            case let .severalShown(list): "error several alerts are shown, name one by its sheet number; open: \(list)"
            }
        }
    }

    /// `0 main.window "Title" shown; 1 settings "Other" waiting`, or `none`.
    /// Each keeps its number in the whole list, also when `only` leaves
    /// some out.
    static func summary(_ sheets: [Sheet], only: (Sheet) -> Bool = { _ in true }) -> String {
        let listed = sheets.enumerated().filter { only($0.element) }.map { number, sheet in
            "\(number) \(sheet.window)\(sheet.tab.map { " tab=\($0.debugDescription)" } ?? "") \(sheet.title.debugDescription) \(sheet.state.rawValue)"
        }
        return listed.isEmpty ? "none" : listed.joined(separator: "; ")
    }

    /// What keeps `quit` (every sheet) or `window-close` of `window` (its
    /// sheets and app-modal alerts) from acting, or nil when nothing does.
    static func blockers(_ sheets: [Sheet], window: NSWindow? = nil) -> String? {
        let blocks: (Sheet) -> Bool = { sheet in window.map { sheet.root == nil || sheet.root === $0 } ?? true }
        return sheets.contains(where: blocks) ? summary(sheets, only: blocks) : nil
    }
}
#endif
