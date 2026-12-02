import AppKit
import SwiftUI

// A fake conversation. No Claude Code session runs, and nothing is sent.

enum ClaudeMessage {
    case user(String)
    case claude(String)
    case diagnosis(resource: String, command: String, lines: Int)
    case suggestion(command: String, reason: String, resourceID: String)
    case plan(title: String, steps: Int)
    case request(text: String, resource: String)
}

struct ClaudeThread: Identifiable {
    let id: String
    let spaceID: String
    let titleKey: String
    let stateKey: String
    let stateSymbol: String
    let scope: String
    let messages: [ClaudeMessage]
}

enum ClaudeMock {
    static let threads: [ClaudeThread] = [
        ClaudeThread(
            id: "org-a", spaceID: "11111111-1111-4111-8111-111111111102", titleKey: "Org A · WireGuard tunnel on router01",
            stateKey: "Working · SSH diagnosis", stateSymbol: "stethoscope",
            scope: "router01 · reads, SSH diagnosis",
            messages: [
                .user("The tunnel to the branch is down again. Can you find out why?"),
                .claude("I'll check the peer on router01 over my own connection."),
                .diagnosis(resource: "router01", command: "/interface wireguard peers print detail where interface=wg-lab", lines: 9),
                .claude("The last handshake was 3 hours ago, but the endpoint answers. Restarting the peer usually fixes this."),
                .suggestion(command: "/interface wireguard peers print where comment=\"org-b\"", reason: "Check it yourself first.", resourceID: "11111111-1111-4111-8111-111111111107"),
                .plan(title: "Restart the WireGuard peer on router01", steps: 4),
            ]
        ),
        ClaudeThread(
            id: "org-b", spaceID: "11111111-1111-4111-8111-111111111130", titleKey: "Org B · Backup failed on files01",
            stateKey: "Waiting for you · access request", stateSymbol: "hand.raised",
            scope: "files01 · reads",
            messages: [
                .user("Last night's backup on files01 failed. What happened?"),
                .claude("At 01:00 the share on nas01 was not reachable. nas01 is not in my grant."),
                .request(text: "May I read nas01 too?", resource: "nas01"),
            ]
        ),
        ClaudeThread(
            id: "org-a-disk", spaceID: "11111111-1111-4111-8111-111111111102", titleKey: "Org A · Disk space on server01",
            stateKey: "Finished", stateSymbol: "checkmark.circle",
            scope: "server01 · reads (ended)",
            messages: [
                .user("Why is the disk on server01 so full?"),
                .claude("/var/log/app takes 21 GiB because log rotation stopped after an update. A draft for your tracker waits for your approval."),
            ]
        ),
    ]
}

@MainActor @Observable
final class ClaudeModel {
    var threadID = ClaudeMock.threads[0].id
    var draft = ""
    var extra: [String: [ClaudeMessage]] = [:]
    var stopped: Set<String> = []

    var thread: ClaudeThread { ClaudeMock.threads.first { $0.id == threadID } ?? ClaudeMock.threads[0] }
    var messages: [ClaudeMessage] { thread.messages + (extra[threadID] ?? []) }
}

@MainActor
final class ClaudePanelViewController: NSViewController {
    let model = ClaudeModel()

    override func loadView() {
        let host = NSHostingView(rootView: ClaudePanelView(model: model))
        host.sizingOptions = []
        view = host
    }
}

struct ClaudePanelView: View {
    @Bindable var model: ClaudeModel

