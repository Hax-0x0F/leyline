// Copy into the app target. Debug builds, and builds with the FEEDBACK compilation condition (TestFlight,
// builds for testers), collect problem reports for .baseline/feedback.py. Release builds compile none of it.
#if DEBUG || FEEDBACK
import Foundation
import OSLog
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AppKit)
import AppKit
#endif
#if os(iOS)
import ReplayKit
#endif
#if canImport(MetricKit) && !os(tvOS)
import MetricKit
#endif

/// Collects what an agent needs to reproduce a problem: the tester's note, the recent steps, the screen,
/// UI settings, a screenshot, recent logs, a clip of the last seconds (iOS), and earlier crashes.
@MainActor
final class Feedback {
    static let shared = Feedback()

    /// Name of the visible screen; set it in each screen's `onAppear`.
    var screen = ""
    /// A short, non-sensitive description of the app state: route, counts, flags. Never personal data.
    var state: () -> [String: String] = { [:] }
    /// macOS builds for others: the tracker's new-issue page, such as https://example.com/owner/repo/issues/new.
    var issueURL: URL?

    private var steps: [String] = []
    private let maxSteps = 30
    private let clipSeconds: TimeInterval = 15
    #if canImport(MetricKit) && !os(tvOS)
    private let crashes = CrashCollector()
    #endif

    /// Call once at launch.
    func start() {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        #if os(iOS)
        RPScreenRecorder.shared().startClipBuffering { _ in }
        #endif
        #if canImport(MetricKit) && !os(tvOS)
        MXMetricManager.shared.add(crashes)
        #endif
    }

    /// Record a user action: "open Expenses", "tap Add", "type in Amount". No typed values.
    func step(_ text: String) {
        steps.append("\(Self.time.string(from: Date())) \(text)")
        if steps.count > maxSteps { steps.removeFirst(steps.count - maxSteps) }
    }

    /// Take what must be captured now, before the report sheet covers the screen.
    func capture() async -> Draft {
        let id = Self.stamp.string(from: Date())
        let dir = Self.folder.appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let draft = Draft(id: id, dir: dir, screen: screen, steps: steps, state: state())
        if let png = Self.screenshot() {
            try? png.write(to: dir.appendingPathComponent("screen.png"))
            draft.hasImage = true
        }
        #if os(iOS)
        let clip = dir.appendingPathComponent("clip.mp4")
        if (try? await RPScreenRecorder.shared().exportClip(to: clip, duration: clipSeconds)) != nil {
            draft.hasClip = true
        }
        #endif
        return draft
    }

    /// Write the report. Returns the report folder.
    @discardableResult
    func submit(_ draft: Draft, note: String) -> URL {
        let fm = FileManager.default
        if !draft.includeImage { try? fm.removeItem(at: draft.dir.appendingPathComponent("screen.png")) }
        if !draft.includeClip { try? fm.removeItem(at: draft.dir.appendingPathComponent("clip.mp4")) }
        if draft.includeLogs, let logs = Self.recentLogs() {
            try? logs.write(to: draft.dir.appendingPathComponent("logs.txt"), atomically: true, encoding: .utf8)
        }
        var crashFiles: [String] = []
        let pending = Self.folder.appendingPathComponent("crashes", isDirectory: true)
        for file in (try? fm.contentsOfDirectory(at: pending, includingPropertiesForKeys: nil)) ?? [] {
            if (try? fm.moveItem(at: file, to: draft.dir.appendingPathComponent("crash-" + file.lastPathComponent))) != nil {
                crashFiles.append("crash-" + file.lastPathComponent)
            }
        }
        let report: [String: Any] = [
            "id": draft.id, "note": note, "screen": draft.screen, "steps": draft.steps, "state": draft.state,
            "settings": Self.settings(), "build": Self.build(), "device": Self.device(), "crashes": crashFiles,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: draft.dir.appendingPathComponent("report.json"))
        }
        return draft.dir
    }

    /// A zip of the report, for sending; nil when it cannot be made.
    func zip(_ dir: URL) -> URL? {
        var out: URL?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: dir, options: .forUploading, error: &error) { zipped in
            let dest = dir.deletingLastPathComponent().appendingPathComponent(dir.lastPathComponent + ".zip")
            try? FileManager.default.removeItem(at: dest)
            if (try? FileManager.default.copyItem(at: zipped, to: dest)) != nil { out = dest }
        }
        return out
    }

    #if os(macOS)
    /// For testers on macOS: reveal the zip and open a new issue with the note filled in.
    func send(_ dir: URL, note: String) {
        guard let zip = zip(dir) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([zip])
        guard let base = issueURL, var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return }
        let build = Self.build().map { "\($0.key): \($0.value)" }.sorted().joined(separator: ", ")
        let body = "\(note)\n\nScreen: \(screen)\nBuild: \(build)\n\nAttach \(zip.lastPathComponent) from the Finder window."
        parts.queryItems = [URLQueryItem(name: "title", value: String(note.prefix(70))),
                            URLQueryItem(name: "body", value: body)]
        if let url = parts.url { NSWorkspace.shared.open(url) }
    }
    #endif

    // MARK: - Collected data

    static var folder: URL {
        #if os(tvOS)
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]  // tvOS keeps no other local storage
        #else
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #endif
        #if os(macOS)
        return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "app").appendingPathComponent("Feedback")
        #else
        return base.appendingPathComponent("Feedback")
        #endif
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private static func screenshot() -> Data? {
        #if canImport(UIKit)
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first else { return nil }
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        return image.pngData()
        #elseif canImport(AppKit)
        // The app's own window: needs no screen recording permission.
        guard let view = (NSApp.keyWindow ?? NSApp.mainWindow)?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
        #else
        return nil
        #endif
    }

    /// The last five minutes of this process's log. Values logged as private stay redacted outside Debug.
    private static func recentLogs() -> String? {
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier) else { return nil }
        let since = store.position(date: Date().addingTimeInterval(-300))
        guard let entries = try? store.getEntries(at: since) else { return nil }
        let subsystem = Bundle.main.bundleIdentifier ?? ""
        let lines = entries.compactMap { $0 as? OSLogEntryLog }
            .filter { subsystem.isEmpty || $0.subsystem.hasPrefix(subsystem) }
            .suffix(400)
            .map { "\(time.string(from: $0.date)) [\($0.category)] \($0.composedMessage)" }
        return lines.joined(separator: "\n")
    }

    private static func settings() -> [String: String] {
        var out = ["locale": Locale.current.identifier,
                   "languages": Locale.preferredLanguages.prefix(3).joined(separator: ",")]
        #if canImport(UIKit)
        out["textSize"] = UIApplication.shared.preferredContentSizeCategory.rawValue
        out["appearance"] = UITraitCollection.current.userInterfaceStyle == .dark ? "dark" : "light"
        #if os(iOS)
        out["orientation"] = String(UIDevice.current.orientation.rawValue)
        #endif
        #elseif canImport(AppKit)
        out["appearance"] = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? "dark" : "light"
        #endif
        return out
    }

    private static func build() -> [String: String] {
        let info = Bundle.main.infoDictionary ?? [:]
        return ["version": info["CFBundleShortVersionString"] as? String ?? "",
                "build": info["CFBundleVersion"] as? String ?? "",
                "commit": info["GitCommit"] as? String ?? ""]
    }

    private static func device() -> [String: String] {
        var name = utsname()
        uname(&name)
        let model = withUnsafeBytes(of: name.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        let thermal = ["nominal", "fair", "serious", "critical"]
        let state = ProcessInfo.processInfo.thermalState.rawValue
        return ["model": model, "system": ProcessInfo.processInfo.operatingSystemVersionString,
                "thermal": state < thermal.count ? thermal[state] : String(state),
                "memoryMB": String(ProcessInfo.processInfo.physicalMemory / 1_048_576)]
    }
}

