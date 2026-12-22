import AppKit
import LeylineFFI
import SwiftUI

// What the window shows when there is nothing to show in it. All of these
// have one style, the system's ContentUnavailableView (issue #91; HIG,
// Writing: a blank screen gives a next step).

/// Shown when no workspace is open (ADR 0033, section 9): add the first
/// device, join a team, or open a recent workspace. One button is
/// prominent; everything else waits (HIG, Onboarding: postpone nonessential
/// setup).
struct WelcomeView: View {
    var recent: [URL] = []

    /// The most recent workspaces that the welcome view lists.
    static let recentShown = 5

    var body: some View {
        // It scrolls in a window that is too low for all of it, and is
        // centred in any other.
        GeometryReader { space in
            ScrollView {
                content.frame(maxWidth: .infinity, minHeight: space.size.height)
            }
        }
        // A container of its own, so the buttons keep their identifiers
        // instead of all taking this one.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("welcome")
    }

    private var content: some View {
        ContentUnavailableView {
            Label(L("Welcome to Leyline"), systemImage: "server.rack")
        } description: {
            Text(L("Leyline keeps your devices, how to reach them and your notes in a workspace: a folder on this computer that you can share with your team."))
        } actions: {
            // One view: the system puts several actions side by side.
            VStack(spacing: 16) {
                HStack(spacing: 12) {
                    Button(L("Add Your First Device")) { send(#selector(AppDelegate.addFirstDevice(_:))) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("welcome.addDevice")
                    Button(L("Join a Team…")) { send(#selector(AppDelegate.joinTeam(_:))) }
                        .accessibilityIdentifier("welcome.join")
                }
                .controlSize(.large)
                // Whole titles, in every language.
                .fixedSize()
                if !recent.isEmpty { recentList }
                others
            }
        }
    }

    private var recentList: some View {
        VStack(spacing: 4) {
            Text(L("Recent"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(recent.prefix(Self.recentShown).enumerated()), id: \.offset) { n, url in
                // The name, not the path: the path is in the help tag
                // (ADR 0033, section 6).
                Button { open(url) } label: {
                    Label(D(url.lastPathComponent), systemImage: FilePlace.looksLikeFile(url) ? "doc" : "folder")
                }
                .buttonStyle(.link)
                .help(D(url.path))
                .accessibilityIdentifier("welcome.recent.\(n)")
            }
        }
    }

    /// The quieter ways in: a workspace that is there already, and the
    /// made-up example.
    private var others: some View {
        VStack(spacing: 4) {
            Button(L("Open Workspace…")) { send(#selector(AppDelegate.openWorkspace(_:))) }
                .buttonStyle(.link)
                .accessibilityIdentifier("welcome.open")
            if WorkspaceStore.exampleURL != nil {
                Button(L("Open Example Workspace")) { send(#selector(AppDelegate.openExampleWorkspace(_:))) }
                    .buttonStyle(.link)
                    .accessibilityIdentifier("welcome.example")
                Text(L("The example is made-up data that comes with Leyline."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func send(_ action: Selector) { NSApp.sendAction(action, to: nil, from: nil) }

    private func open(_ url: URL) {
        Task { await (NSApp.delegate as? AppDelegate)?.open(url, offerGit: true) }
    }
}

/// Shown when workspaces are open and no tab is, such as after Command-W on
/// the last one (issue #91).
struct NothingOpenView: View {
    var body: some View {
        ContentUnavailableView {
            Label(L("Nothing is open"), systemImage: "sidebar.left")
        } description: {
            Text(L("Choose a resource, space or note in the sidebar, or press ⌘K to search."))
        } actions: {
            Button(L("Open Quickly…")) { OpenQuickly.shared.toggle() }
                .accessibilityIdentifier("workspace.openQuickly")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace.nothingOpen")
    }
}

/// Shown for a workspace that has no spaces.
struct NoSpacesView: View {
    let name: String
    let problems: ProblemCounts
    /// Whether spaces can be added here; a new workspace can.
    var canAdd = false

    var body: some View {
        ContentUnavailableView {
            Label(Lf("%@ has no spaces", name), systemImage: "square.3.layers.3d")
        } description: {
            Text(problems.errors + problems.warnings > 0
                ? Lf("The check found %@. The check report lists them.", Format.counts(problems))
                : canAdd
                ? L("A space is a separate area, such as a lab, a site or an organisation. Add one to hold its resources, notes and procedures.")
                : L("A space is a folder in spaces/ with a space.yml file."))
        } actions: {
            if canAdd {
                // To the window's controller itself: the window need not be key.
                Button(LO("New Space…")) {
                    NSApp.sendAction(#selector(MainWindowController.newSpace(_:)), to: (NSApp.delegate as? AppDelegate)?.main, from: nil)
                }
                    .accessibilityIdentifier("workspace.newSpace")
            }
        }
        // A container of its own, so the button keeps its identifier.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace.noSpaces")
    }
}
