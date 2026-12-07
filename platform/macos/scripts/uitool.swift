// A small helper for scripts/ui.sh and scripts/check-ui-env.sh. It only acts
// on the one process that the caller names by PID, and never posts keyboard
// or mouse events.
//
//   uitool env                       permissions and session state, as key=value
//   uitool pid <app bundle path>     the PID of the running app at exactly that path
//   uitool post <app bundle path> <channel> k=v ...
//                                    sends one request to that app on that channel
//   uitool windows <pid>             on-screen window ids of that PID (windows and panels)
//   uitool ax-tree <pid> [depth]     the accessibility tree of that PID
//   uitool ax-press <pid> <id>       AXPress on the element with that identifier
import AppKit
import ApplicationServices
import CoreGraphics

func fail(_ message: String, _ code: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

let args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { fail("usage: uitool env|pid|post|windows|ax-tree|ax-press …") }

func pid(_ text: String) -> pid_t {
    guard let value = pid_t(text), value > 0 else { fail("not a PID: \(text)") }
    return value
}

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

func text(_ value: AnyObject?) -> String? {
    switch value {
    case let s as String: s.isEmpty ? nil : s
    case let n as NSNumber: n.stringValue
    default: nil
    }
}

func children(_ element: AXUIElement) -> [AXUIElement] {
    (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
}

func requireTrust() {
    guard AXIsProcessTrusted() else {
        fail("Accessibility is not granted to this process chain (System Settings › Privacy & Security › Accessibility).", 3)
    }
}

switch command {
case "env":
    let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
    let locked = (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
    let onConsole = (session[kCGSessionOnConsoleKey as String] as? Bool) ?? false
    print("accessibility=\(AXIsProcessTrusted())")
    print("screen_recording=\(CGPreflightScreenCaptureAccess())")
    print("session_on_console=\(onConsole)")
    print("screen_locked=\(locked)")

case "pid":
    guard args.count == 2 else { fail("usage: uitool pid <app bundle path>") }
    let wanted = URL(fileURLWithPath: args[1]).standardizedFileURL.resolvingSymlinksInPath().path
    let match = NSWorkspace.shared.runningApplications.first {
        $0.bundleURL?.standardizedFileURL.resolvingSymlinksInPath().path == wanted
    }
    guard let match else { exit(1) }
    print(match.processIdentifier)

case "post":
    guard args.count >= 3 else { fail("usage: uitool post <app bundle path> <channel> key=value …") }
    // The app's bundle id, from its own Info.plist, so it is defined only by
    // scripts/signing.sh. DebugBridge.requestName builds the same name.
    guard let bundleID = Bundle(url: URL(fileURLWithPath: args[1]))?.bundleIdentifier else {
        fail("no bundle id in \(args[1])")
    }
    var info: [String: String] = [:]
    for pair in args.dropFirst(3) {
        guard let eq = pair.firstIndex(of: "=") else { fail("not key=value: \(pair)") }
        info[String(pair[..<eq])] = String(pair[pair.index(after: eq)...])
    }
    let name = Notification.Name("\(bundleID).\(args[2]).request")
    DistributedNotificationCenter.default().postNotificationName(name, object: nil, userInfo: info, deliverImmediately: true)

case "windows":
    guard args.count == 2 else { fail("usage: uitool windows <pid>") }
    let owner = pid(args[1])
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in list where (w[kCGWindowOwnerPID as String] as? pid_t) == owner && ((w[kCGWindowLayer as String] as? Int) ?? 99) < 20 {
        if let id = w[kCGWindowNumber as String] as? Int { print(id) }
    }

case "ax-tree":
    guard args.count >= 2 else { fail("usage: uitool ax-tree <pid> [depth]") }
    requireTrust()
    let app = AXUIElementCreateApplication(pid(args[1]))
    let maxDepth = args.count > 2 ? Int(args[2]) ?? 8 : 8
    func dump(_ e: AXUIElement, _ depth: Int) {
        let role = text(attribute(e, kAXRoleAttribute)) ?? "?"
        var parts = [role]
        if let id = text(attribute(e, kAXIdentifierAttribute)) { parts.append("id=\(id)") }
        if let t = text(attribute(e, kAXTitleAttribute)) { parts.append("title=\(t.debugDescription)") }
        if let d = text(attribute(e, kAXDescriptionAttribute)) { parts.append("label=\(d.debugDescription)") }
        // A long value is a wrapped state or a warning (ssh.state, settings.bw.status):
        // print it whole up to 600 characters. A text area holds a whole
        // document, so it keeps the short limit (issue #4, F-AX1).
        let valueLimit = role == kAXTextAreaRole as String ? 80 : 600
        if let v = text(attribute(e, kAXValueAttribute)), v.count < valueLimit { parts.append("value=\(v.debugDescription)") }
        print(String(repeating: "  ", count: depth) + parts.joined(separator: " "))
        // The menu bar includes system menus with this person's recent items.
        if role == kAXMenuBarRole as String { return }
        if depth < maxDepth { for c in children(e) { dump(c, depth + 1) } }
    }
    dump(app, 0)

case "ax-press":
    guard args.count == 3 else { fail("usage: uitool ax-press <pid> <identifier>") }
    requireTrust()
    let app = AXUIElementCreateApplication(pid(args[1]))
    func find(_ e: AXUIElement, _ depth: Int) -> AXUIElement? {
        if text(attribute(e, kAXIdentifierAttribute)) == args[2] { return e }
        guard depth < 40 else { return nil }
        for c in children(e) { if let f = find(c, depth + 1) { return f } }
        return nil
    }
    guard let element = find(app, 0) else { fail("no element with identifier \(args[2])", 1) }
    let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
    if result == .cannotComplete {
        // -25205: the AX call got no usable answer from the app. Seen on
        // the Settings bw confirm (GUI round 5b, O2): the removal ran, yet
        // AXPress reported this. Likely, not proven: the press closes the
        // confirmation, and the element that took the call is gone before
        // the app replies. Only a button that is gone afterwards counts as
        // pressed; one that is still there fails as before.
        for _ in 0 ..< 20 {
            if find(app, 0) == nil {
                print("pressed \(args[2]) (it closed; AX answered -25205, kAXErrorCannotComplete)")
                exit(0)
            }
            usleep(100_000)
        }
        fail("AXPress failed: -25205 (kAXErrorCannotComplete), and \(args[2]) is still there", 1)
    }
    guard result == .success else { fail("AXPress failed: \(result.rawValue)", 1) }
    print("pressed \(args[2])")

default:
    fail("unknown command: \(command)")
}
