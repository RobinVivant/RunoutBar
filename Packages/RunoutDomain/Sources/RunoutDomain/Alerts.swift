import Foundation

public struct Notice: Codable, Sendable, Hashable {
    public enum Category: String, Codable, Sendable, Hashable {
        case quotaTier
        case poolExhausted
        case extraUsage
        case signIn
        case proxyHealth
        case update
        case runway
        case lowRemaining
        case bankedResetExpiry
        case subscription
        case underUtilization
        case prepaidCredit
    }

    public enum Interruption: String, Codable, Sendable, Hashable {
        case passive
        case active
        case timeSensitive

        public var apnsValue: String {
            switch self {
            case .passive: return "passive"
            case .active: return "active"
            case .timeSensitive: return "time-sensitive"
            }
        }
    }

    public var title: String
    public var body: String
    /// The id of the sign-in the notice is about, which a click on it opens.
    public var signIn: String?
    public var category: Category
    public var interruption: Interruption
    public var accountID: String?

    public init(title: String, body: String, signIn: String? = nil,
                category: Category = .quotaTier, interruption: Interruption = .active,
                accountID: String? = nil) {
        self.title = title
        self.body = body
        self.signIn = signIn
        self.category = category
        self.interruption = interruption
        self.accountID = accountID
    }
}

/// What the last evaluation saw, so only changes notify.
public struct AlertState: Codable, Sendable, Hashable {
    public var tiers: [String: Tier] = [:]
    public var exhausted = false
    public var codexExhausted: Bool?
    public var proxyUp: Bool?
    /// Consecutive failed status reads; one alone is not an outage.
    public var proxyFailures: Int?
    public var announcedUpdate: String?
    /// Set once a release check has succeeded, so the first one only records.
    public var updateChecked: Bool?
    /// The stage each sign-in was last announced at, by sign-in id.
    public var signIns: [String: SignIn.Stage]?
    /// Claude accounts actively billing on paid extra usage at the last check.
    public var billingAccounts: Set<String>?
    /// Claude accounts blocked by an extra-usage spend cap at the last check.
    public var spendCappedAccounts: Set<String>?
    /// Claude accounts whose extra-usage credits ran empty or hit a billing error at the last check.
    public var outOfCreditsAccounts: Set<String>?

    // Extended companion & expiry alert tracking (nil in legacy alerts.json).
    public var runwayStates: [String: PoolRunOut.State]?
    public var lowRemainingNotified: [String: Double]?
    public var resetExpiryStages: [String: Int]?
    public var subscriptionNotified: [String: Int]?
    public var underUtilizedNotified: [String: Double]?
    public var prepaidCreditStages: [String: Int]?
    public var prepaidCycleStages: [String: Int]?

    public init() {}

