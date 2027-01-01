import Foundation

/// Full synchronized snapshot served by the Mac companion server (`GET /v1/snapshot` & SSE).
public struct CompanionSnapshot: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var generatedAt: Date
    public var lastRefresh: Date?
    public var hostName: String
    public var appVersion: String
    public var accounts: [AccountSnapshot]
    public var identities: [String: AccountIdentity]
    public var proxy: ProxySnapshot
    public var teamClaudeDisabled: Bool
    public var teamClaudeFound: Bool
    public var proxyServiceInstalled: Bool
    public var installedTeamClaude: String?
    public var latestTeamClaude: String?
    public var canEditExtraUsage: Bool
    public var googleSessionActivity: GoogleSessionActivity?
    public var workWeek: WorkWeek
    public var subscriptions: [String: SubscriptionRecord]
    public var claudeResets: [String: ClaudeResetStatus]
    public var tailscaleURL: String?

    public init(schemaVersion: Int = 1, generatedAt: Date, lastRefresh: Date? = nil, hostName: String,
                appVersion: String, accounts: [AccountSnapshot], identities: [String: AccountIdentity],
                proxy: ProxySnapshot, teamClaudeDisabled: Bool = false, teamClaudeFound: Bool = true,
                proxyServiceInstalled: Bool = true, installedTeamClaude: String? = nil,
                latestTeamClaude: String? = nil, canEditExtraUsage: Bool = false,
                googleSessionActivity: GoogleSessionActivity? = nil, workWeek: WorkWeek = WorkWeek(),
                subscriptions: [String: SubscriptionRecord] = [:],
                claudeResets: [String: ClaudeResetStatus] = [:],
                tailscaleURL: String? = nil) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.lastRefresh = lastRefresh
        self.hostName = hostName
        self.appVersion = appVersion
        self.accounts = accounts
        self.identities = identities
        self.proxy = proxy
        self.teamClaudeDisabled = teamClaudeDisabled
        self.teamClaudeFound = teamClaudeFound
        self.proxyServiceInstalled = proxyServiceInstalled
        self.installedTeamClaude = installedTeamClaude
        self.latestTeamClaude = latestTeamClaude
        self.canEditExtraUsage = canEditExtraUsage
        self.googleSessionActivity = googleSessionActivity
        self.workWeek = workWeek
        self.subscriptions = subscriptions
        self.claudeResets = claudeResets
        self.tailscaleURL = tailscaleURL
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion, generatedAt, lastRefresh, hostName, appVersion, accounts, identities, proxy,
             teamClaudeDisabled, teamClaudeFound, proxyServiceInstalled, installedTeamClaude, latestTeamClaude,
             canEditExtraUsage, googleSessionActivity, workWeek, subscriptions, claudeResets, tailscaleURL
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        generatedAt = try c.decode(Date.self, forKey: .generatedAt)
        lastRefresh = try c.decodeIfPresent(Date.self, forKey: .lastRefresh)
        hostName = try c.decodeIfPresent(String.self, forKey: .hostName) ?? "Mac"
        appVersion = try c.decodeIfPresent(String.self, forKey: .appVersion) ?? "1.0"
        accounts = try c.decodeIfPresent([AccountSnapshot].self, forKey: .accounts) ?? []
        identities = try c.decodeIfPresent([String: AccountIdentity].self, forKey: .identities) ?? [:]
        proxy = try c.decodeIfPresent(ProxySnapshot.self, forKey: .proxy) ?? ProxySnapshot()
        teamClaudeDisabled = try c.decodeIfPresent(Bool.self, forKey: .teamClaudeDisabled) ?? false
        teamClaudeFound = try c.decodeIfPresent(Bool.self, forKey: .teamClaudeFound) ?? true
        proxyServiceInstalled = try c.decodeIfPresent(Bool.self, forKey: .proxyServiceInstalled) ?? true
        installedTeamClaude = try c.decodeIfPresent(String.self, forKey: .installedTeamClaude)
        latestTeamClaude = try c.decodeIfPresent(String.self, forKey: .latestTeamClaude)
        canEditExtraUsage = try c.decodeIfPresent(Bool.self, forKey: .canEditExtraUsage) ?? false
        googleSessionActivity = try c.decodeIfPresent(GoogleSessionActivity.self, forKey: .googleSessionActivity)
        workWeek = try c.decodeIfPresent(WorkWeek.self, forKey: .workWeek) ?? WorkWeek()
        subscriptions = try c.decodeIfPresent([String: SubscriptionRecord].self, forKey: .subscriptions) ?? [:]
        claudeResets = try c.decodeIfPresent([String: ClaudeResetStatus].self, forKey: .claudeResets) ?? [:]
        tailscaleURL = try c.decodeIfPresent(String.self, forKey: .tailscaleURL)
    }

    public func identity(for accountID: String, index: Int = 0) -> AccountIdentity {
        if let known = identities[accountID] { return known }
        let acct = accounts.first { $0.id == accountID }
        let provider: Provider = acct?.provider
            ?? (accountID == AccountDefaults.codexKey || accountID.hasPrefix(AccountDefaults.codexPoolPrefix) ? .codex
                : (accountID == AccountDefaults.googleKey || accountID.hasPrefix("\(AccountDefaults.googleKey).")
                   ? .google : .claude))
        return AccountDefaults.fallbackIdentity(for: accountID, provider: provider, index: index, title: acct?.title)
    }

    public var activeSessions: Int {
        let googleActive = googleSessionActivity?.active
            ?? accounts.filter { $0.provider == .google }.reduce(0) { $0 + $1.sessions }
        return proxy.activeSessions + googleActive
    }

    public var knownSessions: Int {
        let googleKnown = googleSessionActivity?.known
            ?? accounts.filter { $0.provider == .google }.reduce(0) { $0 + $1.knownSessions }
        return proxy.knownSessions + googleKnown
    }

    public var signIns: [SignIn] {
        var seen: Set<String> = []
        return (accounts.compactMap(\.signIn) + proxy.codexSignIns).filter { seen.insert($0.id).inserted }
    }
}

