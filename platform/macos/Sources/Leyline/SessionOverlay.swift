import AppKit
import Observation
import SwiftUI

/// What a session tab says while it has no session on screen (ADR 0033,
/// section 2): after it was restored at launch, after a failure, after the
/// connection ended, and while it connects.
@MainActor
@Observable
final class SessionOverlayModel {
    enum Phase: Equatable {
        /// A session is shown, or the page is loading: no overlay.
        case hidden
        case notConnected
        case connecting
    }

    var phase: Phase = .hidden
    var name = ""
    /// Where it connects, `user@host:port` or the page's address.
    var address = ""
    /// What went wrong, as text; `nil` for a tab that never connected.
    var message: String?
    /// The current step in words, while connecting.
    var step = ""
    /// Connect, Reconnect or Log In Again…
    var connectTitle = L("Connect")
    var canConnect = true
    /// Log In As…, where the entry has logins to choose from.
    var canLogInAs = false
    var logInAs: () -> Void = {}
    /// Notes that name the resource, shown below.
    var notes: [NoteMention] = []

    var connect: () -> Void = {}
    var cancel: () -> Void = {}
    var close: () -> Void = {}
    var openNote: (String) -> Void = { _ in }
}

/// The view over a session tab's content. HIG, Buttons: one prominent
/// button (Connect or Reconnect); Progress indicators: a description of
/// the step, and Cancel where interrupting is harmless; Writing: say what
/// happened and how to go on.
struct SessionOverlayView: View {
    let model: SessionOverlayModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(model.name).font(.largeTitle).accessibilityAddTraits(.isHeader).textSelection(.enabled)
                    .accessibilityIdentifier("session.name")
                if !model.address.isEmpty {
                    Text(model.address).foregroundStyle(.secondary).textSelection(.enabled)
                        .accessibilityIdentifier("session.address")
                }
                switch model.phase {
                case .connecting:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(model.step).accessibilityIdentifier("session.step")
                    }
                    Button(L("Cancel")) { model.cancel() }
                        .accessibilityIdentifier("session.cancel")
                case .notConnected:
                    if let message = model.message {
                        Label(message, systemImage: "xmark.circle.fill")
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("session.error")
                    } else {
                        Text(LS("Not connected")).foregroundStyle(.secondary).accessibilityIdentifier("session.state")
                    }
                    HStack(spacing: 10) {
                        if model.canConnect {
                            Button(model.connectTitle) { model.connect() }
                                .buttonStyle(.borderedProminent)
                                .keyboardShortcut(.defaultAction)
                                .accessibilityIdentifier("session.connect")
                        }
                        if model.canLogInAs {
                            Button(LL("Log In As…")) { model.logInAs() }
                                .accessibilityIdentifier("session.logInAs")
                        }
                        Button(L("Close")) { model.close() }
                            .accessibilityIdentifier("session.close")
                    }
                case .hidden:
                    EmptyView()
                }
                if model.phase != .hidden, !model.notes.isEmpty {
                    DetailSection(title: L("Notes")) {
                        ForEach(model.notes, id: \.path) { note in
                            OpenLink(title: D(note.title), symbol: "doc.text", identifier: "session.note.\(note.path)") { model.openNote(note.path) }
                        }
                    }
                    .padding(.top, 10)
                    .accessibilityIdentifier("session.notes")
                }
            }
            .padding(.horizontal, ViewLayout.margin)
            .padding(.vertical, ViewLayout.pageInset)
            .frame(maxWidth: ViewLayout.pageWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("session.overlay")
    }
}

/// The overlay's hosting view, laid over a session tab's content.
@MainActor
final class SessionOverlayHost {
    let model = SessionOverlayModel()
    let view: NSHostingView<SessionOverlayView>

    init() {
        view = NSHostingView(rootView: SessionOverlayView(model: model))
        view.sizingOptions = []
        view.translatesAutoresizingMaskIntoConstraints = false
        view.isHidden = true
    }

    /// Lays the overlay over `area`, inside `root`.
    func install(in root: NSView, over area: NSView) {
        root.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: area.topAnchor),
            view.bottomAnchor.constraint(equalTo: area.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: area.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: area.trailingAnchor),
        ])
    }

    func update() { view.isHidden = model.phase == .hidden }
}
