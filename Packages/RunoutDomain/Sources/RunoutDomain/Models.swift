import Foundation

public enum Provider: String, Codable, Sendable {
    case claude
    case codex
    case google
}

/// Subscription accounts meter time-window quotas; API-key accounts are metered per token/credit.
public enum AccountKind: String, Codable, Sendable {
    case subscription
    case apiKey
}

/// Live and recent top-level Antigravity sessions shared across Google AI quota groups.
public struct GoogleSessionActivity: Codable, Sendable, Equatable {
    public var active: Int
    public var known: Int
    public var lastUsed: Date?

    public init(active: Int = 0, known: Int = 0, lastUsed: Date? = nil) {
        self.active = active
        self.known = known
        self.lastUsed = lastUsed
    }
}

/// Paid overage ("extra usage") state for an Anthropic OAuth subscription in TeamClaude.
public struct ExtraUsage: Codable, Sendable, Hashable {
    public enum State: String, Codable, Sendable, Equatable {
        /// Actively routing requests on paid extra usage right now.
        case billing
        /// Enabled upstream, but blocked by a spend cap (local `maxSpend` or upstream seat limit).
        case spendCapped
        /// Org or account credit balance is empty (`out_of_credits`) or Anthropic returned a billing error.
        case outOfCredits
        /// Enabled upstream and allowed in TeamClaude; ready to take fallback once included quota hits 100%.
        case armed
        /// Allowed in TeamClaude, which holds no spending reading yet. It tries the credits and lets Anthropic decide.
        case unread
        /// Enabled upstream (credits available), but TeamClaude has not opted this account in (`allowExtraUsage: false`).
        case availableNotArmed
        /// Not enabled upstream.
        case off
    }

    /// Upstream authority (`extra_usage.is_enabled`) on whether billing can happen past plan limits.
    public var enabled: Bool
    /// Month-to-date extra-usage spend in minor currency units (e.g. cents).
    public var usedMinor: Double?
    /// Upstream per-seat monthly cap in minor currency units; nil means unlimited.
    public var limitMinor: Double?
    public var currency: String?
    public var exponent: Int
    public var userDisabled: Bool
    public var disabledReason: String?
    /// TeamClaude opt-in (`accounts[].allowExtraUsage`).
    public var allowed: Bool
    /// TeamClaude preference (`accounts[].preferExtraUsage`).
    public var preferred: Bool
    /// TeamClaude reports this account is actively serving on paid extra usage (`onExtraUsage`).
    public var active: Bool
    /// Local monthly spend cap (`accounts[].maxSpend`) in major currency units (e.g. 10_000 for $10,000).
    public var maxSpend: Double?
    /// TeamClaude fallback tier past switchThreshold: `"free"`, `"paid"`, or nil.
    public var fallbackTier: String?
    /// True when TeamClaude reports `unavailable == "spend-capped"` on this account.
    public var spendCappedByProxy: Bool
    /// True when TeamClaude reports `unavailable == "billing"` on this account (HTTP 400 billing error).
    public var billingUnavailable: Bool
    /// False when TeamClaude holds no spending reading, as after its restart: nothing is known about the
    /// amount or about whether credits are on.
    public var isRead: Bool
    /// When the spending was last read from Anthropic, which can be long before the limits were; nil when
    /// unknown. An estimate: TeamClaude does not date the spending itself.
    public var readAt: Date?

    public init(enabled: Bool = false, usedMinor: Double? = nil, limitMinor: Double? = nil,
                currency: String? = "USD", exponent: Int = 2, userDisabled: Bool = false,
                disabledReason: String? = nil, allowed: Bool = false, preferred: Bool = false,
                active: Bool = false, maxSpend: Double? = nil, fallbackTier: String? = nil,
                spendCappedByProxy: Bool = false, billingUnavailable: Bool = false,
                isRead: Bool = true, readAt: Date? = nil) {
        self.enabled = enabled
        self.usedMinor = usedMinor
        self.limitMinor = limitMinor
        self.currency = currency
        self.exponent = exponent
        self.userDisabled = userDisabled
        self.disabledReason = disabledReason
        self.allowed = allowed
        self.preferred = preferred
        self.active = active
        self.maxSpend = maxSpend
        self.fallbackTier = fallbackTier
        self.spendCappedByProxy = spendCappedByProxy
        self.billingUnavailable = billingUnavailable
        self.isRead = isRead
        self.readAt = readAt
    }