public struct WidgetLaneSummary: Identifiable, Codable, Sendable, Hashable {
    public var id: String
    public var title: String
    public var provider: Provider
    public var weeklyLeft: Double?
    public var weeklyUsed: Double?
    public var runOutState: PoolRunOut.State?
    public var runOutAt: Date?
    public var paceRatio: Double?
    public var billingSpend: String?
    public var colorHex: String

    public init(id: String, title: String, provider: Provider, weeklyLeft: Double? = nil,
                weeklyUsed: Double? = nil, runOutState: PoolRunOut.State? = nil, runOutAt: Date? = nil,
                paceRatio: Double? = nil, billingSpend: String? = nil, colorHex: String) {
        self.id = id
        self.title = title
        self.provider = provider
        self.weeklyLeft = weeklyLeft
        self.weeklyUsed = weeklyUsed
        self.runOutState = runOutState
        self.runOutAt = runOutAt
        self.paceRatio = paceRatio
        self.billingSpend = billingSpend
        self.colorHex = colorHex
    }
}

public struct WidgetAccountSummary: Identifiable, Codable, Sendable, Hashable {
    public var id: String
    public var label: String
    public var letter: String
    public var colorHex: String
    public var provider: Provider
    public var sessionUsed: Double?
    public var sessionResetsAt: Date?
    public var weeklyUsed: Double?
    public var weeklyResetsAt: Date?
    public var routing: Bool
    public var billing: Bool
    public var spendSummary: String?
    public var stale: Bool
    public var signInUrgent: Bool
    public var bankedResets: Int

