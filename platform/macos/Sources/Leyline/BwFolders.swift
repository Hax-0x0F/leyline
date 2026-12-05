import Foundation
import LeylineFFI
import LeylineKit
import SwiftUI

// The `bw` folders that no mapped Vaultwarden account uses, in Settings ›
// Vaults (ADR 0004: such a folder "stays until the person removes it").
// The core lists them and removes them (core/docs/local-state.md, *Vault
// mappings*); the shell only shows its answer and asks before removing.

/// What a person asked to remove, waiting for their confirmation.
enum BwFolderRemoval: Identifiable, Equatable {
    case one(BwFolderRow)
    case all([BwFolderRow])

    var id: String {
        switch self {
        case let .one(row): row.name
        case .all: "all"
        }
    }

    var rows: [BwFolderRow] {
        switch self {
        case let .one(row): [row]
        case let .all(rows): rows
        }
    }
}

/// What the Settings window says about the old `bw` folders. Kept apart
/// from the views so the tests can read it.
@MainActor
enum BwFolderText {
    static func size(_ bytes: UInt64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(clamping: bytes))
    }

    /// The short line in the Vaults pane: how many, and their size.
    static func summary(_ rows: [BwFolderRow]) -> String {
        LTf("%lld old bw folders, %@, are not used by any vault set up here.", rows.count,
            size(BwFolderRules.totalBytes(rows)))
    }

    static func name(_ row: BwFolderRow) -> String {
        BwFolderRules.shortName(row).map { LTf("Account folder %@", $0) } ?? LT("Earlier shared folder")
    }

    /// The second line of a row: why it cannot be removed, or its size and
    /// last change.
    static func detail(_ row: BwFolderRow) -> String {
        if let problem = row.problem { return Self.problem(problem) }
        guard let seconds = row.modified else { return size(row.bytes) }
        let date = Date(timeIntervalSince1970: TimeInterval(seconds))
        let style = Date.FormatStyle(date: .abbreviated, time: .shortened).locale(L10n.locale)
        return LTf("%@, changed %@", size(row.bytes), date.formatted(style))
    }

    static func problem(_ problem: BwFolderProblem) -> String {
        switch problem {
        case .link: LT("Leyline does not remove this folder, because it holds a link.")
        case .notPlain: LT("Leyline does not remove this folder, because it holds something other than folders and files.")
        case .otherOwner: LT("Leyline does not remove this folder, because another user of this Mac owns part of it.")
        case .tooDeep: LT("Leyline does not remove this folder, because it has too many levels.")
        case .unreadable: LT("Leyline does not remove this folder, because part of it cannot be read.")
        }
    }

    static func title(_ removal: BwFolderRemoval) -> String {
        switch removal {
        case let .one(row): LTf("Remove %@?", name(row))
        case let .all(rows): LTf("Remove %lld old bw folders?", rows.count)
        }
    }

    static func message() -> String {
        LT("Each folder can hold the bw login and an encrypted copy of a vault. This cannot be undone. If you set up that account again, you type its password to log in again.")
    }

    static func failure(_ failure: BwRemoveFailure) -> String {
        switch failure {
        case .unsure: LT("Leyline cannot read its settings for every workspace on this computer, so it removed nothing. Check that the keychain is unlocked.")
        case .inUse: LT("A vault set up here uses it now.")
        case .unlocked: LT("Its vault is unlocked now.")
        case .missing: LT("It is no longer there.")
        case let .refused(problem): Self.problem(problem)
        case .notABwFolder, .rootNotPlain: LT("It is not a bw folder that Leyline can remove.")
        case .failed: LT("Part of it could not be removed. What was removed stays removed.")
        }
    }

    /// What a removal did, or `nil` when it removed everything asked.
    static func removal(_ removal: BwRemoval) -> String? {
        guard let first = removal.failed.first else { return nil }
        return LTf("%lld folders were not removed.", removal.failed.count) + " " + failure(first.failure)
    }
}

/// The sheet that lists the old `bw` folders, with Remove for each and
/// Remove All. Each removal asks first (HIG, *Alerts*: a Cancel button for
/// a destructive action, and no default button, so people read it).
struct BwFoldersView: View {
    @Bindable var model: SettingsModel

    var body: some View {
        let rows = model.bwFolderRows
        let removable = BwFolderRules.removable(rows)
        VStack(alignment: .leading, spacing: 12) {
            Text(LT("Old bw Folders"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(LT("No vault set up in an open or recent workspace uses these folders. Leyline never removes them by itself."))
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if rows.isEmpty {
                Text(LT("No old bw folders are left.")).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .accessibilityIdentifier("settings.bw.folders.empty")
            } else {
                List(rows, id: \.name) { row in BwFolderRowView(row: row, model: model) }
                    .frame(minHeight: 160)
                    .accessibilityIdentifier("settings.bw.folders.list")
            }
            if let notice = model.bwFolderNotice {
                Label(notice, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.bw.folders.notice")
            }
            HStack {
                Button(LT("Remove All…")) { model.bwFolderRemoving = .all(removable) }
                    .disabled(removable.isEmpty)
                    .accessibilityIdentifier("settings.bw.folders.remove-all")
                Spacer()
                Button(LT("Done")) { model.bwFoldersShown = false }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("settings.bw.folders.done")
            }
        }
        .padding(20)
        .frame(minWidth: 480, idealWidth: 540, minHeight: 320, idealHeight: 380)
        .confirmationDialog(model.bwFolderRemoving.map(BwFolderText.title) ?? "", isPresented: removingShown,
                            titleVisibility: .visible, presenting: model.bwFolderRemoving) { removal in
            Button(LT("Remove"), role: .destructive) { Task { await model.removeBwFolders(removal.rows) } }
                .accessibilityIdentifier("settings.bw.folders.confirm")
            Button(LT("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(BwFolderText.message())
        }
    }

    private var removingShown: Binding<Bool> {
        Binding(get: { model.bwFolderRemoving != nil }, set: { if !$0 { model.bwFolderRemoving = nil } })
    }
}

/// One old `bw` folder: its name, its size and last change or why it
/// stays, and Remove when the core would remove it.
struct BwFolderRowView: View {
    let row: BwFolderRow
    let model: SettingsModel

    var body: some View {
        let name = BwFolderText.name(row)
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).fontWeight(.medium)
                Text(BwFolderText.detail(row)).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if row.problem == nil {
                Button(LT("Remove…")) { model.bwFolderRemoving = .one(row) }
                    .accessibilityLabel(SettingsLabels.remove(name))
                    .accessibilityIdentifier("settings.bw.folder.\(row.name).remove")
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
        .accessibilityIdentifier("settings.bw.folder.\(row.name)")
    }
}