    enum CodingKeys: String, CodingKey {
        case enabled, usedMinor, limitMinor, currency, exponent, userDisabled, disabledReason,
             allowed, preferred, active, maxSpend, fallbackTier, spendCappedByProxy, billingUnavailable,
             isRead, readAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        usedMinor = try c.decodeIfPresent(Double.self, forKey: .usedMinor)
        limitMinor = try c.decodeIfPresent(Double.self, forKey: .limitMinor)
        currency = try c.decodeIfPresent(String.self, forKey: .currency) ?? "USD"
        exponent = try c.decodeIfPresent(Int.self, forKey: .exponent) ?? 2
        userDisabled = try c.decodeIfPresent(Bool.self, forKey: .userDisabled) ?? false
        disabledReason = try c.decodeIfPresent(String.self, forKey: .disabledReason)
        allowed = try c.decodeIfPresent(Bool.self, forKey: .allowed) ?? false
        preferred = try c.decodeIfPresent(Bool.self, forKey: .preferred) ?? false
        active = try c.decodeIfPresent(Bool.self, forKey: .active) ?? false
        maxSpend = try c.decodeIfPresent(Double.self, forKey: .maxSpend)
        fallbackTier = try c.decodeIfPresent(String.self, forKey: .fallbackTier)
        spendCappedByProxy = try c.decodeIfPresent(Bool.self, forKey: .spendCappedByProxy) ?? false
        billingUnavailable = try c.decodeIfPresent(Bool.self, forKey: .billingUnavailable) ?? false
        isRead = try c.decodeIfPresent(Bool.self, forKey: .isRead) ?? true
        readAt = try c.decodeIfPresent(Date.self, forKey: .readAt)
    }

    public var hasValidExponent: Bool { (0...6).contains(exponent) }

    public var usedMajor: Double? {
        guard hasValidExponent, let usedMinor else { return nil }
        return usedMinor / pow(10, Double(exponent))
    }

    public var limitMajor: Double? {
        guard hasValidExponent, let limitMinor else { return nil }
        return limitMinor / pow(10, Double(exponent))
    }

    /// The tighter of TeamClaude's local `maxSpend` and Anthropic's upstream per-seat cap.
    public var effectiveCapMajor: Double? {
        switch (maxSpend, limitMajor) {
        case (let local?, let upstream?): return min(local, upstream)
        case (let local?, nil): return local
        case (nil, let upstream?): return upstream
        case (nil, nil): return nil
        }
    }

    public var hasSpend: Bool { (usedMinor ?? 0) > 0 }

    public var isLocalCapReached: Bool {
        guard enabled, allowed, let cap = maxSpend, cap.isFinite, cap >= 0 else { return false }
        return (usedMajor ?? 0) >= cap
    }

    public var isUpstreamCapReached: Bool {
        guard enabled, allowed, let limit = limitMajor, limit.isFinite, limit >= 0 else { return false }
        return (usedMajor ?? 0) >= limit
    }

    public var isSpendCapped: Bool { spendCappedByProxy || isLocalCapReached || isUpstreamCapReached }

    /// The cap stops paid use. TeamClaude stops at a cap of 0 only once something was spent, so until then its
    /// word that it serves, or will serve, on credits counts.
    private var capBinds: Bool {
        spendCappedByProxy || (isSpendCapped && (hasSpend || !(active || fallbackTier == "paid")))
    }

    /// True when Anthropic reports org/account credits are empty or TeamClaude paused the account on a billing error.
    public var isOutOfCredits: Bool { billingUnavailable || disabledReason == "out_of_credits" }

    public var canServePaidFallback: Bool {
        enabled && allowed && !capBinds && !isOutOfCredits
    }

    /// Share of the effective spend cap used, 0 to 1, or nil when uncapped or the amount is unknown.
    public var capFraction: Double? {
        guard let cap = effectiveCapMajor, cap.isFinite, cap >= 0 else { return nil }
        if cap == 0 { return 1 }
        return usedMajor.map { min(1, max(0, $0) / cap) }
    }

