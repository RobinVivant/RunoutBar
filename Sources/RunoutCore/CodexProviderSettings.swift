import Foundation

/// Read and write the two provider keys through Codex. Its own TOML editor preserves other
/// settings and rejects an edit if the user layer changed after config/read.
struct CodexProviderSettings {
    static let providerID = "runout_teamclaude"
    let file: String
    let version: String
    let selected: String?
    let effective: String?
    let hadExplicitProvider: Bool
    let canInstall: Bool
    private let provider: JSONValue?
    private let effectiveProvider: JSONValue?

    enum Failure: Error { case unreadable, rejected }

    init(data: Data) throws {
        let response = try JSONValue.parse(data)
        guard let config = response["config"], config.object != nil,
              let layers = response["layers"]?.array,
              let user = layers.first(where: {
                  $0["name"]?["type"]?.string == "user" && $0["name"]?["profile"]?.string == nil
              }), let version = user["version"]?.string, !version.isEmpty,
              let file = user["name"]?["file"]?.string, (file as NSString).isAbsolutePath,
              (file as NSString).lastPathComponent == "config.toml",
              let settings = user["config"], settings.object != nil else { throw Failure.unreadable }
        self.file = file
        self.version = version
        selected = settings["model_provider"]?.string
        effective = config["model_provider"]?.string
        hadExplicitProvider = selected == "openai"
        provider = settings["model_providers"]?[Self.providerID]
        effectiveProvider = config["model_providers"]?[effective ?? "openai"]
        let customEndpoint = layers.contains { layer in
            let values = layer["config"]
            return values?["openai_base_url"]?.string != nil || values?["chatgpt_base_url"]?.string != nil
        }
        canInstall = (selected == nil || selected == "openai") && (effective == nil || effective == "openai")
            && provider == nil && config["model_providers"]?[Self.providerID] == nil && !customEndpoint
    }

    var hasEntry: Bool { provider != nil }
    var isSelected: Bool { selected == Self.providerID && effective == Self.providerID }
    var clientKey: String? { provider?["http_headers"]?["x-api-key"]?.string }

    /// Do not put an inference key in a linked dotfile or replace the user's link.
    var linkedFile: Bool { (try? FileManager.default.destinationOfSymbolicLink(atPath: file)) != nil }

    func alreadyRoutes(to endpoint: String) -> Bool {
        effectiveProvider?["base_url"]?.string == endpoint && effectiveProvider?["wire_api"]?.string == "responses"
    }

    func usesInstalledRoute(to endpoint: String) -> Bool {
        isSelected && alreadyRoutes(to: endpoint) && effectiveProvider?["http_headers"]?["x-api-key"]?.string == clientKey
    }

    func matches(endpoint: String, fingerprint: String?) -> Bool {
        let key = clientKey
        guard key.map(TeamClaudeClientKey.fingerprint) == fingerprint else { return false }
        let expected = Self.definition(endpoint: endpoint, key: key)
        guard let data = try? JSONSerialization.data(withJSONObject: expected),
              let value = try? JSONValue.parse(data) else { return false }
        return provider == value
    }

    private static func definition(endpoint: String, key: String?) -> [String: Any] {
        var provider: [String: Any] = ["name": "TeamClaude (Runout Bar)", "base_url": endpoint,
                                       "wire_api": "responses", "supports_websockets": false]
        if let key { provider["http_headers"] = ["x-api-key": key] }
        return provider
    }

    func installParams(endpoint: String, key: String?) -> [String: Any] {
        params(selection: Self.providerID, definition: Self.definition(endpoint: endpoint, key: key))
    }

    func restoreParams(explicit: Bool) -> [String: Any] {
        params(selection: explicit ? "openai" : NSNull(), definition: NSNull(),
               changeSelection: selected == Self.providerID)
    }

    private func params(selection: Any, definition: Any, changeSelection: Bool = true) -> [String: Any] {
        var edits: [[String: Any]] = [
            ["keyPath": "model_providers.\(Self.providerID)", "value": definition, "mergeStrategy": "replace"],
        ]
        if changeSelection {
            edits.insert(["keyPath": "model_provider", "value": selection, "mergeStrategy": "replace"], at: 0)
        }
        return ["expectedVersion": version, "edits": edits]
    }

    static func read(cli: String, environment: [String: String]) async throws -> Self {
        try await Self(data: Codex.call(codex: cli, environment: environment, method: "config/read",
                                        params: ["includeLayers": true], timeout: 15))
    }

    static func write(_ params: [String: Any], cli: String, environment: [String: String]) async throws {
        let data = try await Codex.call(codex: cli, environment: environment, method: "config/batchWrite",
                                        params: params, timeout: 15)
        guard try JSONValue.parse(data)["status"]?.string == "ok" else { throw Failure.rejected }
    }
}
