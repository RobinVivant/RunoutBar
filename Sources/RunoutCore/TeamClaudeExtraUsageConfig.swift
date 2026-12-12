import Darwin
import Foundation

/// Updates only `allowExtraUsage` and `maxSpend` on one Anthropic OAuth account in a local
/// TeamRouter/TeamClaude config file, preserving `0600` permissions via atomic replacement.
///
/// TeamClaude has no CLI or HTTP route for these two per-account settings; they take effect when
/// the file is edited and `POST /teamclaude/reload` is called. This helper touches only those two
/// keys and never inspects, returns, logs or retains credentials.
public enum TeamClaudeExtraUsageConfig {
    public struct Settings: Sendable, Equatable {
        public var allowExtraUsage: Bool
        /// Monthly spend cap in major billing currency units (e.g. `10_000` for $10,000), or nil for no cap.
        public var maxSpend: Double?

        public init(allowExtraUsage: Bool, maxSpend: Double?) {
            self.allowExtraUsage = allowExtraUsage
            self.maxSpend = maxSpend
        }
    }

    public enum EditError: LocalizedError, Equatable {
        case notLocalProxy
        case configNotFound
        case unreadableConfig
        case accountNotFound(String)
        case ambiguousAccount(String)
        case invalidMaxSpend
        case writeFailed(String)

        public var errorDescription: String? {
            switch self {
            case .notLocalProxy:
                return "Extra-usage settings can only be edited directly for a local TeamClaude proxy."
            case .configNotFound:
                return "No local TeamRouter or TeamClaude config file was found."
            case .unreadableConfig:
                return "Could not parse the local TeamClaude config file."
            case .accountNotFound(let name):
                return "Could not find an Anthropic OAuth entry for \(name) in the TeamClaude config."
            case .ambiguousAccount(let name):
                return "Found more than one Anthropic OAuth entry for \(name); edit the TeamClaude config by hand."
            case .invalidMaxSpend:
                return "Max spend must be a non-negative number."
            case .writeFailed(let detail):
                return "Could not save the TeamClaude config: \(detail)"
            }
        }
    }

    /// Upper bound for local `maxSpend` caps so cent math and formatting never overflow.
    public static let maxAllowedSpend: Double = 1_000_000_000

    /// Rounds a validated cap to two decimal places so saved values and UI inputs always agree.
    public static func normalizeMaxSpend(_ cap: Double) -> Double {
        (cap * 100).rounded() / 100
    }