    public var state: State {
        if spendCappedByProxy { return .spendCapped }
        if isOutOfCredits && (allowed || billingUnavailable) { return .outOfCredits }
        // TeamClaude can keep its "serving" mark on an account that has just reached the cap.
        if capBinds { return .spendCapped }
        if active && !isOutOfCredits { return .billing }
        if enabled && allowed { return .armed }
        if !isRead && allowed { return .unread }
        if enabled { return .availableNotArmed }
        return .off
    }

    public var formattedUsed: String? {
        usedMajor.map { Format.money($0, currency: currency, exponent: exponent) }
    }

    public var formattedCompactUsed: String? {
        usedMajor.map { Format.money($0, currency: currency, exponent: exponent, compact: true) }
    }

    public var formattedCap: String? {
        effectiveCapMajor.map { Format.money($0, currency: currency, exponent: exponent) }
    }

    /// The cap in short form where that is exact ("$10k", "$500"), else in full ("$25.25"): a rounded cap
    /// could read as reached.
    public var formattedCompactCap: String? {
        effectiveCapMajor.map {
            Format.money($0, currency: currency, exponent: exponent, compact: isExactInShortForm($0))
        }
    }

    /// The short amount, in full where it is so near the cap that rounding could blur which one is larger.
    private var formattedUsedBesideCap: String? {
        guard let used = usedMajor, let cap = effectiveCapMajor, !isExactInShortForm(used),
              abs(used - cap) <= max(shortFormStep(used), shortFormStep(cap))
        else { return formattedCompactUsed }
        return formattedUsed
    }

    /// The smallest difference the short form of `Format.money` shows from 10 up.
    private func shortFormStep(_ value: Double) -> Double {
        value >= 1_000_000 ? 100_000 : value >= 1_000 ? 100 : 1
    }

    private func isExactInShortForm(_ value: Double) -> Bool {
        value.truncatingRemainder(dividingBy: shortFormStep(value)) == 0 || (value < 10 && exponent <= 2)
    }

