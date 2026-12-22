import Foundation
import LeylineFFI
import Testing
@testable import Leyline

/// Add Your First Device (ADR 0033, section 9): what it writes, and that a
/// failure reaches the person as a sentence, never as a Swift case's name.
@MainActor @Suite struct FirstDeviceTests {
    private func parent() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)", isDirectory: true)
    }

    private func isSentence(_ text: String) -> Bool {
        text.split(separator: " ").count > 3 && !["ObjectWriteError", "NewRepoFailure", "GitFailure", "Git(", "SuspectedSecrets", "Invalid(", "message:"]
            .contains { text.contains($0) }
    }

    @Test func theDeviceIsSavedInANewRepository() throws {
        let dir = parent()
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = GitPaths(git: try GitLab.gitOnPath(), ssh: "/usr/bin/ssh", knownHosts: dir.appendingPathComponent("known_hosts").path)
        #expect(!FirstDeviceInput(name: "router01", address: " ", connect: .ssh).isComplete)
        #expect(!FirstDeviceInput(name: " ", address: "192.0.2.1", connect: .ssh).isComplete)
        #expect(FirstDeviceInput(name: "router01", address: "", connect: nil).isComplete)
        #expect(FirstDeviceInput(name: "router01", address: "192.0.2.1", connect: .ssh).isComplete)

        let device = FirstDeviceInput(name: "router01", address: "192.0.2.1", connect: .web)
        let made = try FirstDevice.make(parent: dir, name: "My Devices", space: "Main", device: device, paths: paths).get()

        #expect(made.problem == nil)
        #expect(made.paths.count == 3)
        let file = try #require(made.device)
        let text = try String(contentsOf: made.folder.appendingPathComponent(file), encoding: .utf8)
        #expect(text.contains("url: https://192.0.2.1"))
        #expect(FileManager.default.fileExists(atPath: made.folder.appendingPathComponent(".git").path))
        // A second time: the folder has the name, so the next one is numbered.
        let again = try FirstDevice.make(parent: dir, name: "My Devices", space: "Main", device: device, paths: paths).get()
        #expect(again.folder.lastPathComponent == "My Devices 2")
    }

    @Test func aFailureIsASentence() throws {
        let dir = parent()
        defer { try? FileManager.default.removeItem(at: dir) }
        // A git that is not there: the workspace is made, its history is not.
        let bad = GitPaths(git: "/nonexistent/git", ssh: "/usr/bin/ssh", knownHosts: dir.appendingPathComponent("known_hosts").path)
        let device = FirstDeviceInput(name: "router01", address: "192.0.2.1", connect: .ssh)
        let made = try FirstDevice.make(parent: dir, name: "Devices", space: "Main", device: device, paths: bad).get()
        let problem = try #require(made.problem)
        #expect(made.device == nil)
        #expect(isSentence(problem.words), "\(problem.words)")

        // A device that the core refuses: its words, and never the secret.
        let paths = GitPaths(git: try GitLab.gitOnPath(), ssh: "/usr/bin/ssh", knownHosts: bad.knownHosts)
        let secret = FirstDeviceInput(name: "router02", address: "admin:Sup3rSecret99@192.0.2.1", connect: .web)
        let refused = try FirstDevice.make(parent: dir, name: "Devices", space: "Main", device: secret, paths: paths).get()
        let why = try #require(refused.problem)
        #expect(isSentence(why.words), "\(why.words)")
        #expect(!why.words.contains("Sup3rSecret99"))
    }
}

/// The first-run sheet names the space that it makes and says what one is.
@MainActor @Suite struct FirstDeviceWordsTests {
    @Test func theSheetNamesTheSpaceAndSaysWhatItIs() {
        #expect(FirstDeviceSheet.lead.contains("“\(LWS("Main"))”") || FirstDeviceSheet.lead.contains("„\(LWS("Main"))”"),
                "\(FirstDeviceSheet.lead)")
        #expect(FirstDeviceSheet.lead == LWSf("Leyline keeps it in the space “%@” of a new workspace, in the Leyline folder in your home folder. A space is a separate area, such as a lab or a site. You can rename everything later.", LWS("Main")))
    }
}
