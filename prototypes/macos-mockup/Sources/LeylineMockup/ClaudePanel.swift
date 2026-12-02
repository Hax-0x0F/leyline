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

struct ClaudeWork: Identifiable {
    let id: String
    let titleKey: String
    let stateKey: String
    let stateSymbol: String
    let scope: String
    let messages: [ClaudeMessage]
}

enum ClaudeMock {
    static let works: [ClaudeWork] = [
        ClaudeWork(
            id: "org-a", titleKey: "Org A · WireGuard tunnel on router01",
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
        ClaudeWork(
            id: "org-b", titleKey: "Org B · Backup failed on files01",
            stateKey: "Waiting for you · access request", stateSymbol: "hand.raised",
            scope: "files01 · reads",
            messages: [
                .user("Last night's backup on files01 failed. What happened?"),
                .claude("At 01:00 the share on nas01 was not reachable. nas01 is not in my grant."),
                .request(text: "May I read nas01 too?", resource: "nas01"),
            ]
        ),
        ClaudeWork(
            id: "org-a-disk", titleKey: "Org A · Disk space on server01",
            stateKey: "Finished", stateSymbol: "checkmark.circle",
            scope: "server01 · reads (ended)",
            messages: [
                .user("Why is the disk on server01 so full?"),
                .claude("/var/log/app takes 21 GiB because log rotation stopped after an update. A task draft waits for your approval."),
            ]
        ),
    ]
}

@MainActor @Observable
final class ClaudeModel {
    var workID = ClaudeMock.works[0].id
    var draft = ""
    var extra: [String: [ClaudeMessage]] = [:]
    var stopped: Set<String> = []

    var work: ClaudeWork { ClaudeMock.works.first { $0.id == workID } ?? ClaudeMock.works[0] }
    var messages: [ClaudeMessage] { work.messages + (extra[workID] ?? []) }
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

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(Array(model.messages.enumerated()), id: \.offset) { i, m in
                            MessageView(message: m).id(i)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
                .onChange(of: model.messages.count) {
                    withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(model.messages.count - 1, anchor: .bottom) }
                }
            }
            input
        }
    }

    private var header: some View {
        let stopped = model.stopped.contains(model.workID)
        return VStack(alignment: .leading, spacing: 8) {
            Picker(L("Work"), selection: $model.workID) {
                ForEach(ClaudeMock.works) { w in
                    Text(L(w.titleKey)).tag(w.id)
                }
                Divider()
                Text(L("New Work…")).tag("new").disabled(true)
            }
            .labelsHidden()
            .accessibilityLabel(L("Work"))
            HStack(spacing: 6) {
                Label(stopped ? L("Stopped") : L(model.work.stateKey), systemImage: stopped ? "stop.circle" : model.work.stateSymbol)
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.quaternary.opacity(0.6), in: Capsule())
                    .help("\(L("Scope:")) \(L(model.work.scope)) · \(Lf("ends at %@", clockTime(minutesAgo: -428)))")
                Spacer(minLength: 4)
                if !stopped && model.work.stateKey != "Finished" {
                    Button {
                        model.stopped.insert(model.workID)
                    } label: {
                        Image(systemName: "stop.fill")
                    }
                    .buttonStyle(.borderless)
                    .help(L("Stop this work. A command already running on a host may still finish."))
                    .accessibilityLabel(L("Stop"))
                }
            }
            Text(verbatim: "\(L(model.work.scope)) · \(Lf("ends at %@", clockTime(minutesAgo: -428)))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityLabel("\(L("Scope:")) \(L(model.work.scope)), \(Lf("ends at %@", clockTime(minutesAgo: -428)))")
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private var input: some View {
        HStack(alignment: .bottom, spacing: 6) {
            TextField(L("Message Claude"), text: $model.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...5)
                .onSubmit(send)
            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill").font(.title2)
            }
            .buttonStyle(.borderless)
            .disabled(model.draft.trimmingCharacters(in: .whitespaces).isEmpty)
            .accessibilityLabel(L("Send"))
            .help(L("Send"))
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 16))
        .padding(10)
    }

    private func send() {
        let text = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        model.extra[model.workID, default: []] += [.user(text), .claude(L("This is a mock-up, so no Claude session answers. Nothing was sent."))]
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
            HStack {
                Spacer(minLength: 30)
                Text(L(text))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(L("You")): \(L(text))")

        case let .claude(text):
            Text(L(text))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("\(L("Claude")): \(L(text))")

        case let .diagnosis(resource, command, lines):
            card {
                Label(Lf("Ran on %@", resource), systemImage: "stethoscope")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .help(Lf("SSH diagnosis on %@, over Claude's own connection", resource))
                code(command)
                Text(Lf("%d lines of output", lines)).font(.caption).foregroundStyle(.secondary)
            }

        case let .suggestion(command, reason, resourceID):
            card {
                code(command)
                HStack(alignment: .firstTextBaseline) {
                    Text(L(reason)).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    Button(L("Insert")) { showInsert = true }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .help(L("Insert this command in a terminal without pressing Return"))
                        .accessibilityLabel(Lf("Insert %@", command))
                        .popover(isPresented: $showInsert, arrowEdge: .bottom) {
                            InsertConfirmView(command: command, preferredResourceID: resourceID) { showInsert = false }
                        }
                }
            }

        case let .plan(title, steps):
            card {
                Label(L(title), systemImage: "checklist").fontWeight(.medium)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text(Lf("%d steps · 1 destructive", steps)).font(.callout).foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    Button(L("Review Plan…")) { AppState.shared.main?.reviewPlan(nil) }
                        .controlSize(.small)
                }
            }

        case let .request(text, resource):
            card {
                Label(L(text), systemImage: "hand.raised")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text(L("Reads only")).font(.callout).foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    Button(granted ? Lf("%@ added", resource) : Lf("Add %@", resource)) { granted = true }
                        .controlSize(.small)
                        .disabled(granted)
                }
            }
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) { content() }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    }

    private func code(_ command: String) -> some View {
        Text(verbatim: command)
            .font(.system(.callout, design: .monospaced))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(Lf("Command: %@", command))
    }
}