    /// Human-readable spend summary, e.g. "$14.35 of $10,000.00" or "$0.00 spent · out of credits".
    public var spendSummary: String? {
        var parts: [String] = []
        if let used = usedMajor {
            let usedText = Format.money(used, currency: currency, exponent: exponent)
            if let limit = limitMajor {
                let limitText = Format.money(limit, currency: currency, exponent: exponent)
                parts.append("\(usedText) of \(limitText)")
            } else {
                parts.append("\(usedText) spent")
            }
        }
        if let reason = disabledReason, !reason.isEmpty {
            parts.append(reason.replacingOccurrences(of: "_", with: " "))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Compact spend + cap figure for rows and badges, e.g. "$14 / $10k" or "$0.00".
    public var compactSpendSummary: String? {
        guard let used = formattedUsedBesideCap else { return nil }
        if let cap = formattedCompactCap { return "\(used) / \(cap)" }
        return used
    }

    /// The spending figures are old enough to say when they were read.
    public func isAged(at now: Date) -> Bool {
        readAt.map { now.timeIntervalSince($0) > Levels.agedAfter } ?? false
    }

    /// "at 06:37", or "at Thu 06:37" for another day, when the spending was not read recently.
    public func agedNote(at now: Date) -> String? {
        guard isAged(at: now), let readAt else { return nil }
        return "at " + (Calendar.current.isDate(readAt, inSameDayAs: now) ? Format.time(readAt) : Format.dayTime(readAt))
    }

    /// The time beside an amount: "at 06:37" for an old one, "(undated)" when TeamClaude does not say.
    public func readNote(at now: Date) -> String? {
        readAt == nil ? "(undated)" : agedNote(at: now)
    }

    /// When the last word on the credits is from, for a sentence: "at 06:37" or "when last read".
    public func whenRead(at now: Date) -> String { agedNote(at: now) ?? "when last read" }

    /// Anthropic's last word was "no credits", but that is old or undated: credits added since would not
    /// show, and TeamClaude does not use them until it has read the account again.
    public func creditsUnconfirmed(at now: Date) -> Bool {
        state == .outOfCredits && !billingUnavailable && (readAt == nil || isAged(at: now))
    }

    /// Money spent and the cap, with the time of an old reading: "$42.10 / $500 at 06:37". Says so when
    /// the amount is not known.
    public func spendText(at now: Date) -> String {
        guard let used = formattedUsed else {
            return ["spend not read yet", formattedCompactCap.map { "cap \($0)" }].compactMap { $0 }
                .joined(separator: " · ")
        }
        let figures = formattedCompactCap.map { "\(used) / \($0)" } ?? used
        return [figures, readNote(at: now)].compactMap { $0 }.joined(separator: " ")
    }

    /// The same for the menu bar: "$42/$500", or "credits, cap $500" when the amount is not known.
    public func menuBarText(at now: Date) -> String {
        guard let used = formattedUsedBesideCap else {
            return "credits" + (formattedCompactCap.map { ", cap \($0)" } ?? "")
        }
        let figures = formattedCompactCap.map { "\(used)/\($0)" } ?? used
        return [figures, readNote(at: now)].compactMap { $0 }.joined(separator: " ")
    }

    /// Where the account stands with paid credits, in plain words; nil when there is nothing to say.
    public func creditsStatus(at now: Date) -> String? {
        switch state {
        case .billing: return "on credits"
        case .spendCapped: return "credits cap reached"
        case .outOfCredits:
            if billingUnavailable && disabledReason != "out_of_credits" { return "billing error" }
            return creditsUnconfirmed(at: now) ? "no credits \(whenRead(at: now)), not rechecked" : "out of credits"
        case .armed: return fallbackTier == "paid" ? "credits ready" : "credits allowed"
        case .unread: return "credits not read yet"
        case .availableNotArmed: return "credits not allowed in TeamClaude"
        case .off: return allowed ? "credits off at Anthropic" : nil
        }
    }
}

/// Prepaid monthly API credit tracked by TeamClaude for an Anthropic API-key account (`accounts[].credit`).
public struct PrepaidCredit: Codable, Sendable, Hashable {
    public var source: String
    public var isEstimate: Bool
    public var currency: String
    public var exponent: Int
    public var amountMinor: Double
    public var spentMinor: Double?
    public var remainingMinor: Double?
    public var exceededMinor: Double?
    public var usedFraction: Double?
    public var cycleStart: Date?
    public var cycleEnd: Date?
    public var asOf: Date?
    public var incomplete: Bool
    public var errorMessage: String?

    public init(source: String, isEstimate: Bool, currency: String = "USD", exponent: Int = 2,
                amountMinor: Double, spentMinor: Double? = nil, remainingMinor: Double? = nil,
                exceededMinor: Double? = nil, usedFraction: Double? = nil, cycleStart: Date? = nil,
                cycleEnd: Date? = nil, asOf: Date? = nil, incomplete: Bool = false, errorMessage: String? = nil) {
        self.source = source
        self.isEstimate = isEstimate
        self.currency = currency
        self.exponent = exponent
        self.amountMinor = amountMinor
        self.spentMinor = spentMinor
        self.remainingMinor = remainingMinor
        self.exceededMinor = exceededMinor
        self.usedFraction = usedFraction
        self.cycleStart = cycleStart
        self.cycleEnd = cycleEnd
        self.asOf = asOf
        self.incomplete = incomplete
        self.errorMessage = errorMessage
    }

    private func major(_ minor: Double?) -> Double? {
        guard (0...6).contains(exponent), let minor else { return nil }
        return minor / pow(10, Double(exponent))
    }

    public var amountMajor: Double? { major(amountMinor) }
    public var spentMajor: Double? { major(spentMinor) }
    public var remainingMajor: Double? { major(remainingMinor) }
    public var exceededMajor: Double? { major(exceededMinor) }

    public var usedPercent: Double? { usedFraction.map { $0 * 100 } }

    public var isExceeded: Bool { (exceededMinor ?? 0) > 0 }

    /// Short headline for an account row, e.g. "$176 left", "~$42 left", or "$12 over".
    public var compactBalance: String {
        let prefix = isEstimate ? "~" : ""
        if let exceeded = exceededMajor, exceeded > 0 {
            return "\(prefix)\(Format.money(exceeded, currency: currency, exponent: exponent, compact: true)) over"
        }
        if let remaining = remainingMajor {
            return "\(prefix)\(Format.money(remaining, currency: currency, exponent: exponent, compact: true)) left"
        }
        return errorMessage != nil ? "err" : "—"
    }

    public var sourceLabel: String {
        source == "admin" ? "org cost report" : "proxy estimate"
    }
}

/// The proxy's own projection for one window, converted to percent.
public struct Forecast: Codable, Sendable, Hashable {
    /// Percent of the window per hour.
    public var ratePerHour: Double?
    public var reachesThresholdAt: Date?
    public var threshold: Double

    public init(ratePerHour: Double?, reachesThresholdAt: Date?, threshold: Double) {
        self.ratePerHour = ratePerHour
        self.reachesThresholdAt = reachesThresholdAt
        self.threshold = threshold
    }
}

/// One rate-limit window: a 5-hour session, the weekly limit, or a per-model weekly limit.
public struct LimitWindow: Identifiable, Codable, Sendable, Hashable {
    /// Stable key, also used in history: "5h", "7d", "7d.fable".
    public var id: String
    public var title: String
    /// Percent used, 0 to 100, or nil when the window is known but has no reading.
    public var used: Double?
    public var resetsAt: Date?
    public var duration: TimeInterval?
    public var forecast: Forecast?

    public init(id: String, title: String, used: Double?, resetsAt: Date?, duration: TimeInterval?,
                forecast: Forecast? = nil) {
        self.id = id
        self.title = title
        self.used = used
        self.resetsAt = resetsAt
        self.duration = duration
        self.forecast = forecast
    }

    public var isWeekly: Bool { duration == 7 * 86_400 }

    public var windowStart: Date? {
        guard let resetsAt, let duration else { return nil }
        return resetsAt.addingTimeInterval(-duration)
    }

    /// Share of the window already elapsed, 0 to 1.
    public func elapsed(at now: Date) -> Double? {
        guard let resetsAt, let duration, duration > 0 else { return nil }
        return min(1, max(0, 1 - resetsAt.timeIntervalSince(now) / duration))
    }
}

/// Why an account shows no 5-hour window.
public enum SessionWindowNote: Codable, Sendable, Hashable {
    /// The account is configured or reported as having no 5-hour limit.
    case noLimit
    /// The latest readings no longer carry a 5-hour window; the last one is this old.
    case notReportedSince(Date)
}

/// One banked reset, when the source lists them individually.
public struct ResetGrant: Identifiable, Codable, Sendable, Hashable {
    /// Opaque id the source redeems by. Never shown.
    public var id: String
    public var title: String?
    public var grantedAt: Date?
    public var expiresAt: Date?
    /// False while the source reports it as being redeemed or already used.
    public var available = true

    public init(id: String, title: String? = nil, grantedAt: Date? = nil, expiresAt: Date? = nil,
                available: Bool = true) {
        self.id = id
        self.title = title
        self.grantedAt = grantedAt
        self.expiresAt = expiresAt
        self.available = available
    }
}

/// Banked resets: grants that clear an account's limits before their own reset.
public struct ResetCredits: Codable, Sendable, Hashable {
    /// Banked and not expired.
    public var available: Int
    /// How many the source says can be spent right now; nil when it does not say.
    public var usableNow: Int?
    /// Of `available`, how many clear only the Fable weekly limit.
    public var fableOnly = 0
    /// The earliest expiry among them.
    public var nextExpiry: Date?
    public var seenAt: Date?
    /// Individual resets, when the source lists them; nil when only counts are known.
    public var grants: [ResetGrant]?

    public init(available: Int, usableNow: Int? = nil, fableOnly: Int = 0, nextExpiry: Date? = nil,
                seenAt: Date? = nil, grants: [ResetGrant]? = nil) {
        self.available = available
        self.usableNow = usableNow
        self.fableOnly = fableOnly
        self.nextExpiry = nextExpiry
        self.seenAt = seenAt
        self.grants = grants
    }

    enum CodingKeys: String, CodingKey {
        case available, usableNow, fableOnly, nextExpiry, seenAt, grants
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        available = try c.decode(Int.self, forKey: .available)
        usableNow = try c.decodeIfPresent(Int.self, forKey: .usableNow)
        fableOnly = try c.decodeIfPresent(Int.self, forKey: .fableOnly) ?? 0
        nextExpiry = try c.decodeIfPresent(Date.self, forKey: .nextExpiry)
        seenAt = try c.decodeIfPresent(Date.self, forKey: .seenAt)
        grants = try c.decodeIfPresent([ResetGrant].self, forKey: .grants)
    }

    /// The reset a manual redeem names: the listed one that expires first. Nil lets the source pick.
    public var nextGrant: ResetGrant? { grants?.first }
}

public struct TokenTotals: Codable, Sendable, Hashable {
    public var input: Double
    public var output: Double
    public var cacheRead: Double
    public var cacheCreation: Double

    public init(input: Double = 0, output: Double = 0, cacheRead: Double = 0, cacheCreation: Double = 0) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheCreation = cacheCreation
    }

    public var total: Double { input + output + cacheRead + cacheCreation }
}

public struct AccountSnapshot: Identifiable, Codable, Sendable, Hashable {
    /// Claude name, "codex:<name>" for a pooled Codex login, "openai" for direct Codex, or "google.<group>".
    public var id: String
    public var provider: Provider
    /// Subscription (OAuth) vs metered API-key account.
    public var kind: AccountKind = .subscription
    /// The name the source gives the account, when its id is not one to show.
    public var title: String?
    /// What the limits cover, in the source's words: the models of a Google AI quota group.
    public var covers: String?
    public var windows: [LimitWindow] = []
    public var fetchedAt: Date?
    /// Age after which a reading counts as stale; longer when usage checks are spaced out.
    public var staleAfter: TimeInterval = Levels.staleAfter
    public var error: String?
    public var warning: String?
    public var blocked = false
    public var sessionNote: SessionWindowNote?
    public var routing = false
    /// TeamClaude's switch command accepts a name, without a provider or an index.
    public var ambiguousRoute = false
    public var sessions = 0
    public var knownSessions = 0
    public var unavailable: String?
    public var status: String?
    /// Per-account weekly switch threshold override in percent (TeamClaude `accounts[].switchThreshold`).
    public var switchThreshold: Double?
    /// Per-window switch threshold overrides in percent (keyed by window id: "5h", "7d", "7d.fable", ...).
    public var windowThresholds: [String: Double] = [:]
    /// Rich paid-overage ("extra usage") state from TeamClaude.
    public var extraUsageInfo: ExtraUsage?
    public var extraUsage: Bool?
    public var spend: String?
    /// Prepaid API credit state for an Anthropic API-key account (`accounts[].credit`).
    public var credit: PrepaidCredit?
    /// Banked resets; nil when the source reports none or the account is not eligible.
    public var resets: ResetCredits?
    public var recentRequests = 0
    public var totalRequests = 0
    public var lastUsed: Date?
    public var tokens: TokenTotals?
    /// Model ids, most recent first.
    public var recentModels: [String] = []
    public var plan: String?
    /// The sign-in the account's readings depend on, when its source reports one.
    public var signIn: SignIn?

