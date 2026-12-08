import AppKit
import LeylineFFI
import SwiftUI

/// The Git pane of Settings: the git program, chosen once, with its path
/// and version, and the `ssh` program for remotes (ADR 0025, sections 1
/// and 3). Local preferences, never workspace data.
struct GitSettingsPane: View {
    @Bindable var model = GitProgramModel.shared

    var body: some View {
        Form {
            Section {
                LabeledContent(LG("Git program")) {
                    HStack {
                        Text(model.path.map(D) ?? LG("Not chosen"))
                            .foregroundStyle(model.path == nil ? .secondary : .primary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("settings.git.path")
                        Spacer()
                        Button(LG("Choose…")) {
                            Task { if let path = await chooseFile(message: LG("Choose the git program.")) { await model.choose(path) } }
                        }
                        .accessibilityLabel(LG("Choose the git program"))
                        .accessibilityIdentifier("settings.git.choose")
                    }
                }
                let offered = GitPlace.suggestions.filter { $0 != model.path }
                if !offered.isEmpty {
                    LabeledContent(LG("Found on this Mac")) {
                        VStack(alignment: .leading) {
                            ForEach(offered, id: \.self) { path in
                                Button(LGf("Use %@", path)) { Task { await model.choose(path) } }
                                    .accessibilityIdentifier("settings.git.use.\(path)")
                            }
                        }
                    }
                }
                status
            } header: {
                Text(LG("Git"))
            } footer: {
                Text(LG("Leyline commits, pulls and pushes git workspaces with this program, with every way for a repository to start other programs turned off. It runs git --version before each operation, so an update of git needs no new choice."))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                LabeledContent(LG("ssh program")) {
                    HStack {
                        Text(D(model.ssh)).textSelection(.enabled).accessibilityIdentifier("settings.git.ssh")
                        Spacer()
                        Button(LG("Choose…")) {
                            Task { if let path = await chooseFile(message: LG("Choose the ssh program.")) { await model.chooseSSH(path) } }
                        }
                        .accessibilityLabel(LG("Choose the ssh program"))
                        if model.ssh != GitPlace.defaultSSH {
                            Button(LG("Use the System’s")) { Task { await model.chooseSSH(nil) } }
                        }
                    }
                }
            } header: {
                Text(LG("SSH remotes"))
            } footer: {
                Text(LG("Each remote gets only the key bound to it in the workspace’s git window. Host keys are kept in Leyline’s own list for git on this computer, never in your ~/.ssh/known_hosts. Your ~/.ssh/config still applies."))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 560, idealWidth: 620, maxWidth: .infinity, minHeight: 360, idealHeight: 480, maxHeight: .infinity)
        .task { await model.check() }
        .accessibilityIdentifier("settings.git")
    }

    @ViewBuilder
    private var status: some View {
        if model.checking {
            ProgressView().controlSize(.small)
        } else if let problem = model.problem {
            Label(problem, systemImage: "xmark.octagon")
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings.git.status")
        } else if let info = model.info {
            VStack(alignment: .leading, spacing: 6) {
                Text(D(info.text)).accessibilityIdentifier("settings.git.status")
                if info.lacksSecurityFix { GitSecurityWarning(info: info) }
            }
        } else if model.path == nil {
            Text(LG("Choose git to commit, pull and push git workspaces. Everything else works without it."))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The warning about a git without the fix for GHSA-vp2w-7xxj-jvxr, as
/// text, with how to install a fixed git.
struct GitSecurityWarning: View {
    let info: GitProgramInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(GitText.securityWarning(info), systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(GitText.securityFixText).font(.callout)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("git.securityWarning")
    }
}