    public init(id: String, label: String, letter: String, colorHex: String, provider: Provider,
                sessionUsed: Double? = nil, sessionResetsAt: Date? = nil, weeklyUsed: Double? = nil,
                weeklyResetsAt: Date? = nil, routing: Bool = false, billing: Bool = false,
                spendSummary: String? = nil, stale: Bool = false, signInUrgent: Bool = false,
                bankedResets: Int = 0) {
        self.id = id
        self.label = label
        self.letter = letter
        self.colorHex = colorHex
        self.provider = provider
        self.sessionUsed = sessionUsed
        self.sessionResetsAt = sessionResetsAt
        self.weeklyUsed = weeklyUsed
        self.weeklyResetsAt = weeklyResetsAt
        self.routing = routing
        self.billing = billing
        self.spendSummary = spendSummary
        self.stale = stale
        self.signInUrgent = signInUrgent
        self.bankedResets = bankedResets
    }
}

/// Compact widget payload designed to fit well inside APNs' 4 KB limit so pushes refresh widgets
/// even when Tailscale is disconnected on iOS.
public struct WidgetSnapshot: Codable, Sendable, Equatable {
    public var asOf: Date
    public var hostName: String
    public var proxyUp: Bool
    public var activeSessions: Int
    public var globalState: PoolRunOut.State
    public var bottleneckLabel: String?
    public var bottleneckRunOutAt: Date?
    public var nextLimitLabel: String?
    public var nextLimitAt: Date?
    public var warningText: String?
    public var billingAccount: String?
    public var billingSpend: String?
    public var lanes: [WidgetLaneSummary]
    public var accounts: [WidgetAccountSummary]

    public init(asOf: Date, hostName: String, proxyUp: Bool, activeSessions: Int,
                globalState: PoolRunOut.State, bottleneckLabel: String? = nil, bottleneckRunOutAt: Date? = nil,
                nextLimitLabel: String? = nil, nextLimitAt: Date? = nil, warningText: String? = nil,
                billingAccount: String? = nil, billingSpend: String? = nil,
                lanes: [WidgetLaneSummary] = [], accounts: [WidgetAccountSummary] = []) {
        self.asOf = asOf
        self.hostName = hostName
        self.proxyUp = proxyUp
        self.activeSessions = activeSessions
        self.globalState = globalState
        self.bottleneckLabel = bottleneckLabel
        self.bottleneckRunOutAt = bottleneckRunOutAt
        self.nextLimitLabel = nextLimitLabel
        self.nextLimitAt = nextLimitAt
        self.warningText = warningText
        self.billingAccount = billingAccount
        self.billingSpend = billingSpend
        self.lanes = lanes
        self.accounts = accounts
    }

