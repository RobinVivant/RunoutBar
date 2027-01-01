import Foundation

/// One banked reset, as the proxy's control routes list it for a Claude or pooled Codex account.
public struct ClaudeResetGrant: Identifiable, Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable, Hashable {
        case weekly, fable, session, codex

        public var title: String {
            switch self {
            case .weekly: return "Weekly"
            case .fable: return "Fable"
            case .session: return "Session"
            case .codex: return "Codex"
            }
        }
    }

    /// The in-memory handle a spend names.
    public var id: String
    public var kind: Kind
    public var label: String?
    public var resetsLeft: Int
    public var resetsTotal: Int?
    /// Upstream limit names this reset clears, such as `seven_day`.
    public var clears: [String]
    public var endsAt: Date?
    public var usableNow: Bool
    public var paused: Bool
    /// Whether Anthropic says the limit must be reached first; nil when it does not say.
    public var useRequiresLimit: Bool?
    public var unavailableReason: String?
    /// The one Anthropic would spend next.
    public var isNext: Bool
    /// Server-computed block reason from `/teamclaude/resets*`, or nil when usable or absent.
    public var serverBlocked: String? = nil
    /// Server-computed warnings from `/teamclaude/resets*`; nil for legacy/demo statuses.
    public var serverWarnings: [String]? = nil

    public init(id: String, kind: Kind, label: String? = nil, resetsLeft: Int, resetsTotal: Int? = nil,
                clears: [String], endsAt: Date? = nil, usableNow: Bool, paused: Bool,
                useRequiresLimit: Bool? = nil, unavailableReason: String? = nil, isNext: Bool,
                serverBlocked: String? = nil, serverWarnings: [String]? = nil) {
        self.id = id
        self.kind = kind
        self.label = label
        self.resetsLeft = resetsLeft
        self.resetsTotal = resetsTotal
        self.clears = clears
        self.endsAt = endsAt
        self.usableNow = usableNow
        self.paused = paused
        self.useRequiresLimit = useRequiresLimit
        self.unavailableReason = unavailableReason
        self.isNext = isNext
        self.serverBlocked = serverBlocked
        self.serverWarnings = serverWarnings
    }
}

/// An account's reset status, read from the running proxy's control routes.
public struct ClaudeResetStatus: Codable, Sendable, Hashable {
    public var provider: Provider = .claude
    public var eligible: Bool
    public var ineligibleReason: String?
    public var atLimit: Bool
    /// Upstream limit names that are exhausted right now.
    public var exhausted: [String]
    public var cooldownUntil: Date?
    public var weeklyResetsAt: Date?
    public var grants: [ClaudeResetGrant]
    public var readAt: Date
    public var readableAt: Date? = nil
    public var stale = false
    public var error: String? = nil
    public var fleetHoldUntil: Date? = nil

    enum CodingKeys: String, CodingKey {
        case provider, eligible, ineligibleReason, atLimit, exhausted, cooldownUntil, weeklyResetsAt,
             grants, readAt, readableAt, stale, error, fleetHoldUntil
    }

    public init(provider: Provider = .claude, eligible: Bool, ineligibleReason: String? = nil, atLimit: Bool,
                exhausted: [String], cooldownUntil: Date? = nil, weeklyResetsAt: Date? = nil,
                grants: [ClaudeResetGrant], readAt: Date, readableAt: Date? = nil, stale: Bool = false,
                error: String? = nil, fleetHoldUntil: Date? = nil) {
        self.provider = provider
        self.eligible = eligible
        self.ineligibleReason = ineligibleReason
        self.atLimit = atLimit
        self.exhausted = exhausted
        self.cooldownUntil = cooldownUntil
        self.weeklyResetsAt = weeklyResetsAt
        self.grants = grants
        self.readAt = readAt
        self.readableAt = readableAt
        self.stale = stale
        self.error = error
        self.fleetHoldUntil = fleetHoldUntil
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = try c.decodeIfPresent(Provider.self, forKey: .provider) ?? .claude
        eligible = try c.decode(Bool.self, forKey: .eligible)
        ineligibleReason = try c.decodeIfPresent(String.self, forKey: .ineligibleReason)
        atLimit = try c.decode(Bool.self, forKey: .atLimit)
        exhausted = try c.decode([String].self, forKey: .exhausted)
        cooldownUntil = try c.decodeIfPresent(Date.self, forKey: .cooldownUntil)
        weeklyResetsAt = try c.decodeIfPresent(Date.self, forKey: .weeklyResetsAt)
        grants = try c.decode([ClaudeResetGrant].self, forKey: .grants)
        readAt = try c.decode(Date.self, forKey: .readAt)
        readableAt = try c.decodeIfPresent(Date.self, forKey: .readableAt)
        stale = try c.decodeIfPresent(Bool.self, forKey: .stale) ?? false
        error = try c.decodeIfPresent(String.self, forKey: .error)
        fleetHoldUntil = try c.decodeIfPresent(Date.self, forKey: .fleetHoldUntil)
    }