    enum CodingKeys: String, CodingKey {
        case tiers, exhausted, codexExhausted, proxyUp, proxyFailures, announcedUpdate, updateChecked, signIns,
             billingAccounts, spendCappedAccounts, outOfCreditsAccounts,
             runwayStates, lowRemainingNotified, resetExpiryStages, subscriptionNotified,
             underUtilizedNotified, prepaidCreditStages, prepaidCycleStages
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tiers = try c.decodeIfPresent([String: Tier].self, forKey: .tiers) ?? [:]
        exhausted = try c.decodeIfPresent(Bool.self, forKey: .exhausted) ?? false
        codexExhausted = try c.decodeIfPresent(Bool.self, forKey: .codexExhausted)
        proxyUp = try c.decodeIfPresent(Bool.self, forKey: .proxyUp)
        proxyFailures = try c.decodeIfPresent(Int.self, forKey: .proxyFailures)
        announcedUpdate = try c.decodeIfPresent(String.self, forKey: .announcedUpdate)
        updateChecked = try c.decodeIfPresent(Bool.self, forKey: .updateChecked)
        signIns = try c.decodeIfPresent([String: SignIn.Stage].self, forKey: .signIns)
        billingAccounts = try c.decodeIfPresent(Set<String>.self, forKey: .billingAccounts)
        spendCappedAccounts = try c.decodeIfPresent(Set<String>.self, forKey: .spendCappedAccounts)
        outOfCreditsAccounts = try c.decodeIfPresent(Set<String>.self, forKey: .outOfCreditsAccounts)
        runwayStates = try c.decodeIfPresent([String: PoolRunOut.State].self, forKey: .runwayStates)
        lowRemainingNotified = try c.decodeIfPresent([String: Double].self, forKey: .lowRemainingNotified)
        resetExpiryStages = try c.decodeIfPresent([String: Int].self, forKey: .resetExpiryStages)
        subscriptionNotified = try c.decodeIfPresent([String: Int].self, forKey: .subscriptionNotified)
        underUtilizedNotified = try c.decodeIfPresent([String: Double].self, forKey: .underUtilizedNotified)
        prepaidCreditStages = try c.decodeIfPresent([String: Int].self, forKey: .prepaidCreditStages)
        prepaidCycleStages = try c.decodeIfPresent([String: Int].self, forKey: .prepaidCycleStages)
    }
}