    public init(id: String, provider: Provider) {
        self.id = id
        self.provider = provider
    }

    enum CodingKeys: String, CodingKey {
        case id, provider, kind, title, covers, windows, fetchedAt, staleAfter, error, warning,
             blocked, sessionNote, routing, ambiguousRoute, sessions, knownSessions, unavailable, status,
             switchThreshold, windowThresholds, extraUsageInfo, extraUsage, spend, credit, resets,
             recentRequests, totalRequests, lastUsed, tokens, recentModels, plan, signIn
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        provider = try c.decode(Provider.self, forKey: .provider)
        kind = try c.decodeIfPresent(AccountKind.self, forKey: .kind) ?? .subscription
        title = try c.decodeIfPresent(String.self, forKey: .title)
        covers = try c.decodeIfPresent(String.self, forKey: .covers)
        windows = try c.decodeIfPresent([LimitWindow].self, forKey: .windows) ?? []
        fetchedAt = try c.decodeIfPresent(Date.self, forKey: .fetchedAt)
        staleAfter = try c.decodeIfPresent(TimeInterval.self, forKey: .staleAfter) ?? Levels.staleAfter
        error = try c.decodeIfPresent(String.self, forKey: .error)
        warning = try c.decodeIfPresent(String.self, forKey: .warning)
        blocked = try c.decodeIfPresent(Bool.self, forKey: .blocked) ?? false
        sessionNote = try c.decodeIfPresent(SessionWindowNote.self, forKey: .sessionNote)
        routing = try c.decodeIfPresent(Bool.self, forKey: .routing) ?? false
        ambiguousRoute = try c.decodeIfPresent(Bool.self, forKey: .ambiguousRoute) ?? false
        sessions = try c.decodeIfPresent(Int.self, forKey: .sessions) ?? 0
        knownSessions = try c.decodeIfPresent(Int.self, forKey: .knownSessions) ?? 0
        unavailable = try c.decodeIfPresent(String.self, forKey: .unavailable)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        switchThreshold = try c.decodeIfPresent(Double.self, forKey: .switchThreshold)
        windowThresholds = try c.decodeIfPresent([String: Double].self, forKey: .windowThresholds) ?? [:]
        extraUsageInfo = try c.decodeIfPresent(ExtraUsage.self, forKey: .extraUsageInfo)
        extraUsage = try c.decodeIfPresent(Bool.self, forKey: .extraUsage)
        spend = try c.decodeIfPresent(String.self, forKey: .spend)
        credit = try c.decodeIfPresent(PrepaidCredit.self, forKey: .credit)
        resets = try c.decodeIfPresent(ResetCredits.self, forKey: .resets)
        recentRequests = try c.decodeIfPresent(Int.self, forKey: .recentRequests) ?? 0
        totalRequests = try c.decodeIfPresent(Int.self, forKey: .totalRequests) ?? 0
        lastUsed = try c.decodeIfPresent(Date.self, forKey: .lastUsed)
        tokens = try c.decodeIfPresent(TokenTotals.self, forKey: .tokens)
        recentModels = try c.decodeIfPresent([String].self, forKey: .recentModels) ?? []
        plan = try c.decodeIfPresent(String.self, forKey: .plan)
        signIn = try c.decodeIfPresent(SignIn.self, forKey: .signIn)
    }