    /// A spend may name a reset from a reading this recent; the server checks the claim itself.
    public func isFresh(at now: Date) -> Bool { now.timeIntervalSince(readAt) <= ClaudeResetCopy.claimTTL }

    /// Why this reset cannot be spent, or nil when it can.
    public func blocked(_ grant: ClaudeResetGrant, now: Date) -> String? {
        if let serverBlocked = grant.serverBlocked { return serverBlocked }
        if let ends = grant.endsAt, ends <= now { return "Expired" }
        if grant.serverWarnings != nil {
            return grant.resetsLeft < 1 ? "None left" : nil
        }
        if !eligible { return "Not eligible" + (ineligibleReason.map { " (\(ClaudeResetCopy.words($0)))" } ?? "") }
        if grant.resetsLeft < 1 { return "None left" }
        if grant.paused { return "Paused" }
        if !grant.usableNow {
            return "Not usable now" + (grant.unavailableReason.map { " (\(ClaudeResetCopy.words($0)))" } ?? "")
        }
        return nil
    }

    /// Reasons a spend may be wasted or refused. They do not prevent a manual confirmation.
    public func warnings(_ grant: ClaudeResetGrant, now: Date) -> [String] {
        if let serverWarnings = grant.serverWarnings { return serverWarnings }
        if provider == .codex || grant.kind == .codex {
            return atLimit ? [] : ["Weekly window is not exhausted."]
        }
        var warnings: [String] = []
        if !atLimit, grant.useRequiresLimit != false {
            warnings.append("This account is not at a usage limit. Anthropic may still accept, and the reset is then spent.")
        }
        if !exhausted.contains(where: { $0.hasPrefix("seven_day") }) {
            warnings.append("No weekly limit is exhausted.")
        }
        let uncovered = exhausted.filter { !grant.clears.contains($0) }
        if !uncovered.isEmpty {
            warnings.append("It does not clear \(ClaudeResetCopy.limits(uncovered)), which \(uncovered.count == 1 ? "is" : "are") exhausted.")
        }
        if let cooldown = cooldownUntil, cooldown > now {
            warnings.append("Anthropic reports a reset cooldown until \(Format.dayTime(cooldown)).")
        }
        return warnings
    }
}

public enum ClaudeResetCopy {
    public static let claimTTL: TimeInterval = 15 * 60

    /// "seven_day_overage_included" → "Fable weekly".
    public static func limitName(_ raw: String) -> String {
        switch raw {
        case "five_hour": return "5-hour"
        case "seven_day": return "weekly"
        case "seven_day_overage_included": return "Fable weekly"
        default: return words(raw)
        }
    }

    /// ["seven_day", "five_hour"] → "the weekly and 5-hour limits".
    public static func limits(_ raw: [String]) -> String {
        let names = raw.map(limitName)
        guard let last = names.last else { return "no limit" }
        if names.count == 1 { return "the \(last) limit" }
        return "the \(names.dropLast().joined(separator: ", ")) and \(last) limits"
    }

    public static func words(_ raw: String) -> String { raw.replacingOccurrences(of: "_", with: " ") }
}