public enum Alerts {
    /// Compare with the previous state. With no previous state, record only.
    /// `proxyRestarting` is true while the app itself restarts the proxy, which is not an outage.
    /// When `preferences` is non-nil, extended categories (runway, low remaining %, banked reset expiry,
    /// subscriptions, under-utilization, and prepaid credits) are evaluated too.
    public static func evaluate(accounts: [AccountSnapshot], signIns: [SignIn] = [], proxyUp: Bool,
                                proxyRestarting: Bool = false,
                                latestTeamClaude: String?, installedTeamClaude: String?, previous: AlertState?,
                                now: Date, label: (String) -> String, threshold: Double = Levels.full,
                                globalRunOut: GlobalRunOut? = nil,
                                subscriptions: [String: SubscriptionRecord] = [:],
                                preferences: AlertPreferences? = nil)
        -> (state: AlertState, notices: [Notice]) {
        var state = previous ?? AlertState()
        var notices: [Notice] = []
        let first = previous == nil

        for account in accounts where !account.isApiKey {
            let limit = account.effectiveThreshold(proxyThreshold: threshold)
            guard let tier = account.tier(at: now, full: limit) else { continue }
            let old = state.tiers[account.id]
            state.tiers[account.id] = tier
            guard !first, let old, old != tier, let top = account.peakWindow else { continue }
            let name = label(account.id)
            switch (old, tier) {
            case (_, .full):
                let reset = top.resetsAt.map { " Resets \(Format.dayTime($0))." } ?? ""
                notices.append(Notice(title: name, body: "\(top.title) limit reached.\(reset)",
                                      category: .quotaTier, interruption: .active, accountID: account.id))
            case (.ok, .high):
                notices.append(Notice(title: name, body: "\(top.title) limit at \(Int((top.used ?? 0).rounded()))%.",
                                      category: .quotaTier, interruption: .active, accountID: account.id))
            case (.full, .ok):
                notices.append(Notice(title: name, body: "Limit reset. Available again.",
                                      category: .quotaTier, interruption: .passive, accountID: account.id))
            case (.full, .high):
                let prefix = account.usesTeamClaude ? "Back in rotation." : "Available again."
                notices.append(Notice(title: name,
                                      body: "\(prefix) \(top.title) at \(Int((top.used ?? 0).rounded()))%.",
                                      category: .quotaTier, interruption: .passive, accountID: account.id))
            default:
                break
            }
        }

        // Only a complete set of readings can change the verdict; a stale account is not news.
        let claudeSubs = accounts.filter { $0.provider == .claude && !$0.isApiKey }
        let claudeTiers = claudeSubs.map { $0.tier(at: now, full: $0.effectiveThreshold(proxyThreshold: threshold)) }
        if !claudeTiers.isEmpty, claudeTiers.allSatisfy({ $0 != nil }) {
            let exhausted = claudeTiers.allSatisfy { $0 == .full }
            if !first, exhausted, !state.exhausted {
                let pool = CapacityLane.build(accounts: claudeSubs, proxyThreshold: threshold) { $0.id }.first
                let reserve = proxyUp ? pool?.reserve(at: now) : nil
                let name = reserve.map { $0.accounts.map { label($0.id) }.joined(separator: " or ") } ?? ""
                let title: String, body: String
                switch reserve?.kind {
                case .billing:
                    title = "Included Claude quota spent"
                    body = "Running on the paid extra usage of \(name)."
                case .credits:
                    title = "Included Claude quota spent"
                    body = "The next requests go on the paid extra usage of \(name)."
                case .unreadCredits:
                    title = "Included Claude quota spent"
                    body = "TeamClaude tries the credits of \(name) next; it has not read them yet."
                case .includedQuota:
                    title = "Claude nearly spent"
                    body = "Every account is past its switch threshold; \(name) still has included quota."
                case nil:
                    title = "No Claude capacity left"
                    body = "Every Claude account is past its limit."
                }
                notices.append(Notice(title: title, body: body, category: .poolExhausted,
                                      interruption: reserve?.kind == .includedQuota ? .active : .timeSensitive))
            }
            state.exhausted = exhausted
        }

        if proxyUp {
            let codex = accounts.filter(\.isPooledCodex)
            let tiers = codex.map { $0.tier(at: now, full: $0.effectiveThreshold(proxyThreshold: threshold)) }
            if tiers.isEmpty {
                state.codexExhausted = nil
            } else if tiers.allSatisfy({ $0 != nil }) {
                let exhausted = tiers.allSatisfy { $0 == .full }
                if exhausted, state.codexExhausted == false {
                    notices.append(Notice(title: "No Codex capacity left",
                                          body: "Every pooled Codex subscription is at its switch threshold.",
                                          category: .poolExhausted, interruption: .timeSensitive))
                }
                state.codexExhausted = exhausted
            }
        }

        // Extra-usage billing and spend-cap transitions on fresh Claude accounts.
        let freshClaude = claudeSubs.filter { !$0.isStale(at: now) }
        if !freshClaude.isEmpty {
            let activeIDs = Set(claudeSubs.map(\.id))
            let hadBillingBaseline = state.billingAccounts != nil
            var billing = (state.billingAccounts ?? []).intersection(activeIDs)
            let hadCapBaseline = state.spendCappedAccounts != nil
            var capped = (state.spendCappedAccounts ?? []).intersection(activeIDs)
            let hadCreditsBaseline = state.outOfCreditsAccounts != nil
            var outOfCredits = (state.outOfCreditsAccounts ?? []).intersection(activeIDs)
            for account in freshClaude {
                let name = label(account.id)
                let spendNote = account.extraUsageInfo?.compactSpendSummary.map { " (\($0))" } ?? ""
                let nowBilling = account.isBillingExtraUsage
                let wasBilling = billing.contains(account.id)
                let nowCapped = account.isSpendCapped
                    && (account.extraUsageInfo?.hasSpend == true || account.unavailable == "spend-capped")
                let wasCapped = capped.contains(account.id)
                let nowOutOfCredits = account.isOutOfCredits
                let wasOutOfCredits = outOfCredits.contains(account.id)
                let stillFull = account.tier(at: now, full: account.effectiveThreshold(proxyThreshold: threshold)) == .full

                if nowBilling {
                    billing.insert(account.id)
                    if !first, hadBillingBaseline, !wasBilling {
                        notices.append(Notice(title: "\(name) — extra usage billing",
                                              body: (state.exhausted ? "Included Claude quota is spent; now billing"
                                                  : "Now billing") + " extra usage\(spendNote).",
                                              category: .extraUsage, interruption: .timeSensitive, accountID: account.id))
                    }
                } else {
                    billing.remove(account.id)
                    if !first, hadBillingBaseline, wasBilling, !nowCapped, !nowOutOfCredits {
                        let title = stillFull ? "\(name) — extra usage billing stopped"
                            : "\(name) — back on included quota"
                        notices.append(Notice(title: title,
                                              body: "Extra usage billing stopped\(spendNote).",
                                              category: .extraUsage, interruption: .passive, accountID: account.id))
                    }
                }

                if nowCapped {
                    capped.insert(account.id)
                    if !first, hadCapBaseline, !wasCapped {
                        notices.append(Notice(title: "\(name) — spend cap reached",
                                              body: "Monthly extra-usage spend cap reached\(spendNote).",
                                              category: .extraUsage, interruption: .timeSensitive, accountID: account.id))
                    }
                } else {
                    capped.remove(account.id)
                }

                let unconfirmed = account.extraUsageInfo?.creditsUnconfirmed(at: now) == true
                if unconfirmed, account.extraUsageInfo?.isAged(at: now) == true || !(wasBilling || wasOutOfCredits) {
                    // An old answer is not news, and neither is an undated one unless billing was seen to end.
                    // It does not end an announced state either.
                } else if nowOutOfCredits {
                    outOfCredits.insert(account.id)
                    if !first, hadCreditsBaseline, !wasOutOfCredits {
                        let billingErr = account.extraUsageInfo?.billingUnavailable == true
                            && account.extraUsageInfo?.disabledReason != "out_of_credits"
                        let title = billingErr ? "\(name) — extra usage billing error"
                            : "\(name) — extra usage out of credits"
                        let body = billingErr
                            ? "Anthropic returned a billing error\(spendNote); paid fallback is paused."
                            : unconfirmed
                            ? "TeamClaude found no extra-usage credits when it last read them\(spendNote)."
                            : "Org or account extra-usage credits are empty\(spendNote); only included quota is served."
                        notices.append(Notice(title: title, body: body,
                                              category: .extraUsage, interruption: .timeSensitive, accountID: account.id))
                    }
                } else {
                    outOfCredits.remove(account.id)
                }
            }
            state.billingAccounts = billing
            state.spendCappedAccounts = capped
            state.outOfCreditsAccounts = outOfCredits
        }

        // A sign-in is announced once per stage as it nears its end. A state saved before sign-ins were
        // tracked has no record, so what is already due is announced then.
        // A read that could not list the sign-ins says nothing about them: their record stays, so an outage
        // or a launch ahead of the proxy does not announce them again. Only a proxy that answers lists
        // its sign-ins in full, and one it no longer lists is forgotten.
        var stages = state.signIns ?? [:]
        if proxyUp {
            let local = [SignIn.Holder.codex, .google].map { "\($0.rawValue):" }
            stages = stages.filter { entry in local.contains { entry.key.hasPrefix($0) } }
        }
        for signIn in signIns {
            let stage = signIn.stage(at: now)
            let old = state.signIns?[signIn.id] ?? .ok
            stages[signIn.id] = stage
            guard !first, stage > old else { continue }
            let interruption: Notice.Interruption = stage == .lapsed ? .timeSensitive : .active
            let acctID = signIn.accountID(in: accounts)
            notices.append(Notice(title: signInTitle(signIn, accounts: accounts, label: label), body: signInBody(signIn, now: now),
                                  signIn: signIn.id, category: .signIn, interruption: interruption,
                                  accountID: acctID))
        }
        state.signIns = stages

        if !proxyRestarting {
            if proxyUp {
                if !first, state.proxyUp == false {
                    notices.append(Notice(title: "TeamClaude proxy", body: "Responding again.",
                                          category: .proxyHealth, interruption: .passive))
                }
                state.proxyUp = true
                state.proxyFailures = nil
            } else {
                let failures = (state.proxyFailures ?? 0) + 1
                state.proxyFailures = failures
                if failures >= 2 || state.proxyUp == nil {
                    if !first, state.proxyUp == true {
                        notices.append(Notice(title: "TeamClaude proxy", body: "Not responding.",
                                              category: .proxyHealth, interruption: .timeSensitive))
                    }
                    state.proxyUp = false
                }
            }
        }

        if let latest = latestTeamClaude {
            let baseline = state.updateChecked != true
            state.updateChecked = true
            if let installed = installedTeamClaude, SemVer.isNewer(latest, than: installed),
               state.announcedUpdate != latest {
                if !first, !baseline {
                    notices.append(Notice(title: "TeamClaude \(latest) available",
                                          body: "You have \(installed). Update from the Sources tab.",
                                          category: .update, interruption: .passive))
                }
                state.announcedUpdate = latest
            }
        }

        if let preferences {
            evaluateExtended(
                accounts: accounts,
                globalRunOut: globalRunOut,
                subscriptions: subscriptions,
                preferences: preferences,
                first: first,
                now: now,
                label: label,
                state: &state,
                notices: &notices
            )
        }

        return (state, notices)
    }