/// What was captured when the tester asked to report, and what they chose to send.
@MainActor
final class Draft: ObservableObject {
    let id: String
    let dir: URL
    let screen: String
    let steps: [String]
    let state: [String: String]
    var hasImage = false
    var hasClip = false
    @Published var includeImage = true
    @Published var includeClip = true
    @Published var includeLogs = true

    init(id: String, dir: URL, screen: String, steps: [String], state: [String: String]) {
        self.id = id
        self.dir = dir
        self.screen = screen
        self.steps = steps
        self.state = state
    }
}

#if canImport(MetricKit) && !os(tvOS)
/// Crash and hang diagnostics arrive at a later launch; they wait in Feedback/crashes for the next report.
final class CrashCollector: NSObject, MXMetricManagerSubscriber {
    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #if os(macOS)
        let pending = dir.appendingPathComponent(Bundle.main.bundleIdentifier ?? "app")
            .appendingPathComponent("Feedback/crashes")
        #else
        let pending = dir.appendingPathComponent("Feedback/crashes")
        #endif
        try? FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
        for (i, payload) in payloads.enumerated() {
            let name = "\(Int(Date().timeIntervalSince1970))-\(i).json"
            try? payload.jsonRepresentation().write(to: pending.appendingPathComponent(name))
        }
    }
}
#endif

/// The report sheet. Present it after `Feedback.shared.capture()`.
struct FeedbackView: View {
    @ObservedObject var draft: Draft
    @State private var note = ""
    @State private var saved: URL?
    var onClose: () -> Void

    var body: some View {
        Form {
            TextField("What went wrong?", text: $note, axis: .vertical)
            if draft.hasImage { Toggle("Screenshot", isOn: $draft.includeImage) }
            if draft.hasClip { Toggle("Last seconds of video", isOn: $draft.includeClip) }
            Toggle("App logs", isOn: $draft.includeLogs)
            if let saved {
                Text("Saved. The agent collects it with feedback.py pull.")
                #if os(iOS)
                if let zip = Feedback.shared.zip(saved) { ShareLink("Send to someone", item: zip) }
                #endif
                Button("Close", action: onClose)
            } else {
                Button("Save report") {
                    let dir = Feedback.shared.submit(draft, note: note)
                    #if os(macOS)
                    if Feedback.shared.issueURL != nil { Feedback.shared.send(dir, note: note) }
                    #endif
                    saved = dir
                }
                .disabled(note.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Cancel", role: .cancel) {
                    try? FileManager.default.removeItem(at: draft.dir)
                    onClose()
                }
            }
        }
    }
}

#if os(iOS)
extension Notification.Name {
    static let feedbackShake = Notification.Name("FeedbackShake")
}

extension UIWindow {
    // Shaking the device opens the report sheet; see `feedbackOnShake()`.
    open override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake { NotificationCenter.default.post(name: .feedbackShake, object: nil) }
        super.motionEnded(motion, with: event)
    }
}

private struct FeedbackOnShake: ViewModifier {
    @State private var draft: Draft?

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .feedbackShake)) { _ in
                guard draft == nil else { return }
                Task { draft = await Feedback.shared.capture() }
            }
            .sheet(isPresented: Binding(get: { draft != nil }, set: { if !$0 { draft = nil } })) {
                if let draft { FeedbackView(draft: draft) { self.draft = nil } }
            }
    }
}

extension View {
    /// Attach to the root view: shaking the device opens the report sheet.
    func feedbackOnShake() -> some View { modifier(FeedbackOnShake()) }
}
#endif
#endif
