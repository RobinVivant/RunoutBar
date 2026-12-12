import CryptoKit
import Darwin
import Foundation

/// TeamClaude coordinates external config writers via an exclusive, short-lived <config>.lock.
/// Leave a busy lock to its owner and retry on the next refresh. Never wait here or hold it across I/O
/// with the running proxy.
struct TeamClaudeConfigLock {
    let path: String

    init(_ config: URL) throws {
        path = config.path + ".lock"
        let fd = Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(.EBUSY) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            let stamp = Int(Date().timeIntervalSince1970 * 1000)
            try handle.write(contentsOf: Data(#"{"pid":\#(getpid()),"at":\#(stamp)}"#.utf8))
            try handle.close()
        } catch {
            release()
            throw error
        }
    }

    func release() { _ = Darwin.unlink(path) }
}

/// One local client of the proxy. The Codex provider gets only this inference-scoped key.
/// Its fingerprint identifies the entry we created without keeping a third copy of the key.
struct TeamClaudeClientKey {
    let file: URL
    let port: Int
    static let name = "runout-bar-codex"

    static func generate() -> String {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() }
    }

    static func fingerprint(_ key: String) -> String {
        Data(SHA256.hash(data: Data(key.utf8))).base64EncodedString()
    }

    enum Failure: Error {
        case invalidConfig, wrongProxy, conflict
    }

    /// A terminal login updates the file before the running proxy knows about it. Only the
    /// provider, type and enabled flag are needed to spot the change.
    func subscriptionCount() throws -> Int {
        struct Pool: Decodable {
            struct Proxy: Decodable { let port: Int? }
            struct Account: Decodable {
                let provider: String?
                let type: String?
                let disabled: Bool?
            }
            let proxy: Proxy
            let accounts: [Account]
        }
        let pool = try JSONDecoder().decode(Pool.self, from: Data(contentsOf: file))
        guard (pool.proxy.port ?? 3456) == port else { throw Failure.wrongProxy }
        return pool.accounts.count { $0.provider == "codex" && $0.type == "oauth" && $0.disabled != true }
    }

    func install(_ key: String) throws {
        try edit(key: key, fingerprint: Self.fingerprint(key))
    }

    func remove(fingerprint: String) throws {
        try edit(key: nil, fingerprint: fingerprint)
    }

    private func edit(key: String?, fingerprint: String) throws {
        let lock = try TeamClaudeConfigLock(file)
        defer { lock.release() }
        let resolved = file.resolvingSymlinksInPath()
        let original = try Data(contentsOf: resolved)
        guard var root = try JSONSerialization.jsonObject(with: original) as? [String: Any],
              var proxy = root["proxy"] as? [String: Any],
              proxy["clientKeys"] == nil || proxy["clientKeys"] is [[String: Any]]
        else { throw Failure.invalidConfig }
        guard (proxy["port"] as? Int ?? 3456) == port else { throw Failure.wrongProxy }
        var clients = proxy["clientKeys"] as? [[String: Any]] ?? []
        let sameName = clients.indices.filter { (clients[$0]["name"] as? String) == Self.name }
        if let index = sameName.first {
            let client = clients[index]
            guard sameName.count == 1, client.count == 3, client["scope"] as? String == "inference",
                  let existing = client["key"] as? String, Self.fingerprint(existing) == fingerprint
            else { throw Failure.conflict }
            guard key == nil else { return }
            clients.remove(at: index)
        } else {
            guard let key else { return }
            guard let admin = proxy["apiKey"] as? String, !admin.isEmpty, admin != key,
                  !clients.contains(where: { $0["key"] as? String == key }) else { throw Failure.invalidConfig }
            clients.append(["name": Self.name, "key": key, "scope": "inference"])
        }
        proxy["clientKeys"] = clients.isEmpty ? nil : clients
        root["proxy"] = proxy
        var data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .withoutEscapingSlashes])
        data.append(0x0A)
        guard try Data(contentsOf: resolved) == original else { throw Failure.conflict }
        try SecureFileStore.writeAtomic(data, to: resolved)
    }
}
