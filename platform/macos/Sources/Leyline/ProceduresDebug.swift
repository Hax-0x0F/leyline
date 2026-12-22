import AppKit
import LeylineFFI
import LeylineKit

/// The Debug bridge's actions for procedures (issue #98,
/// scripts/ui-procedures.sh). Release builds contain none of it. The log
/// names fields and paths, never field values.
@MainActor
enum ProceduresDebug {
    #if DEBUG
    static func handle(_ action: String, _ info: [String: String], request id: String, main: MainWindowController) -> Bool {
        func log(_ message: String) { DebugBridge.log(message, request: id) }
        let value = info["value"] ?? ""
        switch action {
        case "procedure-new":
            main.newProcedure(nil)
            log("procedure new asked")
        case "procedure-new-for":
            // What New Procedure for “…”… on a resource's page does.
            guard let workspace = main.currentWorkspace, workspace.resourceNode(value) != nil else {
                log("error no resource \(value.debugDescription)"); return true
            }
            Task { await main.createProcedure(space: nil, resourceFile: value, in: workspace) }
            log("procedure new for asked file=\(value.debugDescription)")
        case "procedure-details":
            guard main.selectedDocument?.canEditDetails == true else { log("error the selected tab is not a procedure that can be edited"); return true }
            main.editProcedureDetails(nil)
            log("procedure details asked")
        case "procedure-move", "procedure-delete":
            guard let document = main.selectedDocument, document.isProcedure else { log("error the selected tab is not a procedure"); return true }
            if action == "procedure-move" { document.moveNote(nil) } else { document.moveToTrash(nil) }
            log("\(action) asked path=\(document.path.debugDescription)")
        case "procedure-state":
            guard let document = main.selectedDocument else { log("error the selected tab is not a document"); return true }
            log("procedure state \(document.debugState) procedure=\(document.isProcedure) details=\(document.canEditDetails) title=\(main.selected?.title.debugDescription ?? "-")")
        case "procedure-form":
            guard let model = ProcedureSheet.current?.model else { log("error no procedure sheet is open"); return true }
            log("procedure form path=\(model.path.debugDescription) space=\(model.space.debugDescription) effect=\(model.effect.map { "\($0)" } ?? "none") platforms=\(model.platforms.sorted()) resources=\(model.resources.sorted()) can-save=\(model.canSave) problems=\(model.problems.map(\.code))")
        case "procedure-set":
            guard let model = ProcedureSheet.current?.model else { log("error no procedure sheet is open"); return true }
            let field = info["field"] ?? ""
            switch field {
            case "title": model.title = value
            case "owner": model.owner = value
            case "effect":
                guard let effect = [Effect.read, .change, .destructive].first(where: { "\($0)" == value }) else { log("error no effect \(value)"); return true }
                model.effect = effect
            case "space":
                guard let space = model.spaces.first(where: { ($0.folder ?? "") == value }) else { log("error no space \(value)"); return true }
                model.space = space.folder
            case "platform", "resource":
                let key: ReferenceWritableKeyPath<ProcedureFormModel, Set<String>> = field == "platform" ? \.platforms : \.resources
                if model[keyPath: key].contains(value) { model[keyPath: key].remove(value) } else { model[keyPath: key].insert(value) }
            default:
                log("error no field \(field)"); return true
            }
            log("procedure set \(field)")
        case "procedure-save", "procedure-cancel":
            guard let sheet = ProcedureSheet.current else { log("error no procedure sheet is open"); return true }
            if action == "procedure-save" { Task { await sheet.save() } } else { sheet.close() }
            log("\(action) asked")
        default:
            return false
        }
        return true
    }
    #else
    static func handle(_ action: String, _ info: [String: String], request id: String, main: MainWindowController) -> Bool { false }
    #endif
}