    public static func from(_ snapshot: CompanionSnapshot, history: History, now: Date = Date()) -> WidgetSnapshot {
        let lanes = CapacityLane.build(accounts: snapshot.accounts, proxyThreshold: snapshot.proxy.threshold) {
            snapshot.identity(for: $0.id).label
        }
        let global = GlobalRunOut.make(lanes: lanes, history: history, now: now, week: snapshot.workWeek)
        let summary = PoolSummary.make(accounts: snapshot.accounts, history: history, now: now,
                                       threshold: snapshot.proxy.threshold)

        let laneSummaries: [WidgetLaneSummary] = global.lanes.map { entry in
            let active = entry.lane.accounts.first(where: \.routing) ?? entry.lane.accounts.first
            let color = active.map { snapshot.identity(for: $0.id).color } ?? AccountDefaults.palette[0]
            let billing = entry.lane.billingAccounts.first { !$0.isStale(at: now) && snapshot.proxy.up }
            let weeklyUsed = entry.weeklyLeft.map { max(0, min(100, 100 - $0)) }
            return WidgetLaneSummary(
                id: entry.id,
                title: entry.lane.title,
                provider: entry.lane.provider,
                weeklyLeft: entry.weeklyLeft,
                weeklyUsed: weeklyUsed,
                runOutState: entry.runOut?.state,
                runOutAt: entry.runOut?.at,
                paceRatio: entry.runOut?.paceRatio,
                billingSpend: billing?.extraUsageInfo?.formattedCompactUsed,
                colorHex: color
            )
        }

        let accountSummaries: [WidgetAccountSummary] = snapshot.accounts.enumerated().map { idx, acct in
            let id = snapshot.identity(for: acct.id, index: idx)
            let stale = acct.isStale(at: now)
            let live = !stale && (!acct.usesTeamClaude || snapshot.proxy.up)
            let session = acct.window("5h")
            let weekly = acct.weekly
            let signInUrgent = (acct.signIn?.stage(at: now) ?? .ok) >= .urgent
            return WidgetAccountSummary(
                id: acct.id,
                label: id.label,
                letter: id.letter,
                colorHex: id.color,
                provider: acct.provider,
                sessionUsed: stale ? nil : session?.used,
                sessionResetsAt: session?.resetsAt,
                weeklyUsed: acct.isApiKey ? acct.credit?.usedPercent : (stale ? nil : weekly?.used),
                weeklyResetsAt: acct.isApiKey ? acct.credit?.cycleEnd : weekly?.resetsAt,
                routing: acct.routing,
                billing: live && acct.isBillingExtraUsage,
                spendSummary: acct.extraUsageInfo?.compactSpendSummary ?? acct.credit?.compactBalance,
                stale: stale,
                signInUrgent: signInUrgent,
                bankedResets: acct.resets?.available ?? 0
            )
        }

        let liveBilling = snapshot.proxy.up
            ? snapshot.accounts.first { $0.provider == .claude && !$0.isStale(at: now) && $0.isBillingExtraUsage }
            : nil
        let urgentSignIn = snapshot.signIns.first { $0.stage(at: now) >= .urgent }

        var warningText: String?
        if !snapshot.teamClaudeDisabled && !snapshot.proxy.up {
            warningText = "Proxy down"
        } else if let liveBilling {
            let label = snapshot.identity(for: liveBilling.id).label
            let spend = liveBilling.extraUsageInfo?.compactSpendSummary
            warningText = spend.map { "Billing \(label) · \($0)" } ?? "Billing \(label)"
        } else if let urgentSignIn {
            let label = Alerts.signInTitle(urgentSignIn, accounts: snapshot.accounts) { snapshot.identity(for: $0).label }
            warningText = "\(label): \(urgentSignIn.headline(now: now))"
        } else if summary.exhausted {
            let reserve = snapshot.proxy.up ? lanes.first { $0.provider == .claude }?.reserve(at: now) : nil
            switch reserve?.kind {
            case .billing: warningText = "Claude on credits"
            case .credits: warningText = "Claude quota spent, credits ready"
            case .unreadCredits: warningText = "Claude quota spent, credits not read"
            case .includedQuota: warningText = "Claude nearly spent"
            case nil: warningText = "Claude pool spent"
            }
        } else if lanes.contains(where: { $0.provider == .codex && $0.kind.isPooled && $0.isExhausted(at: now) }) {
            warningText = "Codex pool spent"
        }

        return WidgetSnapshot(
            asOf: snapshot.lastRefresh ?? snapshot.generatedAt,
            hostName: snapshot.hostName,
            proxyUp: snapshot.proxy.up,
            activeSessions: snapshot.activeSessions,
            globalState: global.state,
            bottleneckLabel: global.bottleneck?.lane.title,
            bottleneckRunOutAt: global.bottleneck?.runOut?.at,
            nextLimitLabel: summary.nextLimit.map { snapshot.identity(for: $0.account).label },
            nextLimitAt: summary.nextLimit?.at,
            warningText: warningText,
            billingAccount: liveBilling.map { snapshot.identity(for: $0.id).label },
            billingSpend: liveBilling?.extraUsageInfo?.compactSpendSummary,
            lanes: laneSummaries,
            accounts: accountSummaries
        )
    }

    /// Trims per-account rows when embedding inside an APNs push so payload stays safely below 4 KB.
    public func compactForPush(maxAccounts: Int = 5) -> WidgetSnapshot {
        var copy = self
        if copy.accounts.count > maxAccounts {
            copy.accounts = Array(copy.accounts.prefix(maxAccounts))
        }
        return copy
    }
}

public struct LiveActivityContent: Codable, Sendable, Hashable {
    public enum Mode: String, Codable, Sendable, Hashable {
        case billing
        case criticalRunway
    }

