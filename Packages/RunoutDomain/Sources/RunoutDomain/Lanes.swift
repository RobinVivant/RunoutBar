import Foundation

/// One fungible quota tank that work draws from: either a pooled proxy lane (such as Anthropic
/// accounts rotated by TeamClaude) or a direct CLI quota bucket (Codex or a Google AI group).
public struct CapacityLane: Identifiable, Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        case pooled(proxy: String, switchThreshold: Double)
        case direct(source: String)

        public var isPooled: Bool {
            if case .pooled = self { return true }
            return false
        }
    }

    public var id: String
    public var provider: Provider
    public var title: String
    public var kind: Kind
    public var accounts: [AccountSnapshot]
    public var threshold: Double

    public init(id: String, provider: Provider, title: String, kind: Kind,
                accounts: [AccountSnapshot], threshold: Double) {
        self.id = id
        self.provider = provider
        self.title = title
        self.kind = kind
        self.accounts = accounts
        self.threshold = threshold
    }

    /// TeamClaude rotates Claude and Codex independently. Each direct CLI bucket has its own lane.
    public static func build(accounts: [AccountSnapshot], proxyThreshold: Double = Levels.full,
                             label: (AccountSnapshot) -> String) -> [CapacityLane] {
        var lanes: [CapacityLane] = []
        var insertedPools = Set<Provider>()
        for account in accounts where !account.isApiKey {
            if account.usesTeamClaude {
                let provider = account.provider
                guard insertedPools.insert(provider).inserted else { continue }
                lanes.append(CapacityLane(
                    id: provider.rawValue,
                    provider: provider,
                    title: provider == .codex ? "Codex" : "Claude",
                    kind: .pooled(proxy: "TeamClaude", switchThreshold: proxyThreshold),
                    accounts: accounts.filter { $0.provider == provider && $0.usesTeamClaude && !$0.isApiKey },
                    threshold: proxyThreshold
                ))
            } else {
                lanes.append(CapacityLane(
                    id: account.id,
                    provider: account.provider,
                    title: label(account),
                    kind: .direct(source: account.provider == .codex ? "Codex CLI" : "Antigravity CLI"),
                    accounts: [account],
                    threshold: 100
                ))
            }
        }
        return lanes
    }

    /// Mean percentage of weekly capacity remaining across every account in this lane.
    /// Returns nil when any account is stale or lacks a weekly reading; returns 0 when all are at or past
    /// their switch thresholds.
    public func weeklyLeft(at now: Date) -> Double? {
        guard !accounts.isEmpty else { return nil }
        var pairs: [(used: Double, limit: Double)] = []
        for account in accounts {
            guard !account.isStale(at: now), let weekly = account.weekly, let used = weekly.used else { return nil }
            pairs.append((used, account.effectiveThreshold(for: weekly.id, proxyThreshold: threshold)))
        }
        if pairs.allSatisfy({ $0.used >= $0.limit }) { return 0 }
        return pairs.map { max(0, 100 - $0.used) }.reduce(0, +) / Double(pairs.count)
    }

    public func weeklyUsed(at now: Date) -> Double? {
        weeklyLeft(at: now).map { 100 - $0 }
    }

    /// Fresh accounts in this lane not yet at their switch threshold.
    public func openAccountsCount(at now: Date) -> Int {
        accounts.count { canServe($0, at: now) }
    }

    /// True when this is a pooled lane and another fresh account besides `accountID` still has headroom.
    public func hasHeadroom(excluding accountID: String, at now: Date) -> Bool {
        guard kind.isPooled else { return false }
        return accounts.contains { $0.id != accountID && canServe($0, at: now) }
    }

    private func canServe(_ account: AccountSnapshot, at now: Date) -> Bool {
        guard !account.blocked, account.status != "error", account.unavailable == nil,
              let tier = account.tier(at: now, full: account.effectiveThreshold(proxyThreshold: threshold))
        else { return false }
        return tier != .full
    }

    public func isExhausted(at now: Date) -> Bool {
        !accounts.isEmpty && accounts.allSatisfy {
            $0.tier(at: now, full: $0.effectiveThreshold(proxyThreshold: threshold)) == .full
        }
    }

    public var bankedResets: Int {
        accounts.reduce(0) { $0 + ($1.resets?.available ?? 0) }
    }

    /// Accounts in this lane actively billing on paid extra usage.
    public var billingAccounts: [AccountSnapshot] {
        accounts.filter(\.isBillingExtraUsage)
    }

    /// Accounts in this lane armed and eligible to take paid extra-usage fallback past 100%.
    public var paidFallbackAccounts: [AccountSnapshot] {
        accounts.filter(\.hasPaidFallback)
    }

    /// What keeps a pool going once its accounts have reached their switch thresholds.
    public enum Reserve: Sendable, Hashable {
        /// Serving on paid credits now. This can start before every account is at its limit.
        case billing
        /// The next request goes on paid credits.
        case credits
        /// TeamClaude tries paid credits next, without having read whether there are any.
        case unreadCredits
        /// An account past its switch threshold still has included quota, which TeamClaude uses up first.
        case includedQuota
    }

    /// The reserve TeamClaude draws on, by its own word on each account (`onExtraUsage`, `fallbackTier`);
    /// nil while an account is below its limit and none bills, or when nothing is left. It lists every
    /// account the reserve can come from: TeamClaude does not say which of several it takes next.
    public func reserve(at now: Date) -> (kind: Reserve, accounts: [AccountSnapshot])? {
        let fresh = accounts.filter { !$0.isStale(at: now) }
        func on(_ tier: String) -> [AccountSnapshot] { fresh.filter { $0.extraUsageInfo?.fallbackTier == tier } }
        let billing = fresh.filter(\.isBillingExtraUsage)
        if !billing.isEmpty { return (.billing, billing) }
        guard isExhausted(at: now) else { return nil }
        let included = on("free")
        if !included.isEmpty { return (.includedQuota, included) }
        let paid = on("paid").filter { $0.hasPaidFallback || $0.extraUsageInfo?.state == .unread }
        if paid.isEmpty { return nil }
        return (paid.contains(where: \.hasPaidFallback) ? .credits : .unreadCredits, paid)
    }

    /// The accounts of a reserve for a sentence: "A and B" while they bill, "A or B" for what comes next. An
    /// account whose credits nobody has read is marked beside one whose credits are known.
    public static func names(of reserve: (kind: Reserve, accounts: [AccountSnapshot]),
                             label: (AccountSnapshot) -> String) -> String {
        reserve.accounts.map {
            let unread = reserve.kind == .credits && $0.extraUsageInfo?.state == .unread
            return label($0) + (unread ? " (not read yet)" : "")
        }.joined(separator: reserve.kind == .billing ? " and " : " or ")
    }

    /// The one account whose paid credits carry this lane, now or from the next request on; nil when it
    /// could be one of several, whose amounts would mislead.
    public func creditsAccount(at now: Date) -> AccountSnapshot? {
        guard let reserve = reserve(at: now), reserve.kind == .billing || reserve.kind == .credits,
              reserve.accounts.count == 1 else { return nil }
        return reserve.accounts.first
    }

    /// Why no credits carry an exhausted lane although an account may have some; nil when that is not so.
    public func creditsObstacle(at now: Date, label: (AccountSnapshot) -> String) -> (account: AccountSnapshot, text: String)? {
        guard isExhausted(at: now), reserve(at: now) == nil else { return nil }
        if let account = unconfiguredCreditAccounts.first(where: { !$0.isStale(at: now) }) {
            return (account, "\(label(account)) has credits, but TeamClaude is not allowed to use them.")
        }
        if let account = accounts.first(where: \.isSpendCapped), let credits = account.extraUsageInfo {
            return (account, "\(label(account)) reached its credits cap (\(credits.spendText(at: now))).")
        }
        if let account = accounts.first(where: { $0.extraUsageInfo?.creditsUnconfirmed(at: now) == true }),
           let credits = account.extraUsageInfo {
            return (account, "\(label(account)) had no credits \(credits.whenRead(at: now)). "
                    + "TeamClaude has not read them again since.")
        }
        return nil
    }

    /// Accounts in this lane with extra usage enabled upstream, but not opted in on TeamClaude.
    public var unconfiguredCreditAccounts: [AccountSnapshot] {
        accounts.filter { $0.extraUsageInfo?.state == .availableNotArmed }
    }
}