    private static func evaluateExtended(
        accounts: [AccountSnapshot],
        globalRunOut: GlobalRunOut?,
        subscriptions: [String: SubscriptionRecord],
        preferences: AlertPreferences,
        first: Bool,
        now: Date,
        label: (String) -> String,
        state: inout AlertState,
        notices: inout [Notice]
    ) {
        if let globalRunOut {
            evaluateRunway(globalRunOut, first: first, now: now, state: &state, notices: &notices)
            if let threshold = preferences.lowRemainingThreshold {
                evaluateLowRemaining(globalRunOut, threshold: threshold, first: first, state: &state, notices: &notices)
            }
        }
        evaluateBankedResetExpiry(accounts: accounts, first: first, now: now, label: label,
                                  state: &state, notices: &notices)
        evaluateSubscriptions(subscriptions, first: first, now: now, label: label,
                              state: &state, notices: &notices)
        evaluateUnderUtilization(accounts: accounts, preferences: preferences, first: first,
                                 now: now, label: label, state: &state, notices: &notices)
        evaluatePrepaidCredit(accounts: accounts, first: first, now: now, label: label,
                              state: &state, notices: &notices)
    }

    private static func evaluateRunway(_ global: GlobalRunOut, first: Bool, now: Date,
                                       state: inout AlertState, notices: inout [Notice]) {
        let hadBaseline = state.runwayStates != nil
        var nextStates: [String: PoolRunOut.State] = [:]
        for entry in global.lanes {
            guard let newState = entry.runOut?.state else {
                if let prev = state.runwayStates?[entry.id] { nextStates[entry.id] = prev }
                continue
            }
            // A spent pool with a reserve is not out. It is announced if the reserve ends while it is still spent.
            if newState == .critical, let at = entry.runOut?.at, at <= now, entry.lane.reserve(at: now) != nil {
                nextStates[entry.id] = min(state.runwayStates?[entry.id] ?? .short, .short)
                continue
            }
            nextStates[entry.id] = newState
            guard !first, hadBaseline, let oldState = state.runwayStates?[entry.id],
                  newState > oldState, newState == .short || newState == .critical else {
                continue
            }
            let title = entry.lane.title
            let accountID = entry.lane.accounts.first?.id
            if newState == .critical {
                let when = entry.runOut?.at.map { $0 <= now ? "out now" : "runs out \(Format.dayTime($0))" } ?? "critical"
                notices.append(Notice(
                    title: "\(title) runway critical",
                    body: "\(title) \(when), before the work week ends.",
                    category: .runway,
                    interruption: .timeSensitive,
                    accountID: accountID
                ))
            } else {
                let when = entry.runOut?.at.map { "Projected out \(Format.dayTime($0))" } ?? "Short of work-week target"
                let ratio = entry.runOut?.paceRatio.map { String(format: " (%.1f× pace)", $0) } ?? ""
                notices.append(Notice(
                    title: "\(title) running short",
                    body: "\(when)\(ratio).",
                    category: .runway,
                    interruption: .active,
                    accountID: accountID
                ))
            }
        }
        state.runwayStates = nextStates
    }