    public var mode: Mode
    public var headline: String
    public var detail: String
    public var accountLabel: String
    public var colorHex: String
    public var usedPercent: Double?
    public var spendText: String?
    public var capText: String?
    public var runOutAt: Date?
    public var resetsAt: Date?
    public var updatedAt: Date

    public init(mode: Mode, headline: String, detail: String, accountLabel: String, colorHex: String,
                usedPercent: Double? = nil, spendText: String? = nil, capText: String? = nil,
                runOutAt: Date? = nil, resetsAt: Date? = nil, updatedAt: Date = Date()) {
        self.mode = mode
        self.headline = headline
        self.detail = detail
        self.accountLabel = accountLabel
        self.colorHex = colorHex
        self.usedPercent = usedPercent
        self.spendText = spendText
        self.capText = capText
        self.runOutAt = runOutAt
        self.resetsAt = resetsAt
        self.updatedAt = updatedAt
    }

    public static func derive(from snapshot: CompanionSnapshot, history: History,
                              preferences: AlertPreferences, now: Date = Date()) -> LiveActivityContent? {
        if preferences.liveActivityOnBilling, snapshot.proxy.up,
           let billing = snapshot.accounts.first(where: {
               $0.provider == .claude && !$0.isStale(at: now) && $0.isBillingExtraUsage
           }) {
            let id = snapshot.identity(for: billing.id)
            let xu = billing.extraUsageInfo
            let spend = xu?.formattedCompactUsed
            let cap = xu?.formattedCompactCap
            let detail = cap.map { "Monthly cap \($0)" } ?? "Serving on paid extra usage"
            return LiveActivityContent(
                mode: .billing,
                headline: spend.map { "\(id.label) billing \($0)" } ?? "\(id.label) on credits",
                detail: detail,
                accountLabel: id.label,
                colorHex: id.color,
                usedPercent: xu?.capFraction.map { $0 * 100 },
                spendText: spend,
                capText: cap,
                runOutAt: nil,
                resetsAt: billing.freeAgainAt(full: billing.effectiveThreshold(proxyThreshold: snapshot.proxy.threshold)),
                updatedAt: now
            )
        }

        if preferences.liveActivityOnCriticalRunway {
            let lanes = CapacityLane.build(accounts: snapshot.accounts, proxyThreshold: snapshot.proxy.threshold) {
                snapshot.identity(for: $0.id).label
            }
            let global = GlobalRunOut.make(lanes: lanes, history: history, now: now, week: snapshot.workWeek)
            if let bottleneck = global.bottleneck, bottleneck.runOut?.state == .critical {
                let firstAcct = bottleneck.lane.accounts.first(where: \.routing) ?? bottleneck.lane.accounts.first
                let color = firstAcct.map { snapshot.identity(for: $0.id).color } ?? AccountDefaults.palette[0]
                let at = bottleneck.runOut?.at
                let when = at.map { $0 <= now ? "out now" : "runs out \(Format.time($0))" } ?? "critical"
                let leftPct = bottleneck.weeklyLeft
                let headline = "\(bottleneck.lane.title) \(when)"
                let detail = leftPct.map { "\(Int($0.rounded()))% weekly left" } ?? "Critical work-week runway"
                return LiveActivityContent(
                    mode: .criticalRunway,
                    headline: headline,
                    detail: detail,
                    accountLabel: bottleneck.lane.title,
                    colorHex: color,
                    usedPercent: leftPct.map { max(0, min(100, 100 - $0)) },
                    spendText: nil,
                    capText: nil,
                    runOutAt: at,
                    resetsAt: bottleneck.lane.accounts.compactMap { $0.weekly?.resetsAt }.min(),
                    updatedAt: now
                )
            }
        }
        return nil
    }
}