    public static func unavailable(_ id: String, provider: Provider, error: String) -> AccountSnapshot {
        var snapshot = AccountSnapshot(id: id, provider: provider)
        snapshot.error = error
        return snapshot
    }

    public var isApiKey: Bool { kind == .apiKey }

    public var isDirectCodex: Bool { provider == .codex && id == AccountDefaults.codexKey }
    public var isPooledCodex: Bool { provider == .codex && id.hasPrefix(AccountDefaults.codexPoolPrefix) }
    public var usesTeamClaude: Bool { provider == .claude || isPooledCodex }
    /// Reads and claims use TeamClaude's name-only control API for both Claude and pooled Codex accounts.
    public var canManageProxyResets: Bool { usesTeamClaude && !isApiKey && !ambiguousRoute }
    /// Legacy alias for Claude-only callers; pooled Codex accounts use `canManageProxyResets`.
    public var canManageClaudeResets: Bool { provider == .claude && !isApiKey && !ambiguousRoute }

    /// Only pass a name reported by the proxy to its CLI. A duplicate could move the other provider instead.
    public var switchName: String? {
        guard usesTeamClaude, !ambiguousRoute else { return nil }
        let name = isPooledCodex ? signIn?.account : id
        guard let name, !name.isEmpty, !name.hasPrefix("-") else { return nil }
        return name
    }