    private static func evaluateLowRemaining(_ global: GlobalRunOut, threshold: Double, first: Bool,
                                             state: inout AlertState, notices: inout [Notice]) {
        let hadBaseline = state.lowRemainingNotified != nil
        var tracked = state.lowRemainingNotified ?? [:]
        let activeIDs = Set(global.lanes.map(\.id))
        tracked = tracked.filter { activeIDs.contains($0.key) }

        for entry in global.lanes {
            guard let left = entry.weeklyLeft else { continue }
            let resetEpoch = (entry.lane.accounts.compactMap { $0.weekly?.resetsAt?.timeIntervalSince1970 }.min() ?? 0)
                .rounded()
            if left > threshold + 5 {
                tracked.removeValue(forKey: entry.id)
                continue
            }
            if let notifiedEpoch = tracked[entry.id], abs(notifiedEpoch - resetEpoch) < 3600 {
                continue
            }
            if left <= threshold {
                tracked[entry.id] = resetEpoch
                guard !first, hadBaseline else { continue }
                let acctID = entry.lane.accounts.first?.id
                notices.append(Notice(
                    title: "\(entry.lane.title) low quota",
                    body: "Only \(Int(left.rounded()))% weekly capacity left.",
                    category: .lowRemaining,
                    interruption: .active,
                    accountID: acctID
                ))
            }
        }
        state.lowRemainingNotified = tracked
    }