public struct AlertPreferences: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var quotaTierAlerts: Bool
    public var runwayAlerts: Bool
    public var lowRemainingThreshold: Double?
    public var extraUsageAlerts: Bool
    public var signInExpiryAlerts: Bool
    public var bankedResetExpiryAlerts: Bool
    public var subscriptionAlerts: Bool
    public var underUtilizationAlerts: Bool
    public var underUtilizationWindowHours: Double
    public var underUtilizationMaxUsedPercent: Double
    public var prepaidCreditAlerts: Bool
    public var proxyHealthAlerts: Bool
    public var liveActivityOnBilling: Bool
    public var liveActivityOnCriticalRunway: Bool
    public var quietHoursEnabled: Bool
    public var quietStartMinutes: Int
    public var quietEndMinutes: Int

    public init(enabled: Bool = true, quotaTierAlerts: Bool = true, runwayAlerts: Bool = true,
                lowRemainingThreshold: Double? = 20, extraUsageAlerts: Bool = true,
                signInExpiryAlerts: Bool = true, bankedResetExpiryAlerts: Bool = true,
                subscriptionAlerts: Bool = true, underUtilizationAlerts: Bool = true,
                underUtilizationWindowHours: Double = 24, underUtilizationMaxUsedPercent: Double = 50,
                prepaidCreditAlerts: Bool = true, proxyHealthAlerts: Bool = true,
                liveActivityOnBilling: Bool = true, liveActivityOnCriticalRunway: Bool = true,
                quietHoursEnabled: Bool = false, quietStartMinutes: Int = 23 * 60,
                quietEndMinutes: Int = 7 * 60) {
        self.enabled = enabled
        self.quotaTierAlerts = quotaTierAlerts
        self.runwayAlerts = runwayAlerts
        self.lowRemainingThreshold = lowRemainingThreshold
        self.extraUsageAlerts = extraUsageAlerts
        self.signInExpiryAlerts = signInExpiryAlerts
        self.bankedResetExpiryAlerts = bankedResetExpiryAlerts
        self.subscriptionAlerts = subscriptionAlerts
        self.underUtilizationAlerts = underUtilizationAlerts
        self.underUtilizationWindowHours = underUtilizationWindowHours
        self.underUtilizationMaxUsedPercent = underUtilizationMaxUsedPercent
        self.prepaidCreditAlerts = prepaidCreditAlerts
        self.proxyHealthAlerts = proxyHealthAlerts
        self.liveActivityOnBilling = liveActivityOnBilling
        self.liveActivityOnCriticalRunway = liveActivityOnCriticalRunway
        self.quietHoursEnabled = quietHoursEnabled
        self.quietStartMinutes = quietStartMinutes
        self.quietEndMinutes = quietEndMinutes
    }

    enum CodingKeys: String, CodingKey {
        case enabled, quotaTierAlerts, runwayAlerts, lowRemainingThreshold, extraUsageAlerts,
             signInExpiryAlerts, bankedResetExpiryAlerts, subscriptionAlerts, underUtilizationAlerts,
             underUtilizationWindowHours, underUtilizationMaxUsedPercent, prepaidCreditAlerts,
             proxyHealthAlerts, liveActivityOnBilling, liveActivityOnCriticalRunway,
             quietHoursEnabled, quietStartMinutes, quietEndMinutes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AlertPreferences()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        quotaTierAlerts = try c.decodeIfPresent(Bool.self, forKey: .quotaTierAlerts) ?? d.quotaTierAlerts
        runwayAlerts = try c.decodeIfPresent(Bool.self, forKey: .runwayAlerts) ?? d.runwayAlerts
        lowRemainingThreshold = try c.decodeIfPresent(Double?.self, forKey: .lowRemainingThreshold) ?? d.lowRemainingThreshold
        extraUsageAlerts = try c.decodeIfPresent(Bool.self, forKey: .extraUsageAlerts) ?? d.extraUsageAlerts
        signInExpiryAlerts = try c.decodeIfPresent(Bool.self, forKey: .signInExpiryAlerts) ?? d.signInExpiryAlerts
        bankedResetExpiryAlerts = try c.decodeIfPresent(Bool.self, forKey: .bankedResetExpiryAlerts) ?? d.bankedResetExpiryAlerts
        subscriptionAlerts = try c.decodeIfPresent(Bool.self, forKey: .subscriptionAlerts) ?? d.subscriptionAlerts
        underUtilizationAlerts = try c.decodeIfPresent(Bool.self, forKey: .underUtilizationAlerts) ?? d.underUtilizationAlerts
        underUtilizationWindowHours = try c.decodeIfPresent(Double.self, forKey: .underUtilizationWindowHours)
            ?? d.underUtilizationWindowHours
        underUtilizationMaxUsedPercent = try c.decodeIfPresent(Double.self, forKey: .underUtilizationMaxUsedPercent)
            ?? d.underUtilizationMaxUsedPercent
        prepaidCreditAlerts = try c.decodeIfPresent(Bool.self, forKey: .prepaidCreditAlerts) ?? d.prepaidCreditAlerts
        proxyHealthAlerts = try c.decodeIfPresent(Bool.self, forKey: .proxyHealthAlerts) ?? d.proxyHealthAlerts
        liveActivityOnBilling = try c.decodeIfPresent(Bool.self, forKey: .liveActivityOnBilling) ?? d.liveActivityOnBilling
        liveActivityOnCriticalRunway = try c.decodeIfPresent(Bool.self, forKey: .liveActivityOnCriticalRunway)
            ?? d.liveActivityOnCriticalRunway
        quietHoursEnabled = try c.decodeIfPresent(Bool.self, forKey: .quietHoursEnabled) ?? d.quietHoursEnabled
        quietStartMinutes = try c.decodeIfPresent(Int.self, forKey: .quietStartMinutes) ?? d.quietStartMinutes
        quietEndMinutes = try c.decodeIfPresent(Int.self, forKey: .quietEndMinutes) ?? d.quietEndMinutes
    }

    public func isInQuietHours(at now: Date, calendar: Calendar = .current) -> Bool {
        guard quietHoursEnabled else { return false }
        let comps = calendar.dateComponents([.hour, .minute], from: now)
        let current = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        if quietStartMinutes == quietEndMinutes { return false }
        if quietStartMinutes < quietEndMinutes {
            return current >= quietStartMinutes && current < quietEndMinutes
        }
        return current >= quietStartMinutes || current < quietEndMinutes
    }
}

