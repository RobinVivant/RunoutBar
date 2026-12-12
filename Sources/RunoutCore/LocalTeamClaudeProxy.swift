import Foundation

/// Local control calls for Codex setup. Only the reload ever sees an operator key.
struct LocalTeamClaudeProxy {
    let base: URL
    let port: Int
    let session: URLSession
    private let prefix: String
    private let environment: [String: String]

    init?(dashboard: String, port: Int?, environment: [String: String]) {
        guard ProxyKeyStore.isLocalDashboard(dashboard),
              let port, (1...65535).contains(port),
              let base = ClaudeResets.controlBaseURL(dashboard: dashboard, port: port),
              base.port == port else { return nil }
        self.base = base
        self.port = port
        self.environment = environment
        prefix = ClaudeResets.routePrefix(dashboard: dashboard)
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }

    var endpoint: String { base.appendingPathComponent("backend-api/codex").absoluteString }

    /// Editing must use the active config, even when another CLI installation left an older file.
    func clientFile() throws -> TeamClaudeClientKey {
        let home = environment["HOME"] ?? NSHomeDirectory()
        let explicit = TeamClaudeInstall.configVariables.compactMap { environment[$0] }.first
        let dir = environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? "\(home)/.config"
        let paths = explicit.flatMap { $0.isEmpty ? nil : [AppConfig.expand($0)] }
            ?? TeamClaudeInstall.configNames.map { "\(dir)/\($0)" }
        guard let path = paths.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            throw TeamClaudeClientKey.Failure.invalidConfig
        }
        return TeamClaudeClientKey(file: URL(fileURLWithPath: path), port: port)
    }

    enum Access { case open, keyRequired, inferenceOnly }
    enum Failure: Error { case unexpectedResponse, reload }

    /// Check the proxy's own response as well as the HTTP status. A generic 403 does not
    /// establish that TeamClaude accepted an inference-only client.
    func access(key: String? = nil) async throws -> Access {
        guard let url = ClaudeResets.endpoint(base: base, route: "status", prefix: prefix) else {
            throw Failure.unexpectedResponse
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        if let key { request.setValue(key, forHTTPHeaderField: "x-api-key") }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, let reply = try? JSONValue.parse(data) else {
            throw Failure.unexpectedResponse
        }
        switch http.statusCode {
        case 200 where reply["server"]?["port"]?.int == port && reply["accounts"]?.array != nil:
            return .open
        case 401 where reply["error"]?["type"]?.string == "authentication_error":
            return .keyRequired
        case 403 where key != nil && reply["error"]?.string?.contains("scoped to inference") == true:
            return .inferenceOnly
        default:
            throw Failure.unexpectedResponse
        }
    }

    func reload(file: TeamClaudeClientKey?) async throws {
        let key = try file.map { try ProxyKeyStore.readLocalTeamClaudeProxyKey(at: $0.file.path, expectedPort: port) }
        let result = await TeamClaudePool.reloadStatus(dashboard: base.absoluteString + prefix, apiKey: key,
                                                       session: session)
        guard result == .ok else { throw Failure.reload }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