    private static func evaluateBankedResetExpiry(accounts: [AccountSnapshot], first: Bool, now: Date,
                                                  label: (String) -> String,
                                                  state: inout AlertState, notices: inout [Notice]) {
        let hadBaseline = state.resetExpiryStages != nil
        var nextStages: [String: Int] = [:]
        for account in accounts {
            guard let resets = account.resets, resets.available > 0 else { continue }
            let items: [(key: String, title: String, expiry: Date)]
            if let grants = resets.grants, !grants.isEmpty {
                items = grants.compactMap { grant in
                    guard grant.available, let expiry = grant.expiresAt else { return nil }
                    return ("\(account.id):\(grant.id)", grant.title ?? "Banked reset", expiry)
                }
            } else if let expiry = resets.nextExpiry {
                items = [("\(account.id):next:\(Int(expiry.timeIntervalSince1970))", "Banked reset", expiry)]
            } else {
                items = []
            }
            for item in items {
                let left = item.expiry.timeIntervalSince(now)
                let stage: Int
                if left <= 0 {
                    stage = 3
                } else if left <= 86_400 {
                    stage = 2
                } else if left <= 7 * 86_400 {
                    stage = 1
                } else {
                    stage = 0
                }
                nextStages[item.key] = stage
                let oldStage = state.resetExpiryStages?[item.key] ?? 0
                guard !first, hadBaseline, stage > oldStage, stage > 0 else { continue }
                let name = label(account.id)
                let body: String
                switch stage {
                case 3: body = "\(item.title) expired unused."
                case 2: body = "\(item.title) expires in \(Format.duration(left)) (\(Format.dayTime(item.expiry)))."
                default: body = "\(item.title) expires \(Format.day(item.expiry)) (in \(Format.duration(left)))."
                }
                notices.append(Notice(
                    title: "\(name) — banked reset expiring",
                    body: body,
                    category: .bankedResetExpiry,
                    interruption: stage >= 2 ? .active : .passive,
                    accountID: account.id
                ))
            }
        }
        state.resetExpiryStages = nextStages
    }