public enum APNsEnvironment: String, Codable, Sendable, Hashable {
    case sandbox
    case production
}

public struct DeviceRegistration: Identifiable, Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var apnsToken: String?
    public var apnsEnvironment: APNsEnvironment
    public var liveActivityStartToken: String?
    public var liveActivityUpdateToken: String?
    public var alertPreferences: AlertPreferences
    public var updatedAt: Date

    public init(id: String, name: String, apnsToken: String? = nil,
                apnsEnvironment: APNsEnvironment = .sandbox, liveActivityStartToken: String? = nil,
                liveActivityUpdateToken: String? = nil,
                alertPreferences: AlertPreferences = AlertPreferences(),
                updatedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.apnsToken = apnsToken
        self.apnsEnvironment = apnsEnvironment
        self.liveActivityStartToken = liveActivityStartToken
        self.liveActivityUpdateToken = liveActivityUpdateToken
        self.alertPreferences = alertPreferences
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, name, apnsToken, apnsEnvironment, liveActivityStartToken, liveActivityUpdateToken,
             alertPreferences, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "iPhone"
        apnsToken = try c.decodeIfPresent(String.self, forKey: .apnsToken)
        apnsEnvironment = try c.decodeIfPresent(APNsEnvironment.self, forKey: .apnsEnvironment) ?? .sandbox
        liveActivityStartToken = try c.decodeIfPresent(String.self, forKey: .liveActivityStartToken)
        liveActivityUpdateToken = try c.decodeIfPresent(String.self, forKey: .liveActivityUpdateToken)
        alertPreferences = try c.decodeIfPresent(AlertPreferences.self, forKey: .alertPreferences) ?? AlertPreferences()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }
}

public struct PairingPayload: Codable, Sendable, Equatable {
    public var version: Int
    public var tailscaleURL: String?
    public var localURL: String?
    public var token: String
    public var hostName: String