    /// Parses user input for `maxSpend`:
    /// - empty string → `.some(nil)` (clear cap)
    /// - valid number in `0...maxAllowedSpend` (accepts currency symbols, thousands commas, European decimal comma
    ///   such as `"25,50"`, spaces, optional `k` suffix) → `.some(normalizedValue)`
    /// - invalid, negative, or above `maxAllowedSpend` → `nil`
    public static func parseMaxSpend(_ raw: String) -> Double?? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .some(nil) }
        var cleaned = trimmed
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: "€", with: "")
            .replacingOccurrences(of: "£", with: "")
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "_", with: "")
            .trimmingCharacters(in: .whitespaces)
        var multiplier = 1.0
        if cleaned.lowercased().hasSuffix("k") {
            multiplier = 1_000
            cleaned = String(cleaned.dropLast()).trimmingCharacters(in: .whitespaces)
        }
        // Handle commas safely: a single comma with 1-2 trailing digits and no dot is a decimal separator ("25,50");
        // otherwise commas are accepted only as 3-digit thousands separators ("10,000").
        if cleaned.contains(",") {
            let parts = cleaned.split(separator: ",", omittingEmptySubsequences: false)
            if !cleaned.contains("."), parts.count == 2, (1...2).contains(parts[1].count),
               parts[0].allSatisfy(\.isNumber), parts[1].allSatisfy(\.isNumber) {
                cleaned = "\(parts[0]).\(parts[1])"
            } else {
                let firstOK = !parts[0].isEmpty && parts[0].count <= 3 && parts[0].allSatisfy(\.isNumber)
                let restOK = parts.dropFirst().enumerated().allSatisfy { idx, part in
                    if idx == parts.count - 2, let dot = part.firstIndex(of: ".") {
                        let intPart = part[..<dot]
                        let fracPart = part[part.index(after: dot)...]
                        return intPart.count == 3 && intPart.allSatisfy(\.isNumber)
                            && !fracPart.isEmpty && fracPart.allSatisfy(\.isNumber)
                    }
                    return part.count == 3 && part.allSatisfy(\.isNumber)
                }
                guard firstOK && restOK else { return nil }
                cleaned = cleaned.replacingOccurrences(of: ",", with: "")
            }
        }
        guard !cleaned.isEmpty, let parsed = Double(cleaned), parsed.isFinite, parsed >= 0 else {
            return nil
        }
        let value = normalizeMaxSpend(parsed * multiplier)
        guard value.isFinite, value >= 0, value <= maxAllowedSpend else { return nil }
        return .some(value)
    }

    /// Formats a `maxSpend` value cleanly for an input field (e.g. "10000" or "25.50").
    public static func formatInput(_ maxSpend: Double?) -> String {
        guard let maxSpend, maxSpend.isFinite, maxSpend >= 0, maxSpend <= maxAllowedSpend else { return "" }
        let normalized = normalizeMaxSpend(maxSpend)
        if normalized.rounded() == normalized, normalized < Double(Int.max) {
            return String(Int(normalized))
        }
        return String(format: "%.2f", normalized)
    }

    /// Snippet to paste into `accounts[]` on a remote TeamClaude host.
    public static func configSnippet(account: String, settings: Settings) -> String {
        var obj: [String: Any] = [
            "name": account,
            "allowExtraUsage": settings.allowExtraUsage,
        ]
        if let cap = settings.maxSpend, cap.isFinite, cap >= 0, cap <= maxAllowedSpend {
            let normalized = normalizeMaxSpend(cap)
            if normalized.rounded() == normalized, normalized < Double(Int.max) {
                obj["maxSpend"] = Int(normalized)
            } else {
                obj["maxSpend"] = normalized
            }
        }
        if let data = try? JSONSerialization.data(
            withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return "{}"
    }

    /// Updates `allowExtraUsage` and `maxSpend` for `account` in the local TeamClaude config.
    /// Returns the resolved file path that was written.
    @discardableResult
    public static func update(
        account: String,
        settings: Settings,
        dashboard: String,
        home: String = NSHomeDirectory(),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) throws -> String {
        guard ProxyKeyStore.isLocalDashboard(dashboard) else {
            throw EditError.notLocalProxy
        }
        if let cap = settings.maxSpend, !cap.isFinite || cap < 0 || cap > maxAllowedSpend {
            throw EditError.invalidMaxSpend
        }
        let candidates = TeamClaudeInstall.configFiles(home: home, environment: environment)
        guard let configPath = candidates.first(where: { fileManager.fileExists(atPath: $0) }) else {
            throw EditError.configNotFound
        }
        let file = URL(fileURLWithPath: configPath)
        guard let lock = try? TeamClaudeConfigLock(file) else {
            throw EditError.writeFailed("TeamClaude config is busy. Try again.")
        }
        defer { lock.release() }
        let resolvedURL = file.resolvingSymlinksInPath()
        guard let data = fileManager.contents(atPath: resolvedURL.path),
              var root = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any],
              var accounts = root["accounts"] as? [[String: Any]] else {
            throw EditError.unreadableConfig
        }

        let matching = accounts.indices.filter { idx in
            let entry = accounts[idx]
            guard (entry["name"] as? String) == account else { return false }
            let type = entry["type"] as? String
            if let type {
                guard type == "oauth" else { return false }
            } else if entry["apiKey"] != nil {
                return false
            }
            let provider = entry["provider"] as? String
            return provider == nil || provider == "anthropic"
        }
        if matching.isEmpty { throw EditError.accountNotFound(account) }
        if matching.count > 1 { throw EditError.ambiguousAccount(account) }

        var entry = accounts[matching[0]]
        if settings.allowExtraUsage {
            entry["allowExtraUsage"] = true
        } else {
            entry.removeValue(forKey: "allowExtraUsage")
        }
        if let cap = settings.maxSpend {
            let normalized = normalizeMaxSpend(cap)
            if normalized.rounded() == normalized, normalized < Double(Int.max) {
                entry["maxSpend"] = Int(normalized)
            } else {
                entry["maxSpend"] = normalized
            }
        } else {
            entry.removeValue(forKey: "maxSpend")
        }
        accounts[matching[0]] = entry
        root["accounts"] = accounts

        guard JSONSerialization.isValidJSONObject(root),
              var encoded = try? JSONSerialization.data(
                  withJSONObject: root,
                  options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
              ) else {
            throw EditError.writeFailed("could not encode updated JSON")
        }
        encoded.append(0x0A)
        try writeAtomic0600(encoded, to: resolvedURL)
        return resolvedURL.path
    }

    private static func writeAtomic0600(_ data: Data, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).tmp.\(UUID().uuidString)")
        let fd = Darwin.open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw EditError.writeFailed(posixDescription(errno))
        }
        var closed = false
        var renamed = false
        defer {
            if !closed { _ = Darwin.close(fd) }
            if !renamed { _ = Darwin.unlink(tmp.path) }
        }
        guard Darwin.fchmod(fd, 0o600) == 0 else {
            throw EditError.writeFailed(posixDescription(errno))
        }
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < data.count {
                let written = Darwin.write(fd, base.advanced(by: offset), data.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw EditError.writeFailed(posixDescription(errno))
                }
                if written == 0 {
                    throw EditError.writeFailed("short write")
                }
                offset += written
            }
        }
        guard Darwin.fsync(fd) == 0 else {
            throw EditError.writeFailed(posixDescription(errno))
        }
        let closeResult = Darwin.close(fd)
        closed = true
        guard closeResult == 0 else {
            throw EditError.writeFailed(posixDescription(errno))
        }
        guard Darwin.rename(tmp.path, url.path) == 0 else {
            throw EditError.writeFailed(posixDescription(errno))
        }
        renamed = true
    }

    private static func posixDescription(_ code: Int32) -> String {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO).localizedDescription
    }
}
