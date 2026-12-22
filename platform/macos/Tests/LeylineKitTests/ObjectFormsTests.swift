import Foundation
import LeylineFFI
import Testing
@testable import LeylineKit

// Forms for spaces and resources (ADR 0023): typed text into form values,
// the pointers that place a problem at its field, and putting a person's
// changes onto a form read again after a conflict.

private func resource(address: String? = "192.0.2.1", access: [AccessForm] = []) -> ResourceForm {
    ResourceForm(
        name: "router01", resourceType: .device, category: "router", platform: "routeros", version: nil, model: nil,
        serial: nil, status: .active, location: nil, parent: nil, address: address, tags: ["core"], access: access, links: []
    )
}

private func entry(_ id: String?, _ proto: AccessProtocol = .ssh, label: String? = nil, port: UInt16? = nil) -> AccessForm {
    AccessForm(id: id, label: label, protocol: proto, host: nil, port: port, url: nil, login: nil, route: nil, connector: nil, emergency: false)
}

/// A copy of the example workspace in a folder of its own.
private func exampleCopy() throws -> (OpenWorkspace, URL) {
    let here = URL(fileURLWithPath: #filePath)
    let example = here.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("fixtures/example-workspace")
    let target = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-objects-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.copyItem(at: example, to: target)
    return (try openWorkspace(path: target.path, limits: defaultLimits()), target)
}

@Suite struct FormTextTests {
    @Test func blankTextLeavesAFieldOut() {
        #expect(FormText.optional("  ") == nil)
        #expect(FormText.optional(" 192.0.2.1 ") == "192.0.2.1")
    }

    @Test func tagsAreSeparatedByCommas() {
        #expect(FormText.tags("core, edge,, lab ") == ["core", "edge", "lab"])
        #expect(FormText.tagsText(["core", "edge"]) == "core, edge")
        #expect(FormText.tags("") == [])
    }

    @Test func aPortIsANumberFrom1To65535() {
        #expect(FormText.port("") == .empty)
        #expect(FormText.port(" 22 ") == .value(22))
        #expect(FormText.port("0") == .invalid)
        #expect(FormText.port("65536") == .invalid)
        #expect(FormText.port("22a") == .invalid)
        #expect(FormText.port("２２") == .invalid)
        #expect(FormText.portText(nil) == "")
    }
}

@Suite struct FieldPointerTests {
    @Test func aProblemBelongsToTheFieldItFallsIn() {
        let fields = ["/name", "/address", "/access/0", "/access/0/url", "/access/0/login", "/access/1/url"]
        #expect(FieldPointer.owner(of: "/access/0/url", in: fields) == "/access/0/url")
        #expect(FieldPointer.owner(of: "/access/0/login/secret/entry", in: fields) == "/access/0/login")
        #expect(FieldPointer.owner(of: "/access/0/identity", in: fields) == "/access/0")
        // `/access/1` is not a field here, and `/access/10` does not continue `/access/1`.
        #expect(FieldPointer.owner(of: "/access/10/url", in: fields) == nil)
        #expect(FieldPointer.owner(of: "/facts/memory", in: fields) == nil)
    }

    @Test func aPointerNamesItsPlace() {
        #expect(FieldPointer.place("/address") == .object("address"))
        #expect(FieldPointer.place("/access/2/label") == .access(2, "label"))
        #expect(FieldPointer.place("/access/2") == .access(2, nil))
        #expect(FieldPointer.place("/defaults/ssh/route") == .defaults("ssh", "route"))
        #expect(FieldPointer.place("") == .unknown)
        #expect(FieldPointer.defaults(.ssh, "port") == "/defaults/ssh/port")
        #expect(FieldPointer.proto(named: "winbox") == .winbox)
    }
}

@Suite struct FormReapplyTests {
    @Test func onlyTheFieldsThePersonChangedAreTaken() {
        let base = resource()
        var mine = base
        mine.address = "192.0.2.254"
        var disk = base
        disk.platform = "routeros7"
        let result = FormReapply.resource(disk: disk, base: base, mine: mine)
        #expect(result.form.address == "192.0.2.254")
        #expect(result.form.platform == "routeros7")
        #expect(result.gone.isEmpty)
    }

    @Test func aChangedDescriptionAndColourAreTaken() {
        let base = resource()
        var mine = base
        mine.description = "Backups and media"
        mine.colour = .blue
        var disk = base
        disk.platform = "routeros7"
        let result = FormReapply.resource(disk: disk, base: base, mine: mine)
        #expect(result.form.description == "Backups and media")
        #expect(result.form.colour == .blue)
        #expect(result.form.platform == "routeros7")
    }

    @Test func accessEntriesAreMatchedById() {
        let base = resource(access: [entry("ssh", port: 22), entry("panel", .web), entry("winbox", .winbox)])
        var mine = base
        mine.access[0].port = 2222  // changed
        mine.access.remove(at: 2)  // removed winbox
        mine.access.append(entry(nil, .telnet))  // new
        // On disk, someone relabelled the panel and added an entry.
        var disk = base
        disk.access[1].label = "WebFig"
        disk.access.append(entry("api", .mcp))
        let result = FormReapply.resource(disk: disk, base: base, mine: mine)
        #expect(result.form.access.map(\.id) == ["ssh", "panel", "api", nil])
        #expect(result.form.access[0].port == 2222)
        #expect(result.form.access[1].label == "WebFig")
        #expect(result.gone.isEmpty)
    }

    @Test func aChangedEntryThatIsGoneOnDiskIsNamed() {
        let base = resource(access: [entry("ssh", port: 22)])
        var mine = base
        mine.access[0].port = 2222
        let disk = resource(access: [])
        let result = FormReapply.resource(disk: disk, base: base, mine: mine)
        #expect(result.form.access.isEmpty)
        #expect(result.gone == ["ssh"])
    }

    @Test func fieldsOfAnEntryAreMergedOneByOne() {
        let base = resource(access: [entry("ssh", port: 22)])
        var mine = base
        mine.access[0].label = "Console"
        var disk = base
        disk.access[0].port = 2200
        let result = FormReapply.resource(disk: disk, base: base, mine: mine)
        #expect(result.form.access[0].label == "Console")
        #expect(result.form.access[0].port == 2200)
    }

    @Test func spaceDefaultsAreMatchedByProtocol() {
        let base = SpaceForm(name: "Lab", description: nil, tags: [], defaults: [
            ProtocolDefault(protocol: .ssh, login: nil, port: 22, route: nil),
            ProtocolDefault(protocol: .web, login: nil, port: nil, route: "r1"),
        ])
        var mine = base
        mine.description = "Home lab"
        mine.defaults[0].port = 2222
        mine.defaults.remove(at: 1)
        var disk = base
        disk.name = "Home lab"
        disk.defaults.append(ProtocolDefault(protocol: .rdp, login: nil, port: 3389, route: nil))
        let result = FormReapply.space(disk: disk, base: base, mine: mine)
        #expect(result.form.name == "Home lab")
        #expect(result.form.description == "Home lab")
        #expect(result.form.defaults.map(\.protocol) == [.ssh, .rdp])
        #expect(result.form.defaults[0].port == 2222)
    }

    /// The whole round: a form, a change on disk, a conflict, then the
    /// person's change put on the form read again and saved.
    @Test func aConflictIsReappliedOnTheFileReadAgain() throws {
        let (core, folder) = try exampleCopy()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = "spaces/lab/resources/switch01.yml"
        let edit = try core.editResource(file: file)
        var mine = edit.form
        mine.address = "192.0.2.12"
        // Someone else changes the platform meanwhile.
        let url = folder.appendingPathComponent(file)
        let text = try String(contentsOf: url, encoding: .utf8)
        try text.replacingOccurrences(of: "platform: swos", with: "platform: swos-lite").write(to: url, atomically: true, encoding: .utf8)
        #expect(throws: ObjectWriteError.self) {
            _ = try core.saveResource(path: file, form: mine, baseVersion: edit.version, acceptSuspectedSecrets: false)
        }
        let again = try openWorkspace(path: folder.path, limits: defaultLimits())
        let fresh = try again.editResource(file: file)
        let merged = FormReapply.resource(disk: fresh.form, base: edit.form, mine: mine)
        _ = try again.saveResource(path: file, form: merged.form, baseVersion: fresh.version, acceptSuspectedSecrets: false)
        let saved = try String(contentsOf: url, encoding: .utf8)
        #expect(saved.contains("platform: swos-lite"))
        #expect(saved.contains("address: 192.0.2.12"))
        #expect(!saved.contains("192.0.2.2\n"))
    }
}
