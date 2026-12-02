import SwiftUI

// Two sheets that show the style only. Nothing behind them grants, approves
// or runs anything.

// MARK: - Ask Claude for help

struct AskClaudeSheet: View {
    let resource: Resource
    let terminalTitle: String?
    let webTabs: [String]
    let done: (Bool) -> Void

    @State private var shareViews = true
    @State private var shareData = true
    @State private var shareReads = true
    @State private var diagnosis = true
    @State private var terminalChoice = 0  // 0: do not share, 1: checked and share
    @State private var work = "new"

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(Lf("Ask Claude for Help with %@", resource.name)).font(.title2.weight(.semibold))
                Text(Lf("Claude gets only what you choose, until %@ at the latest.", clockTime(minutesAgo: -480)))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 4)

            Form {
                Section(L("Claude Gets")) {
                    Toggle(isOn: $shareViews) {
                        Text(L("Open web tabs"))
                        Text(webTabs.isEmpty ? L("None is open now.") : webTabs.joined(separator: ", "))
                    }
                    Toggle(L("Saved data and notes"), isOn: $shareData)
                    Toggle(L("Reviewed reads"), isOn: $shareReads)
                    Toggle(isOn: $diagnosis) {
                        Text(L("SSH diagnosis"))
                        Label(L("Can run any command. Leyline cannot tell whether a command only reads."), systemImage: "exclamationmark.triangle.fill")
                            .symbolRenderingMode(.multicolor)
                            .accessibilityLabel(Lf("Warning: %@", L("Can run any command. Leyline cannot tell whether a command only reads.")))
                    }
                    .help(L("Over Claude's own connection, never your terminal. Every command is shown live and can be stopped."))
                }

                Section {
                    if let terminalTitle {
                        Text(Lf("Is anything confidential visible in “%@”, such as passwords, tokens or private data?", terminalTitle))
                            .fixedSize(horizontal: false, vertical: true)
                        Picker(L("Terminal"), selection: $terminalChoice) {
                            Text(L("Don't share it")).tag(0)
                            Text(L("Nothing confidential is visible. Share it.")).tag(1)
                        }
                        .pickerStyle(.radioGroup)
                        .labelsHidden()
                        Text(L("Your check: Leyline cannot find secrets on screen. It asks again after a reconnect."))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(L("No terminal is open for this resource."))
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text(L("Your Terminal"))
                }

                Section(L("Work")) {
                    Picker(L("Add to"), selection: $work) {
                        Text(L("New work")).tag("new")
                        ForEach(ClaudeMock.works) { Text(L($0.titleKey)).tag($0.id) }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            Divider()
            HStack {
                Spacer()
                Button(L("Cancel"), role: .cancel) { done(false) }
                    .keyboardShortcut(.cancelAction)
                Button(L("Ask Claude")) { done(true) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!(shareViews || shareData || shareReads || diagnosis || terminalChoice == 1))
            }
            .padding(16)
        }
        .frame(width: 560)
        .frame(minHeight: 520, idealHeight: 640)
    }
}

// MARK: - Plan approval

private struct PlanStep: Identifiable {
    let id: Int
    let kindKey: String
    let command: String
    let expectKey: String?
    var destructive = false
    var effectKey: String? = nil
}

struct PlanApprovalSheet: View {
    let done: (Bool) -> Void
    @State private var recordEvent = true
    @State private var summary = L("The WireGuard peer to Org B was restarted")
    @State private var reason = L("No handshake for 3 hours, while the endpoint answered.")

    private let steps: [PlanStep] = [
        PlanStep(id: 1, kindKey: "Check", command: "/interface wireguard peers print detail where comment=\"org-b\"", expectKey: "Expected: one peer, enabled, no handshake for over 2 minutes."),
        PlanStep(id: 2, kindKey: "Change", command: "/interface wireguard peers disable [find comment=\"org-b\"]", expectKey: nil, destructive: true, effectKey: "Interrupts the tunnel to Org B until step 3 runs."),
        PlanStep(id: 3, kindKey: "Change", command: "/interface wireguard peers enable [find comment=\"org-b\"]", expectKey: nil),
        PlanStep(id: 4, kindKey: "Check", command: "/interface wireguard peers print where comment=\"org-b\"", expectKey: "Expected: a handshake within 2 minutes."),
    ]

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Approve Plan")).font(.title2.weight(.semibold))
                Text(L("Restart the WireGuard peer on router01")).font(.headline)
                Text(Lf("From Claude · %@ · one use, expires at %@", L("Org A · WireGuard tunnel on router01"), clockTime(minutesAgo: -5)))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 4)

            Form {
                Section(L("Target")) {
                    LabeledContent(L("Resource"), value: "router01 · Org A › Rack")
                    LabeledContent(L("Address"), value: Lf("%@, port %@", "192.0.2.1", "22"))
                    LabeledContent(L("Route")) {
                        Text(L("Lab WireGuard (external route)"))
                    }
                    LabeledContent(L("Peer")) {
                        Label(L("Expected peer confirmed · handshake 38 s ago"), systemImage: "checkmark.shield")
                    }
                    Label {
                        Text(L("192.0.2.0/24 also exists on “Home lab”. The system uses Lab WireGuard."))
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    .accessibilityLabel(Lf("Warning: %@", L("192.0.2.0/24 also exists on “Home lab”. The system uses Lab WireGuard.")))
                    LabeledContent(L("Identity")) {
                        Text(Lf("SSH host key %@, confirmed on %@", "SHA256:AAAA…AAAA", "2026-11-20")).textSelection(.enabled)
                    }
                    LabeledContent(L("Account")) {
                        Text(Lf("%@ (shared) · key from ssh-agent", "backup"))
                    }
                    LabeledContent(L("Emergency access"), value: L("No"))
                    LabeledContent(L("sudo"), value: L("Not used"))
                }

                Section {
                    ForEach(steps) { step in
                        stepRow(step)
                    }
                    LabeledContent(L("Rollback")) {
                        Text(verbatim: "/interface wireguard peers enable [find comment=\"org-b\"]")
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                    }
                } header: {
                    Text(L("Typed Steps"))
                } footer: {
                    Text(L("Run over Leyline's own connection. A step that fails stops the plan."))
                        .fixedSize(horizontal: false, vertical: true)
                }

                Section {
                    Toggle(L("Record a history event"), isOn: $recordEvent)
                    if recordEvent {
                        TextField(L("Summary"), text: $summary)
                        TextField(L("Reason"), text: $reason, axis: .vertical).lineLimit(1...3)
                        LabeledContent(L("Type"), value: L("change"))
                        LabeledContent(L("Source"), value: L("plan"))
                        LabeledContent(L("Result"), value: L("added by Leyline after the plan"))
                    }
                } header: {
                    Text(L("Draft History Event"))
                } footer: {
                    Text(L("Saved with the result after the plan."))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            Divider()
            HStack(alignment: .center) {
                Text(L("Only these exact steps can run."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .help(L("Leyline enforces these exact steps. It cannot know every effect of a command on the device."))
                Spacer(minLength: 12)
                Button(L("Cancel"), role: .cancel) { done(false) }
                    .keyboardShortcut(.cancelAction)
                // Approving is never the default button, so Return alone cannot approve.
                Button(L("Approve")) { done(true) }
            }
            .padding(16)
        }
        .frame(width: 660)
        .frame(minHeight: 560, idealHeight: 720)
    }

    private func stepRow(_ step: PlanStep) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(Lf("Step %d", step.id)).fontWeight(.semibold)
                Text(L(step.kindKey))
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
                if step.destructive {
                    Label(L("Destructive"), systemImage: "exclamationmark.octagon.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.red)
                }
            }
            Text(verbatim: step.command)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 5))
            if let e = step.expectKey {
                Text(L(e)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if step.destructive {
                if let effect = step.effectKey {
                    Text(L(effect)).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                Label(L("You confirm it again just before it runs."), systemImage: "hand.raised")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
