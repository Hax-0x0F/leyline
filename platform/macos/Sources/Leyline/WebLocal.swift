import Foundation
import LeylineKit
import WebKit

/// A string from the web tab's catalogue, Resources/Web.xcstrings (EN and
/// PL), so its strings stay apart from the other catalogues.
func LW(_ key: String) -> String {
    L10n.bundle.localizedString(forKey: key, value: nil, table: "Web")
}

/// A formatted string from the web tab's catalogue.
func LWf(_ key: String, _ args: CVarArg...) -> String {
    String(format: LW(key), locale: L10n.locale, arguments: args)
}

/// Local state of the web tab on this computer. Nothing here goes into a
/// workspace (ADR 0013).
@MainActor
enum WebLocal {
    /// The folder of the web tab's own state: the certificate keys that a
    /// person confirmed. In Application Support, by bundle id, so a Debug
    /// build never shares it. A Debug launch can point it elsewhere with
    /// `--web-state-dir`, for tests.
    static let stateFolder: URL = {
        #if DEBUG
        if let path = SSHLocal.launchValue("--web-state-dir") { return URL(fileURLWithPath: path, isDirectory: true) }
        #endif
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.example.leyline", isDirectory: true)
            .appendingPathComponent("web", isDirectory: true)
    }()

    static let certificates = CertificateKeyStore(file: stateFolder.appendingPathComponent("certificates"))

    /// A salt for the stores' identifiers. Empty in release builds. A Debug
    /// launch can give `--web-store-salt`, so a test run gets stores of its
    /// own and can remove them afterwards.
    static let storeSalt: String = {
        #if DEBUG
        return SSHLocal.launchValue("--web-store-salt") ?? ""
        #else
        return ""
        #endif
    }()

    /// The identifiers of the stores that this run used, for the Debug
    /// bridge's cleanup.
    private(set) static var usedStores: Set<UUID> = []

    /// The persistent store of one resource, apart from the default store
    /// and from every other resource (ADR 0008). The space web store of
    /// ADR 0021 is not built: see `WebStoreIdentity`.
    static func store(workspace: String, resource: String) -> WKWebsiteDataStore {
        let id = WebStoreIdentity.identifier(workspace: workspace, resource: resource, salt: storeSalt)
        usedStores.insert(id)
        return WKWebsiteDataStore(forIdentifier: id)
    }

    private static var ruleList: WKContentRuleList?

    /// The content rule against loopback (ADR 0008, layer 2), compiled once
    /// per run. A tab that cannot get it does not load anything.
    static func loopbackRule() async throws -> WKContentRuleList {
        if let ruleList { return ruleList }
        let compiled = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: WebLoopbackRule.identifier, encodedContentRuleList: WebLoopbackRule.json)
        guard let compiled else { throw CocoaError(.featureUnsupported) }
        ruleList = compiled
        return compiled
    }
}
