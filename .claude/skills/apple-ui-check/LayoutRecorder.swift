// Copy into the UI test target. Records element frames while typing and scrolling, one "LAYOUT {json}"
// line per settled step, for .baseline/layout_diff.py. Keyboard keys and unlabeled containers are left out.
import XCTest

final class LayoutRecorder {
    let app: XCUIApplication
    let screen: String

    init(_ app: XCUIApplication, screen: String) {
        self.app = app
        self.screen = screen
    }

    /// Types `text` one character at a time and records after each one.
    func typeSlowly(into field: XCUIElement, _ text: String, name: String) {
        field.tap()
        _ = app.keyboards.firstMatch.waitForExistence(timeout: 3)
        record(step: "focus \(name)", kind: "start", field: name)
        var typed = (field.value as? String) ?? ""
        if typed == field.placeholderValue { typed = "" }
        for (i, ch) in text.enumerated() {
            field.typeText(String(ch))
            typed.append(ch)
            record(step: "type \(name) \(i + 1)", kind: "type", field: name, typed: typed)
        }
    }

    /// Drags the scroll view up `steps` times and records after each drag.
    func scrollInSteps(_ scroll: XCUIElement, steps: Int = 6, name: String) {
        record(step: "scroll \(name) 0", kind: "start", viewport: scroll.frame)
        for i in 1...steps {
            let from = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            let to = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            from.press(forDuration: 0.05, thenDragTo: to)
            record(step: "scroll \(name) \(i)", kind: "scroll", viewport: scroll.frame)
        }
    }

    func record(step: String, kind: String, field: String = "", typed: String? = nil, viewport: CGRect? = nil) {
        guard let root = try? app.snapshot() else { return }
        var elements: [[String: Any]] = []
        walk(root, inScroll: false, into: &elements)
        var line: [String: Any] = ["screen": screen, "step": step, "kind": kind, "field": field,
                                   "elements": elements]
        if let typed { line["typed"] = typed }
        if let v = viewport { line["viewport"] = [v.minX, v.minY, v.width, v.height] }
        if let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]),
           let json = String(data: data, encoding: .utf8) {
            print("LAYOUT " + json)
        }
    }

    private func walk(_ s: XCUIElementSnapshot, inScroll: Bool, into out: inout [[String: Any]]) {
        if s.elementType == .keyboard { return }
        let scrolls = [.scrollView, .table, .collectionView].contains(s.elementType)
        if !s.identifier.isEmpty || !s.label.isEmpty {
            let f = s.frame
            out.append(["type": Self.name(s.elementType), "id": s.identifier, "label": s.label,
                        "frame": [f.minX, f.minY, f.width, f.height],
                        "value": (s.value as? String) ?? "", "scroll": inScroll])
        }
        for child in s.children {
            walk(child, inScroll: inScroll || scrolls, into: &out)
        }
    }

    private static func name(_ t: XCUIElement.ElementType) -> String {
        switch t {
        case .button: return "button"
        case .cell: return "cell"
        case .staticText: return "text"
        case .textField, .secureTextField, .searchField: return "field"
        case .textView: return "textView"
        case .image: return "image"
        case .navigationBar: return "navigationBar"
        case .tabBar: return "tabBar"
        case .toolbar: return "toolbar"
        case .menu, .menuItem, .menuButton, .popUpButton: return "menu"
        case .switch, .toggle: return "switch"
        case .slider: return "slider"
        default: return "other"
        }
    }
}

// Example, in a UI test:
//
//   let app = XCUIApplication()
//   app.launchArguments += ["-open-screen", "add-expense"]  // a debug argument that opens the screen
//   app.launch()
//   let rec = LayoutRecorder(app, screen: "add-expense")
//   rec.typeSlowly(into: app.textFields["Amount"], "1234.56", name: "Amount")
//   rec.scrollInSteps(app.scrollViews.firstMatch, name: "form")