    public init(version: Int = 1, tailscaleURL: String? = nil, localURL: String? = nil,
                token: String, hostName: String) {
        self.version = version
        self.tailscaleURL = tailscaleURL
        self.localURL = localURL
        self.token = token
        self.hostName = hostName
    }

    public var deepLinkURL: URL? {
        var components = URLComponents()
        components.scheme = "runoutbar"
        components.host = "pair"
        var items = [
            URLQueryItem(name: "v", value: String(version)),
            URLQueryItem(name: "token", value: token),
            URLQueryItem(name: "host", value: hostName),
        ]
        if let tailscaleURL, !tailscaleURL.isEmpty {
            items.append(URLQueryItem(name: "ts", value: tailscaleURL))
        }
        if let localURL, !localURL.isEmpty {
            items.append(URLQueryItem(name: "lan", value: localURL))
        }
        components.queryItems = items
        return components.url
    }

    public init?(qrString: String) {
        let trimmed = qrString.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), let parsed = PairingPayload(url: url) {
            self = parsed
            return
        }
        if let data = trimmed.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(PairingPayload.self, from: data),
           !decoded.token.isEmpty {
            self = decoded
            return
        }
        return nil
    }

    public init?(url: URL) {
        guard url.scheme?.lowercased() == "runoutbar",
              url.host?.lowercased() == "pair",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems else {
            return nil
        }
        let map = Dictionary(items.compactMap { item in item.value.map { (item.name, $0) } },
                             uniquingKeysWith: { first, _ in first })
        guard let token = map["token"], !token.isEmpty else { return nil }
        let version = map["v"].flatMap(Int.init) ?? 1
        let tailscaleURL = map["ts"]?.isEmpty == false ? map["ts"] : nil
        let localURL = map["lan"]?.isEmpty == false ? map["lan"] : nil
        guard tailscaleURL != nil || localURL != nil else { return nil }
        self.init(
            version: version,
            tailscaleURL: tailscaleURL,
            localURL: localURL,
            token: token,
            hostName: map["host"] ?? "Mac"
        )
    }
}

public struct SwitchAccountRequest: Codable, Sendable, Equatable {
    public var account: String
    public init(account: String) { self.account = account }
}

public struct ExtraUsageRequest: Codable, Sendable, Equatable {
    public var account: String
    public var allow: Bool
    public var maxSpend: Double?

    public init(account: String, allow: Bool, maxSpend: Double?) {
        self.account = account
        self.allow = allow
        self.maxSpend = maxSpend
    }
}

public struct SpendResetRequest: Codable, Sendable, Equatable {
    public var account: String
    public var grantID: String?
    public var idempotencyKey: String

    public init(account: String, grantID: String? = nil, idempotencyKey: String) {
        self.account = account
        self.grantID = grantID
        self.idempotencyKey = idempotencyKey
    }
}

public struct ActionResponse: Codable, Sendable, Equatable {
    public var ok: Bool
    public var message: String
    public var outcome: String?
    public var snapshot: CompanionSnapshot?

    public init(ok: Bool, message: String, outcome: String? = nil, snapshot: CompanionSnapshot? = nil) {
        self.ok = ok
        self.message = message
        self.outcome = outcome
        self.snapshot = snapshot
    }
}

public struct HistoryDeltaResponse: Codable, Sendable, Equatable {
    public var samples: [String: [Sample]]
    public var serverTime: Date

    public init(samples: [String: [Sample]], serverTime: Date = Date()) {
        self.samples = samples
        self.serverTime = serverTime
    }
}

public struct HealthResponse: Codable, Sendable, Equatable {
    public var ok: Bool
    public var hostName: String
    public var appVersion: String
    public var schemaVersion: Int

    public init(ok: Bool = true, hostName: String, appVersion: String, schemaVersion: Int = 1) {
        self.ok = ok
        self.hostName = hostName
        self.appVersion = appVersion
        self.schemaVersion = schemaVersion
    }
}
