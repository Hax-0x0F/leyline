import AppKit
import Foundation
import LeylineFFI
import LeylineKit
import Testing
@testable import Leyline

/// The git catalogue: every string the code uses is in it, in Polish too,
/// with the same format arguments.
@Suite struct GitCatalogueTests {
    private static let macos = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test func everyStringIsInTheCatalogueWithPolish() throws {
        let url = Self.macos.appendingPathComponent("Sources/Leyline/Resources/Git.xcstrings")
        let catalogue = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let strings = catalogue?["strings"] as? [String: [String: Any]] ?? [:]
        #expect(strings.count > 50)
        let args = { (s: String) in s.matches(of: /%(\d\$)?(@|lld|d)/).count }
        for (key, entry) in strings {
            let pl = (entry["localizations"] as? [String: Any])?["pl"] as? [String: Any]
            if let unit = pl?["stringUnit"] as? [String: Any] {
                let value = unit["value"] as? String ?? ""
                #expect(!value.isEmpty, "\(key)")
                #expect(args(key) == args(value), "\(key)")
            } else {
                let forms = ((pl?["variations"] as? [String: Any])?["plural"] as? [String: Any]) ?? [:]
                #expect(Set(forms.keys) == ["one", "few", "many", "other"], "\(key)")
                for case let form as [String: Any] in forms.values {
                    let value = (form["stringUnit"] as? [String: Any])?["value"] as? String ?? ""
                    #expect(args(key) == args(value), "\(key)")
                }
            }
        }
        let sources = Self.macos.appendingPathComponent("Sources/Leyline")
        let files = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in text.matches(of: /\bLGf?\(\s*"((?:[^"\\]|\\.)*)"/) {
                #expect(strings[String(match.1)] != nil, "\(file.lastPathComponent): \(match.1)")
            }
        }
    }
}
