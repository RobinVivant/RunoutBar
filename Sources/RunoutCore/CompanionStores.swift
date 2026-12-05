import CryptoKit
import Foundation
import Security

/// Reads, generates and rotates the companion server's bearer token (`~/.config/runout-bar/companion-token`, 0600).
public enum CompanionTokenStore {
    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/runout-bar/companion-token")
    }

    public static func load(from url: URL = defaultURL) -> String? {
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func save(_ token: String, to url: URL = defaultURL) throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            try SecureFileStore.remove(at: url)
            return
        }
        try SecureFileStore.writeAtomic(Data("\(trimmed)\n".utf8), to: url)
    }

    public static func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func loadOrCreate(from url: URL = defaultURL) throws -> String {
        if let existing = load(from: url) { return existing }
        let created = generateToken()
        try save(created, to: url)
        return created
    }

    public static func regenerate(at url: URL = defaultURL) throws -> String {
        let created = generateToken()
        try save(created, to: url)
        return created
    }
}

/// Apple Push Notification service `.p8` signing credentials stored in `~/.config/runout-bar/apns-config.json` (0600).
public struct APNsConfig: Codable, Sendable, Equatable {
    public var teamID: String
    public var keyID: String
    public var bundleID: String
    public var privateKeyPEM: String

    public init(teamID: String, keyID: String, bundleID: String = "com.robinvivant.runout-bar",
                privateKeyPEM: String) {
        self.teamID = teamID
        self.keyID = keyID
        self.bundleID = bundleID
        self.privateKeyPEM = privateKeyPEM
    }

    public var isValid: Bool {
        let team = teamID.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = keyID.trimmingCharacters(in: .whitespacesAndNewlines)
        let bundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !team.isEmpty, !key.isEmpty, !bundle.isEmpty else { return false }
        return (try? P256.Signing.PrivateKey(pemRepresentation: privateKeyPEM)) != nil
    }
}

public enum APNsConfigStore {
    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/runout-bar/apns-config.json")
    }

    public static func load(from url: URL = defaultURL) -> APNsConfig? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(APNsConfig.self, from: data)
    }

    public static func save(_ config: APNsConfig, to url: URL = defaultURL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try SecureFileStore.writeAtomic(try encoder.encode(config), to: url)
    }

    public static func clear(at url: URL = defaultURL) throws {
        try SecureFileStore.remove(at: url)
    }
}

public struct CompanionSettings: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var port: UInt16
    public var tailscaleHTTPSPort: UInt16
    public var allowLocalNetwork: Bool
    public var tailscaleURLOverride: String?

    public init(enabled: Bool = false, port: UInt16 = 47_890, tailscaleHTTPSPort: UInt16 = 8_445,
                allowLocalNetwork: Bool = false, tailscaleURLOverride: String? = nil) {
        self.enabled = enabled
        self.port = port
        self.tailscaleHTTPSPort = tailscaleHTTPSPort
        self.allowLocalNetwork = allowLocalNetwork
        self.tailscaleURLOverride = tailscaleURLOverride
    }

    enum CodingKeys: String, CodingKey {
        case enabled, port, tailscaleHTTPSPort, allowLocalNetwork, tailscaleURLOverride
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CompanionSettings()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        port = try c.decodeIfPresent(UInt16.self, forKey: .port) ?? d.port
        tailscaleHTTPSPort = try c.decodeIfPresent(UInt16.self, forKey: .tailscaleHTTPSPort) ?? d.tailscaleHTTPSPort
        allowLocalNetwork = try c.decodeIfPresent(Bool.self, forKey: .allowLocalNetwork) ?? d.allowLocalNetwork
        tailscaleURLOverride = try c.decodeIfPresent(String.self, forKey: .tailscaleURLOverride)
    }
}

public enum CompanionSettingsStore {
    public static func load(from url: URL) -> CompanionSettings {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(CompanionSettings.self, from: data) else {
            return CompanionSettings()
        }
        return decoded
    }

    public static func save(_ settings: CompanionSettings, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(settings).write(to: url, options: .atomic)
    }
}

public enum DeviceStore {
    public static func load(from url: URL) -> [DeviceRegistration] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([DeviceRegistration].self, from: data) else {
            return []
        }
        return decoded
    }

    public static func save(_ devices: [DeviceRegistration], to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try SecureFileStore.writeAtomic(try encoder.encode(devices), to: url)
    }

    public static func upsert(_ device: DeviceRegistration, into list: [DeviceRegistration]) -> [DeviceRegistration] {
        var copy = list
        if let index = copy.firstIndex(where: { $0.id == device.id }) {
            copy[index] = device
        } else {
            copy.append(device)
        }
        return copy
    }
}

public enum SubscriptionStore {
    public static func load(from url: URL) -> [String: SubscriptionRecord] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: SubscriptionRecord].self, from: data) else {
            return [:]
        }
        return decoded
    }

    public static func save(_ subscriptions: [String: SubscriptionRecord], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(subscriptions).write(to: url, options: .atomic)
    }
}