    private static func evaluateSubscriptions(_ subscriptions: [String: SubscriptionRecord], first: Bool, now: Date,
                                              label: (String) -> String,
                                              state: inout AlertState, notices: inout [Notice]) {
        let hadBaseline = state.subscriptionNotified != nil
        var nextNotified: [String: Int] = [:]

        for record in subscriptions.values {
            guard let target = record.effectiveDate else { continue }
            let key = "\(record.id):\(Int(target.timeIntervalSince1970))"
            let daysLeft = target.timeIntervalSince(now) / 86_400
            let thresholds = Array(Set(record.notifyDaysBefore.filter { $0 > 0 } + [0])).sorted(by: >)
            var matchedThreshold: Int?
            for threshold in thresholds where daysLeft <= Double(threshold) {
                matchedThreshold = threshold
            }
            guard let matched = matchedThreshold else { continue }
            nextNotified[key] = matched
            let previousSmallest = state.subscriptionNotified?[key]
            let isNewerStep = previousSmallest.map { matched < $0 } ?? true
            guard !first, hadBaseline, isNewerStep else { continue }

            let accountLabel = label(record.id)
            let plan = record.planName.map { "\($0) " } ?? ""
            let price = record.formattedPrice.map { " (\($0))" } ?? ""
            let verb: String
            switch record.status {
            case .active: verb = "renews"
            case .canceling: verb = "cancels"
            case .trial: verb = "trial ends"
            }
            let timing = daysLeft <= 0 ? "today (\(Format.day(target)))" : "in \(Format.duration(target.timeIntervalSince(now))) (\(Format.day(target)))"
            let urgent = matched <= 1 && (record.status == .canceling || record.status == .trial)
            notices.append(Notice(
                title: "\(accountLabel) — subscription \(verb)",
                body: "\(plan)\(verb) \(timing)\(price).",
                category: .subscription,
                interruption: urgent ? .timeSensitive : .active,
                accountID: record.id
            ))
        }
        state.subscriptionNotified = nextNotified
    }

    private static func evaluateUnderUtilization(accounts: [AccountSnapshot], preferences: AlertPreferences,
                                                 first: Bool, now: Date, label: (String) -> String,
                                                 state: inout AlertState, notices: inout [Notice]) {
        let hadBaseline = state.underUtilizedNotified != nil
        var notified = state.underUtilizedNotified ?? [:]
        let activeIDs = Set(accounts.map(\.id))
        notified = notified.filter { activeIDs.contains($0.key) }

        let windowSec = max(3600, preferences.underUtilizationWindowHours * 3600)
        let maxUsed = preferences.underUtilizationMaxUsedPercent

        for account in accounts where !account.isApiKey && !account.isStale(at: now) {
            guard let weekly = account.weekly, let used = weekly.used, let reset = weekly.resetsAt else { continue }
            let left = reset.timeIntervalSince(now)
            let resetEpoch = reset.timeIntervalSince1970.rounded()
            if left <= 0 || left > windowSec {
                if let oldEpoch = notified[account.id], abs(oldEpoch - resetEpoch) > 3600 {
                    notified.removeValue(forKey: account.id)
                }
                continue
            }
            guard used <= maxUsed else { continue }
            if let oldEpoch = notified[account.id], abs(oldEpoch - resetEpoch) < 3600 { continue }
            notified[account.id] = resetEpoch
            guard !first, hadBaseline else { continue }
            let unusedPct = Int(max(0, 100 - used).rounded())
            notices.append(Notice(
                title: "\(label(account.id)) — \(unusedPct)% unused",
                body: "Weekly window resets in \(Format.duration(left)) with \(unusedPct)% left.",
                category: .underUtilization,
                interruption: .passive,
                accountID: account.id
            ))
        }
        state.underUtilizedNotified = notified
    }