    public func window(_ id: String) -> LimitWindow? { windows.first { $0.id == id } }

    /// The weekly window the pace chart and menu bar use.
    public var weekly: LimitWindow? { window("7d") ?? windows.first(where: \.isWeekly) }

    /// The utilization percentage at which this account stops serving requests:
    /// TeamClaude's per-account or fleet switch threshold for pooled accounts, and 100% for direct CLIs.
    public func effectiveThreshold(proxyThreshold: Double = Levels.full) -> Double {
        usesTeamClaude ? (switchThreshold ?? proxyThreshold) : 100
    }

    /// Threshold for a specific window id (e.g. "5h", "7d", "7d.fable"), honoring per-bucket overrides.
    public func effectiveThreshold(for windowID: String, proxyThreshold: Double = Levels.full) -> Double {
        guard usesTeamClaude else { return 100 }
        return windowThresholds[windowID] ?? switchThreshold ?? proxyThreshold
    }

    /// True while TeamClaude is actively routing requests onto paid extra usage on this account.
    public var isBillingExtraUsage: Bool { extraUsageInfo?.state == .billing }

    /// True when the account is blocked by a spend cap (local `maxSpend` or upstream seat cap).
    public var isSpendCapped: Bool { unavailable == "spend-capped" || extraUsageInfo?.state == .spendCapped }

    /// True when extra usage ran out of org/account credits or hit an upstream billing error.
    public var isOutOfCredits: Bool { extraUsageInfo?.state == .outOfCredits }