/// Work-week run-out status for one capacity lane.
public struct LaneRunOut: Identifiable, Sendable, Hashable {
    public var id: String { lane.id }
    public var lane: CapacityLane
    public var runOut: PoolRunOut?
    public var weeklyLeft: Double?
    public var openAccounts: Int
    public var bankedResets: Int

    public init(lane: CapacityLane, runOut: PoolRunOut?, weeklyLeft: Double?,
                openAccounts: Int, bankedResets: Int) {
        self.lane = lane
        self.runOut = runOut
        self.weeklyLeft = weeklyLeft
        self.openAccounts = openAccounts
        self.bankedResets = bankedResets
    }
}

/// Cross-provider work-week summary: per-lane projections plus the bottleneck lane.
public struct GlobalRunOut: Sendable, Hashable {
    public var lanes: [LaneRunOut]
    public var target: Date?
    public var bottleneck: LaneRunOut?
    /// Lanes that run out before the target, the critical ones included.
    public var shortCount: Int
    public var criticalCount: Int { lanes.count { $0.runOut?.state == .critical } }
    public var state: PoolRunOut.State

    public init(lanes: [LaneRunOut], target: Date?, bottleneck: LaneRunOut?,
                shortCount: Int, state: PoolRunOut.State) {
        self.lanes = lanes
        self.target = target
        self.bottleneck = bottleneck
        self.shortCount = shortCount
        self.state = state
    }

    public static func make(lanes: [CapacityLane], history: History, now: Date, week: WorkWeek,
                            calendar: Calendar = .current) -> GlobalRunOut {
        let target = week.weekEnd(after: now, calendar: calendar)
        let entries = lanes.map { lane in
            LaneRunOut(
                lane: lane,
                runOut: PoolRunOut.make(lane: lane, history: history, now: now, week: week, calendar: calendar),
                weeklyLeft: lane.weeklyLeft(at: now),
                openAccounts: lane.openAccountsCount(at: now),
                bankedResets: lane.bankedResets
            )
        }
        let shortOrCritical = entries.filter { entry in
            guard let state = entry.runOut?.state else { return false }
            return state == .short || state == .critical
        }
        let bottleneck = shortOrCritical.min { a, b in
            let sa = a.runOut?.state == .critical ? 0 : 1
            let sb = b.runOut?.state == .critical ? 0 : 1
            if sa != sb { return sa < sb }
            return (a.runOut?.at ?? .distantFuture) < (b.runOut?.at ?? .distantFuture)
        }
        let state: PoolRunOut.State
        if shortOrCritical.contains(where: { $0.runOut?.state == .critical }) {
            state = .critical
        } else if !shortOrCritical.isEmpty {
            state = .short
        } else if entries.contains(where: { $0.runOut?.state == .lasts }) {
            state = .lasts
        } else {
            state = .idle
        }
        return GlobalRunOut(lanes: entries, target: target, bottleneck: bottleneck,
                            shortCount: shortOrCritical.count, state: state)
    }
}
