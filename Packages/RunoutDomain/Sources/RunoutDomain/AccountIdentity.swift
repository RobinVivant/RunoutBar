import Foundation

/// How one account looks in the app. Every field is optional.
public struct AccountStyle: Codable, Sendable, Hashable {
    public var letter: String?
    public var label: String?
    /// SF Symbol name.
    public var symbol: String?
    /// "#rrggbb".
    public var color: String?
    /// Confirmed exemption from the 5-hour session window (for example a verified
    /// Ultra subscription). A fresh 5-hour reading still shows if one appears.
    public var noFiveHourLimit: Bool?

    public init(letter: String? = nil, label: String? = nil, symbol: String? = nil, color: String? = nil,
                noFiveHourLimit: Bool? = nil) {
        self.letter = letter
        self.label = label
        self.symbol = symbol
        self.color = color
        self.noFiveHourLimit = noFiveHourLimit
    }
}

/// Resolved display identity for an account.
public struct AccountIdentity: Codable, Sendable, Hashable {
    public var letter: String
    public var label: String
    public var symbol: String
    public var color: String

    public init(letter: String, label: String, symbol: String, color: String) {
        self.letter = letter
        self.label = label
        self.symbol = symbol
        self.color = color
    }
}

public enum AccountDefaults {
    public static let codexKey = "openai"
    /// Proxy account names can match a Claude login or the direct CLI's "openai" key.
    public static let codexPoolPrefix = "codex:"
    public static let googleKey = "google"
    public static let palette = ["#0a84ff", "#bf5af2", "#30d1b2", "#ff6482", "#e09f00", "#64d2ff", "#ff9f0a"]

    public static func fallbackIdentity(for account: String, provider: Provider, index: Int,
                                        title: String? = nil, style: AccountStyle? = nil) -> AccountIdentity {
        let fallbackLabel: String, fallbackSymbol: String
        switch provider {
        case .codex: (fallbackLabel, fallbackSymbol) = (title ?? "Codex", "terminal")
        case .google: (fallbackLabel, fallbackSymbol) = (title ?? "Google AI", "sparkle")
        case .claude:
            fallbackLabel = title ?? String(account.split(separator: "@").first ?? Substring(account))
            fallbackSymbol = "person.crop.circle"
        }
        let label = style?.label ?? fallbackLabel
        return AccountIdentity(
            letter: style?.letter ?? String(label.prefix(1)).uppercased(),
            label: label,
            symbol: style?.symbol ?? fallbackSymbol,
            color: style?.color ?? palette[index % palette.count]
        )
    }
}