    /// True when this account is armed and eligible to take paid extra-usage fallback once included quota is spent.
    public var hasPaidFallback: Bool {
        guard let info = extraUsageInfo, info.canServePaidFallback else { return false }
        if status == "error" { return false }
        if let unavailable, ["disabled", "spend-capped", "capped", "error", "entitlement", "billing", "throttled",
                                       "exhausted", "cordoned", "routing", "credential"].contains(unavailable) {
            return false
        }
        // An account past its limits serves on credits only where TeamClaude names that as its fallback.
        return unavailable != "quota" || info.active || info.fallbackTier == "paid"
    }
}

public struct ProxySnapshot: Codable, Sendable, Hashable {
    public var up = false
    public var version: String?
    public var port: Int?
    public var updateFlag = false
    public var uptime: TimeInterval?
    public var pid: Int?
    public var probeInterval: Int = 0
    public var activeSessions = 0
    public var knownSessions = 0
    public var currentAccount: String?
    /// Utilization at which TeamClaude rotates away from an account, in percent.
    public var threshold: Double = 98
    public var eventLoopLagMs: Double?
    public var eventLoopMaxLagMs: Double?
    public var stallCount = 0
    public var callbackLastSync: Date?
    public var callbackError: String?
    public var signInNeeded = 0
    /// Sign-ins of the Codex accounts TeamClaude routes to. They are apart from the Codex CLI's own login.
    public var codexSignIns: [SignIn] = []
    /// The accounts the proxy routes to, of every provider.
    public var accountCount = 0
    public var upstreamActive = 0
    public var upstreamQueued = 0
    public var tokens: TokenTotals?
    public var activeContext: Double?
    public var error: String?

    public init() {}

    enum CodingKeys: String, CodingKey {
        case up, version, port, updateFlag, uptime, pid, probeInterval, activeSessions, knownSessions,
             currentAccount, threshold, eventLoopLagMs, eventLoopMaxLagMs, stallCount, callbackLastSync,
             callbackError, signInNeeded, codexSignIns, accountCount, upstreamActive, upstreamQueued,
             tokens, activeContext, error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        up = try c.decodeIfPresent(Bool.self, forKey: .up) ?? false
        version = try c.decodeIfPresent(String.self, forKey: .version)
        port = try c.decodeIfPresent(Int.self, forKey: .port)
        updateFlag = try c.decodeIfPresent(Bool.self, forKey: .updateFlag) ?? false
        uptime = try c.decodeIfPresent(TimeInterval.self, forKey: .uptime)
        pid = try c.decodeIfPresent(Int.self, forKey: .pid)
        probeInterval = try c.decodeIfPresent(Int.self, forKey: .probeInterval) ?? 0
        activeSessions = try c.decodeIfPresent(Int.self, forKey: .activeSessions) ?? 0
        knownSessions = try c.decodeIfPresent(Int.self, forKey: .knownSessions) ?? 0
        currentAccount = try c.decodeIfPresent(String.self, forKey: .currentAccount)
        threshold = try c.decodeIfPresent(Double.self, forKey: .threshold) ?? 98
        eventLoopLagMs = try c.decodeIfPresent(Double.self, forKey: .eventLoopLagMs)
        eventLoopMaxLagMs = try c.decodeIfPresent(Double.self, forKey: .eventLoopMaxLagMs)
        stallCount = try c.decodeIfPresent(Int.self, forKey: .stallCount) ?? 0
        callbackLastSync = try c.decodeIfPresent(Date.self, forKey: .callbackLastSync)
        callbackError = try c.decodeIfPresent(String.self, forKey: .callbackError)
        signInNeeded = try c.decodeIfPresent(Int.self, forKey: .signInNeeded) ?? 0
        codexSignIns = try c.decodeIfPresent([SignIn].self, forKey: .codexSignIns) ?? []
        accountCount = try c.decodeIfPresent(Int.self, forKey: .accountCount) ?? 0
        upstreamActive = try c.decodeIfPresent(Int.self, forKey: .upstreamActive) ?? 0
        upstreamQueued = try c.decodeIfPresent(Int.self, forKey: .upstreamQueued) ?? 0
        tokens = try c.decodeIfPresent(TokenTotals.self, forKey: .tokens)
        activeContext = try c.decodeIfPresent(Double.self, forKey: .activeContext)
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }

    public static func down(_ error: String?) -> ProxySnapshot {
        var proxy = ProxySnapshot()
        proxy.error = error
        return proxy
    }
}