    private static func evaluatePrepaidCredit(accounts: [AccountSnapshot], first: Bool, now: Date,
                                              label: (String) -> String,
                                              state: inout AlertState, notices: inout [Notice]) {
        let hadUsageBaseline = state.prepaidCreditStages != nil
        let hadCycleBaseline = state.prepaidCycleStages != nil
        var nextUsageStages: [String: Int] = [:]
        var nextCycleStages: [String: Int] = [:]

        for account in accounts where account.isApiKey && !account.isStale(at: now) {
            guard let credit = account.credit else { continue }
            let cycleKey = "\(account.id):\(Int((credit.cycleEnd?.timeIntervalSince1970 ?? 0).rounded()))"
            let fraction = credit.usedFraction ?? 0
            let usageStage: Int
            if credit.isExceeded || fraction >= 1.0 {
                usageStage = 3
            } else if fraction >= 0.95 {
                usageStage = 2
            } else if fraction >= 0.80 {
                usageStage = 1
            } else {
                usageStage = 0
            }
            nextUsageStages[cycleKey] = usageStage
            let oldUsage = state.prepaidCreditStages?[cycleKey] ?? 0
            if !first, hadUsageBaseline, usageStage > oldUsage {
                let name = label(account.id)
                let body: String
                switch usageStage {
                case 3: body = "Prepaid API credit exceeded (\(credit.compactBalance))."
                case 2: body = "95%+ of prepaid API credit spent (\(credit.compactBalance))."
                default: body = "80%+ of prepaid API credit spent (\(credit.compactBalance))."
                }
                notices.append(Notice(
                    title: "\(name) — prepaid credit",
                    body: body,
                    category: .prepaidCredit,
                    interruption: usageStage >= 3 ? .timeSensitive : .active,
                    accountID: account.id
                ))
            }

            if let cycleEnd = credit.cycleEnd {
                let left = cycleEnd.timeIntervalSince(now)
                let cycleStage: Int
                if left <= 0 {
                    cycleStage = 0
                } else if left <= 86_400 {
                    cycleStage = 2
                } else if left <= 3 * 86_400 {
                    cycleStage = 1
                } else {
                    cycleStage = 0
                }
                nextCycleStages[cycleKey] = cycleStage
                let oldCycle = state.prepaidCycleStages?[cycleKey] ?? 0
                if !first, hadCycleBaseline, cycleStage > oldCycle {
                    notices.append(Notice(
                        title: "\(label(account.id)) — credit cycle renewing",
                        body: "Prepaid API credit cycle renews in \(Format.duration(left)) (\(Format.day(cycleEnd))).",
                        category: .prepaidCredit,
                        interruption: .passive,
                        accountID: account.id
                    ))
                }
            }
        }
        state.prepaidCreditStages = nextUsageStages
        state.prepaidCycleStages = nextCycleStages
    }

    public static func signInTitle(_ signIn: SignIn, accounts: [AccountSnapshot] = [],
                                   label: (String) -> String) -> String {
        guard signIn.holder == .teamclaudeCodex else { return label(signIn.account) }
        guard let id = signIn.accountID(in: accounts) else { return "Codex in TeamClaude" }
        return "Codex · \(label(id))"
    }

    static func signInBody(_ signIn: SignIn, now: Date) -> String {
        let headline = signIn.headline(now: now)
        if let failure = signIn.failure {
            let detail = failure.detail.trimmingCharacters(in: CharacterSet(charactersIn: ". \n"))
            let next = !(failure.fixedBySigningIn || failure.code == "error") ? "Resolve it with the provider first."
                : signIn.manual ? "Renew it with the command Runout Bar shows." : "Reconnect it from Runout Bar."
            return "\(headline): \(detail). \(next)"
        }
        // A long-lived token is renewed in a terminal; the app shows the command.
        let renew = signIn.manual ? "Renew it with the command Runout Bar shows" : "Reconnect it from Runout Bar"
        guard let expiresAt = signIn.expiresAt, expiresAt > now else { return "\(headline). \(renew)." }
        return "\(headline), \(SignIn.when(expiresAt, now: now)). \(renew) to keep it in rotation."
    }
}
