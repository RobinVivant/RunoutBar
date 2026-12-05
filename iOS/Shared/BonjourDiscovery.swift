import Foundation
import Network
import Observation

public struct DiscoveredMac: Identifiable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var urlString: String?

    public init(id: String, name: String, urlString: String? = nil) {
        self.id = id
        self.name = name
        self.urlString = urlString
    }
}

@MainActor @Observable
public final class BonjourDiscovery {
    public private(set) var hosts: [DiscoveredMac] = []
    public private(set) var isSearching = false

    private var browser: NWBrowser?
    private var resolvers: [String: NWConnection] = [:]

    public init() {}

    public func start() {
        stop()
        let descriptor = NWBrowser.Descriptor.bonjour(type: "_runoutbar._tcp", domain: nil)
        let params = NWParameters.tcp
        let browser = NWBrowser(for: descriptor, using: params)
        self.browser = browser
        isSearching = true

        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let entries: [(String, NWEndpoint)] = results.compactMap { result in
                if case .service(let name, _, _, _) = result.endpoint {
                    return (name, result.endpoint)
                }
                return nil
            }
            Task { @MainActor [weak self] in
                self?.updateEntries(entries)
            }
        }
        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                switch state {
                case .failed, .cancelled:
                    self?.isSearching = false
                default:
                    break
                }
            }
        }
        browser.start(queue: .main)
    }

    public func stop() {
        browser?.cancel()
        browser = nil
        for (_, conn) in resolvers {
            conn.cancel()
        }
        resolvers.removeAll()
        isSearching = false
    }

    private func updateEntries(_ entries: [(String, NWEndpoint)]) {
        let existingURLs = Dictionary(uniqueKeysWithValues: hosts.map { ($0.id, $0.urlString) })
        let names = Set(entries.map(\.0))
        for (id, conn) in resolvers where !names.contains(id) {
            conn.cancel()
            resolvers.removeValue(forKey: id)
        }

        hosts = entries.map { name, _ in
            DiscoveredMac(id: name, name: name, urlString: existingURLs[name] ?? nil)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        for (name, endpoint) in entries where existingURLs[name] == nil && resolvers[name] == nil {
            resolve(name: name, endpoint: endpoint)
        }
    }

    private func resolve(name: String, endpoint: NWEndpoint) {
        let params = NWParameters.tcp
        if let ipOptions = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ipOptions.version = .v4
        }
        let conn = NWConnection(to: endpoint, using: params)
        resolvers[name] = conn
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                let resolvedURL = Self.extractHTTPURL(from: conn.currentPath?.remoteEndpoint)
                conn.cancel()
                Task { @MainActor [weak self] in
                    self?.resolvers.removeValue(forKey: name)
                    if let resolvedURL,
                       let idx = self?.hosts.firstIndex(where: { $0.id == name }) {
                        self?.hosts[idx].urlString = resolvedURL
                    }
                }
            case .failed, .cancelled:
                Task { @MainActor [weak self] in
                    self?.resolvers.removeValue(forKey: name)
                }
            default:
                break
            }
        }
        conn.start(queue: .main)
    }

    private nonisolated static func extractHTTPURL(from endpoint: NWEndpoint?) -> String? {
        guard case .hostPort(let host, let port) = endpoint else { return nil }
        var hostStr: String
        switch host {
        case .ipv4(let addr):
            hostStr = "\(addr)"
            if let pct = hostStr.firstIndex(of: "%") {
                hostStr = String(hostStr[..<pct])
            }
        case .ipv6(let addr):
            var raw = "\(addr)"
            if let pct = raw.firstIndex(of: "%") {
                raw = String(raw[..<pct])
            }
            hostStr = "[\(raw)]"
        case .name(let name, _):
            hostStr = name
        @unknown default:
            return nil
        }
        return "http://\(hostStr):\(port.rawValue)"
    }
}
