import Foundation
import RunoutDomain

public enum TransportMode: String, Codable, Sendable, CaseIterable, Hashable {
    case auto
    case tailscaleOnly
    case localOnly

    public var title: String {
        switch self {
        case .auto: return "Auto (Tailscale + Wi-Fi)"
        case .tailscaleOnly: return "Tailscale Only"
        case .localOnly: return "Local Wi-Fi Only"
        }
    }
}

public struct CompanionEndpointConfig: Codable, Sendable, Equatable {
    public var tailscaleURL: String?
    public var localURL: String?
    public var hostName: String
    public var preferredMode: TransportMode
    public var deviceID: String
    public var isDemoMode: Bool

    public init(
        tailscaleURL: String? = nil,
        localURL: String? = nil,
        hostName: String = "Mac",
        preferredMode: TransportMode = .auto,
        deviceID: String = UUID().uuidString,
        isDemoMode: Bool = false
    ) {
        self.tailscaleURL = tailscaleURL
        self.localURL = localURL
        self.hostName = hostName
        self.preferredMode = preferredMode
        self.deviceID = deviceID
        self.isDemoMode = isDemoMode
    }

    public var hasRemoteURL: Bool {
        let ts = tailscaleURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        let lan = localURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        return ts || lan
    }
}

public enum AppGroupStore {
    public static let appGroupID = "group.com.robinvivant.runout-bar"

    private enum Keys {
        static let endpointConfig = "runout.companion.endpointConfig"
        static let snapshot = "runout.companion.snapshot"
        static let widgetSnapshot = "runout.companion.widgetSnapshot"
        static let history = "runout.companion.history"
        static let alertPreferences = "runout.companion.alertPreferences"
        static let lastSyncDate = "runout.companion.lastSyncDate"
        static let lastEndpointUsed = "runout.companion.lastEndpointUsed"
        static let etag = "runout.companion.etag"
    }

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroupID) ?? .standard
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static func save<T: Encodable>(_ value: T, key: String) {
        guard let data = try? makeEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    private static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? makeDecoder().decode(T.self, from: data)
    }

    // MARK: - Endpoint Config

    public static func loadEndpointConfig() -> CompanionEndpointConfig? {
        load(CompanionEndpointConfig.self, key: Keys.endpointConfig)
    }

    public static func saveEndpointConfig(_ config: CompanionEndpointConfig) {
        save(config, key: Keys.endpointConfig)
    }

    public static func clearEndpointConfig() {
        defaults.removeObject(forKey: Keys.endpointConfig)
        defaults.removeObject(forKey: Keys.etag)
        defaults.removeObject(forKey: Keys.lastEndpointUsed)
    }

    // MARK: - Snapshot & Widget Cache

    public static func loadSnapshot() -> CompanionSnapshot? {
        load(CompanionSnapshot.self, key: Keys.snapshot)
    }

    public static func saveSnapshot(_ snapshot: CompanionSnapshot) {
        save(snapshot, key: Keys.snapshot)
    }

    public static func clearSnapshot() {
        defaults.removeObject(forKey: Keys.snapshot)
        defaults.removeObject(forKey: Keys.widgetSnapshot)
        defaults.removeObject(forKey: Keys.lastSyncDate)
    }

    public static func loadWidgetSnapshot() -> WidgetSnapshot? {
        load(WidgetSnapshot.self, key: Keys.widgetSnapshot)
    }

    public static func saveWidgetSnapshot(_ snapshot: WidgetSnapshot) {
        save(snapshot, key: Keys.widgetSnapshot)
    }

    // MARK: - History & Preferences

    public static func loadHistory() -> History {
        load(History.self, key: Keys.history) ?? History()
    }

    public static func saveHistory(_ history: History) {
        save(history, key: Keys.history)
    }

    public static func loadAlertPreferences() -> AlertPreferences {
        load(AlertPreferences.self, key: Keys.alertPreferences) ?? AlertPreferences()
    }

    public static func saveAlertPreferences(_ preferences: AlertPreferences) {
        save(preferences, key: Keys.alertPreferences)
    }

    // MARK: - Sync Metadata

    public static func loadLastSyncDate() -> Date? {
        defaults.object(forKey: Keys.lastSyncDate) as? Date
    }

    public static func saveLastSyncDate(_ date: Date) {
        defaults.set(date, forKey: Keys.lastSyncDate)
    }

    public static func loadLastEndpointUsed() -> String? {
        defaults.string(forKey: Keys.lastEndpointUsed)
    }

    public static func saveLastEndpointUsed(_ label: String) {
        defaults.set(label, forKey: Keys.lastEndpointUsed)
    }

    public static func loadETag() -> String? {
        defaults.string(forKey: Keys.etag)
    }

    public static func saveETag(_ etag: String?) {
        if let etag {
            defaults.set(etag, forKey: Keys.etag)
        } else {
            defaults.removeObject(forKey: Keys.etag)
        }
    }
}
