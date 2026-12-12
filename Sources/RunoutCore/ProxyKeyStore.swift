import Darwin
import Foundation

/// Reads and writes the user's optional proxy API key (`~/.config/runout-bar/proxy-key`) with `0600`
/// permissions so rebuilding an ad-hoc signed app never triggers macOS login Keychain prompts.
public enum ProxyKeyStore {
    public enum ImportError: LocalizedError, Equatable {
        case notLocalProxy
        case configNotFound
        case unreadableConfig
        case missingApiKey

        public var errorDescription: String? {
            switch self {
            case .notLocalProxy: return "Only local TeamClaude proxies can import a key from disk."
            case .configNotFound: return "No local TeamRouter or TeamClaude config file was found."
            case .unreadableConfig: return "Could not read the local TeamClaude config file."
            case .missingApiKey: return "No proxy.apiKey is set in the local TeamClaude config."
            }
        }
    }

    private struct ProxyConfigSlice: Decodable {
        struct Proxy: Decodable {
            var apiKey: String?
            var port: Int?
        }

        var proxy: Proxy?
    }

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/runout-bar/proxy-key")
    }

    public static func isLocalDashboard(_ dashboard: String) -> Bool {
        guard let url = URL(string: dashboard),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased() else {
            return false
        }
        return ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host)
    }

    /// Reads only `proxy.apiKey` from the local TeamRouter/TeamClaude config on explicit user request
    /// after HTTP `401`. Never decodes `accounts` or OAuth credentials.
    public static func readLocalTeamClaudeProxyKey(
        dashboard: String,
        home: String = NSHomeDirectory(),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) throws -> String {
        guard isLocalDashboard(dashboard) else {
            throw ImportError.notLocalProxy
        }
        let candidates = TeamClaudeInstall.configFiles(home: home, environment: environment)
        guard let path = candidates.first(where: { fileManager.fileExists(atPath: $0) }) else {
            throw ImportError.configNotFound
        }
        return try readLocalTeamClaudeProxyKey(at: path, expectedPort: nil, fileManager: fileManager)
    }

    /// The automatic Codex setup uses this only for a loopback reload, from the exact file
    /// it edited. A changed port must never send the operator key to the old listener.
    static func readLocalTeamClaudeProxyKey(at path: String, expectedPort: Int?,
                                            fileManager: FileManager = .default) throws -> String {
        guard let data = fileManager.contents(atPath: path),
              let decoded = try? JSONDecoder().decode(ProxyConfigSlice.self, from: data) else {
            throw ImportError.unreadableConfig
        }
        if let expectedPort, (decoded.proxy?.port ?? 3456) != expectedPort { throw ImportError.notLocalProxy }
        let key = decoded.proxy?.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !key.isEmpty else {
            throw ImportError.missingApiKey
        }
        return key
    }

    public static func load(from url: URL = defaultURL) -> String? {
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func save(_ key: String, to url: URL = defaultURL) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            try clear(at: url)
            return
        }
        try SecureFileStore.writeAtomic(Data("\(trimmed)\n".utf8), to: url)
    }

    public static func clear(at url: URL = defaultURL) throws {
        try SecureFileStore.remove(at: url)
    }

    public static func resolve(configKey: String?, from url: URL = defaultURL) -> String? {
        if let saved = load(from: url) { return saved }
        let trimmed = configKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}