    private var stopped: Bool { model.stopped.contains(model.threadID) }
    private var scopeText: String { "\(L("Scope:")) \(L(model.thread.scope)) · \(Lf("ends at %@", clockTime(minutesAgo: -428)))" }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(Array(model.messages.enumerated()), id: \.offset) { i, m in
                            MessageView(message: m).id(i)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
                .onChange(of: model.messages.count) {
                    withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(model.messages.count - 1, anchor: .bottom) }
                }
            }
            input
        }
    }

    /// The work, as a small menu, and its state underneath.
    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Menu {
                    Picker(L("Thread"), selection: $model.threadID) {
                        ForEach(ClaudeMock.threads) { t in
                            Text(L(t.titleKey)).tag(t.id)
                        }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Button(L("New Thread…")) {}.disabled(true)
                } label: {
                    Text(L(model.thread.titleKey)).lineLimit(1).truncationMode(.tail)
                }
                .menuStyle(.borderlessButton)
                .font(.callout.weight(.semibold))
                .help(L(model.thread.titleKey))
                .accessibilityLabel(Lf("Thread: %@", L(model.thread.titleKey)))
                Spacer(minLength: 4)
                if !stopped && model.thread.stateKey != "Finished" {
                    Button {
                        model.stopped.insert(model.threadID)
                    } label: {
                        Image(systemName: "stop.fill")
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .help(L("Stop Claude in this thread. A command already running on a host may still finish."))
                    .accessibilityLabel(L("Stop"))
                }
            }
            Label(stopped ? L("Stopped") : L(model.thread.stateKey), systemImage: stopped ? "stop.circle" : model.thread.stateSymbol)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(scopeText)
                .accessibilityLabel("\(stopped ? L("Stopped") : L(model.thread.stateKey)). \(scopeText)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var input: some View {
        HStack(spacing: 6) {
            TextField(L("Message Claude"), text: $model.draft, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...5)
                .onSubmit(send)
            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill").font(.title3)
            }
            .buttonStyle(.borderless)
            .disabled(model.draft.trimmingCharacters(in: .whitespaces).isEmpty)
            .accessibilityLabel(L("Send"))
            .help(L("Send"))
        }
        .padding(12)
    }

    private func send() {
        let text = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        model.extra[model.threadID, default: []] += [.user(text), .claude(L("This is a mock-up, so no Claude session answers. Nothing was sent."))]
        model.draft = ""
    }
}

private struct MessageView: View {
    let message: ClaudeMessage
    @State private var showInsert = false
    @State private var granted = false

    var body: some View {
        switch message {
        case let .user(text):
            Text(L(text))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 36)
                .accessibilityLabel("\(L("You")): \(L(text))")

        case let .claude(text):
            Text(L(text))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("\(L("Claude")): \(L(text))")

        case let .diagnosis(resource, command, lines):
            VStack(alignment: .leading, spacing: 4) {
                Label(Lf("Ran on %@", resource), systemImage: "stethoscope")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                code(command)
            }
            .help("\(Lf("SSH diagnosis on %@, over Claude's own connection", resource)) · \(Lf("%d lines of output", lines))")

        case let .suggestion(command, reason, resourceID):
            VStack(alignment: .leading, spacing: 6) {
                code(command)
                HStack(alignment: .firstTextBaseline) {
                    Text(L(reason)).font(.callout).foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    Button(L("Insert")) { showInsert = true }
                        .controlSize(.small)
                        .help(L("Insert this command in a terminal without pressing Return"))
                        .accessibilityLabel(Lf("Insert %@", command))
                        .popover(isPresented: $showInsert, arrowEdge: .bottom) {
                            InsertConfirmView(command: command, preferredResourceID: resourceID) { showInsert = false }
                        }
                }
            }

        case let .plan(title, steps):
            HStack(alignment: .firstTextBaseline) {
                Label(L(title), systemImage: "checklist")
                    .fixedSize(horizontal: false, vertical: true)
                    .help(Lf("%d steps · 1 destructive", steps))
                Spacer(minLength: 6)
                Button(L("Review Plan…")) { AppState.shared.main?.reviewPlan(nil) }
                    .controlSize(.small)
            }

        case let .request(text, resource):
            HStack(alignment: .firstTextBaseline) {
                Label(L(text), systemImage: "hand.raised")
                    .fixedSize(horizontal: false, vertical: true)
                    .help(L("Reads only"))
                Spacer(minLength: 6)
                Button(granted ? Lf("%@ added", resource) : Lf("Add %@", resource)) { granted = true }
                    .controlSize(.small)
                    .disabled(granted)
            }
        }
    }

    private func code(_ command: String) -> some View {
        Text(verbatim: command)
            .font(.system(.callout, design: .monospaced))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(Lf("Command: %@", command))
    }
}
