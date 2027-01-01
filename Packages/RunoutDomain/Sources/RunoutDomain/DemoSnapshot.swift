import Foundation

/// Cross-platform realistic demo dataset for iOS Demo Mode and Widget previews.
public enum DemoSnapshot {
    public static let personal = "ada@example.com"
    public static let work = "work@example.com"
    public static let team = "team@example.com"
    public static let gemini = "google.gemini"
    public static let thirdParty = "google.claude-and-gpt"

    private static let weeks: [(id: String, used: Double, resetIn: Double, previous: Double, ramp: Double)] = [
        (personal, 71, 52, 88, 1.0),
        (work, 26, 99, 61, 1.0),
        (team, 76, 25, 97, 1.0),
        (AccountDefaults.codexKey, 18, 121, 40, 1.0),
        (gemini, 62, 88, 58, 2.3),
        (thirdParty, 0, 143, 0, 1.0),
    ]
    private static let week: TimeInterval = 7 * 86_400

    public static func make(now: Date = Date()) -> (snapshot: CompanionSnapshot, history: History) {
        let identities: [String: AccountIdentity] = [
            personal: AccountIdentity(letter: "P", label: "Personal", symbol: "person.crop.circle", color: "#0a84ff"),
            work: AccountIdentity(letter: "W", label: "Work", symbol: "briefcase.fill", color: "#bf5af2"),
            team: AccountIdentity(letter: "T", label: "Team", symbol: "person.2.fill", color: "#30d1b2"),
            AccountDefaults.codexKey: AccountIdentity(letter: "O", label: "Codex", symbol: "terminal", color: "#ff6482"),
            gemini: AccountIdentity(letter: "G", label: "Gemini", symbol: "sparkle", color: "#e09f00"),
            thirdParty: AccountIdentity(letter: "C", label: "Claude and GPT", symbol: "sparkle", color: "#64d2ff"),
        ]

        let accounts: [AccountSnapshot] = weeks.map { entry in
            let reset = now.addingTimeInterval(entry.resetIn * 3600)
            let provider: Provider = entry.id == AccountDefaults.codexKey ? .codex
                : (entry.id == AccountDefaults.googleKey || entry.id.hasPrefix("\(AccountDefaults.googleKey).")) ? .google : .claude
            var account = AccountSnapshot(id: entry.id, provider: provider)
            account.fetchedAt = now
            account.windows = [LimitWindow(id: "7d", title: "Weekly", used: entry.used, resetsAt: reset, duration: week)]
            switch entry.id {
            case personal:
                account.windows[0].forecast = Forecast(ratePerHour: 2.4,
                                                       reachesThresholdAt: now.addingTimeInterval(11.25 * 3600),
                                                       threshold: 98)
                account.windows.append(LimitWindow(id: "7d.fable", title: "Fable weekly", used: 44,
                                                   resetsAt: reset, duration: week))
                account.sessionNote = .noLimit
                account.routing = true
                account.sessions = 4
                account.knownSessions = 23
                account.recentRequests = 212
                account.totalRequests = 1840
                account.lastUsed = now.addingTimeInterval(-8)
                account.tokens = TokenTotals(input: 410_000, output: 1_300_000, cacheRead: 196_000_000,
                                             cacheCreation: 9_400_000)
                account.recentModels = ["claude-opus-5-5", "claude-fable-5-2", "claude-haiku-5-5"]
                account.extraUsage = false
                account.spend = "$0.00 spent"
                account.extraUsageInfo = ExtraUsage(enabled: false, usedMinor: 0, limitMinor: nil,
                                                    currency: "USD", exponent: 2, userDisabled: true, readAt: now)
                account.resets = ResetCredits(available: 3, usableNow: 3, fableOnly: 2,
                                              nextExpiry: now.addingTimeInterval(23 * 86_400), seenAt: now)
                account.signIn = SignIn(holder: .teamclaude, account: entry.id,
                                        expiresAt: now.addingTimeInterval(26 * 86_400))
            case work:
                account.windows.insert(LimitWindow(id: "5h", title: "5-hour", used: 41,
                                                   resetsAt: now.addingTimeInterval(2.6 * 3600), duration: 5 * 3600),
                                       at: 0)
                account.sessions = 1
                account.knownSessions = 9
                account.recentRequests = 38
                account.totalRequests = 620
                account.lastUsed = now.addingTimeInterval(-340)
                account.tokens = TokenTotals(input: 96_000, output: 280_000, cacheRead: 41_000_000,
                                             cacheCreation: 2_100_000)
                account.recentModels = ["claude-sonnet-5-5"]
                account.extraUsage = true
                account.spend = "$14.35 of $500.00"
                account.extraUsageInfo = ExtraUsage(enabled: true, usedMinor: 1_435, limitMinor: 50_000,
                                                    currency: "USD", exponent: 2, allowed: true, active: false,
                                                    maxSpend: 10_000, readAt: now)
                account.resets = ResetCredits(available: 1, usableNow: 1,
                                              nextExpiry: now.addingTimeInterval(6 * 86_400), seenAt: now)
                account.signIn = SignIn(holder: .teamclaude, account: entry.id,
                                        expiresAt: now.addingTimeInterval(11 * 86_400))
            case team:
                account.windows.insert(LimitWindow(id: "5h", title: "5-hour", used: 12,
                                                   resetsAt: now.addingTimeInterval(4.1 * 3600), duration: 5 * 3600),
                                       at: 0)
                account.knownSessions = 14
                account.totalRequests = 2310
                account.lastUsed = now.addingTimeInterval(-3 * 3600)
                account.tokens = TokenTotals(input: 220_000, output: 610_000, cacheRead: 88_000_000,
                                             cacheCreation: 4_000_000)
                account.recentModels = ["claude-opus-5-5"]
                account.signIn = SignIn(holder: .teamclaude, account: entry.id,
                                        expiresAt: now.addingTimeInterval(52.4 * 3600))
            case gemini:
                account.title = "Gemini"
                account.covers = "Gemini 4 Neon, Gemini 4 Carbon, Gemini 4 Argon"
                account.sessions = 2
                account.knownSessions = 5
                account.lastUsed = now.addingTimeInterval(-45)
                account.signIn = SignIn(holder: .google, account: AccountDefaults.googleKey)
                account.windows.insert(LimitWindow(id: "5h", title: "5-hour", used: 63,
                                                   resetsAt: now.addingTimeInterval(1.8 * 3600), duration: 5 * 3600),
                                       at: 0)
            case thirdParty:
                account.title = "Claude and GPT"
                account.covers = "Claude Opus 5.5, Claude Sonnet 5.5, GPT-OSS 120B"
                account.signIn = SignIn(holder: .google, account: AccountDefaults.googleKey)
                account.windows = [
                    LimitWindow(id: "5h", title: "5-hour", used: 0, resetsAt: nil, duration: 5 * 3600),
                    LimitWindow(id: "7d", title: "Weekly", used: 0, resetsAt: nil, duration: week),
                ]
            default:
                account.plan = "Pro"
                account.signIn = SignIn(holder: .codex, account: entry.id)
                account.resets = ResetCredits(
                    available: 2,
                    nextExpiry: now.addingTimeInterval(12 * 86_400),
                    seenAt: now,
                    grants: [
                        ResetGrant(id: "demo-1", title: "Weekly reset", expiresAt: now.addingTimeInterval(12 * 86_400)),
                        ResetGrant(id: "demo-2", title: "Weekly reset", expiresAt: now.addingTimeInterval(33 * 86_400)),
                    ]
                )
            }
            return account
        }

        var proxy = ProxySnapshot()
        proxy.up = true
        proxy.version = "1.1.30"
        proxy.uptime = 3.4 * 86_400
        proxy.pid = 4242
        proxy.probeInterval = 60
        proxy.activeSessions = 5
        proxy.knownSessions = 46
        proxy.currentAccount = personal
        proxy.accountCount = accounts.filter { $0.provider != .google }.count
        proxy.eventLoopLagMs = 1.1
        proxy.eventLoopMaxLagMs = 18
        proxy.callbackLastSync = now.addingTimeInterval(-40)
        proxy.upstreamActive = 2
        proxy.tokens = TokenTotals(input: 726_000, output: 2_190_000, cacheRead: 325_000_000, cacheCreation: 15_500_000)
        proxy.activeContext = 412_000

        let subscriptions: [String: SubscriptionRecord] = [
            personal: SubscriptionRecord(
                id: personal,
                planName: "Claude Max 20×",
                status: .active,
                billingCycle: .monthly,
                renewsAt: now.addingTimeInterval(5 * 86_400),
                priceMinor: 20_000,
                currency: "USD"
            ),
            AccountDefaults.codexKey: SubscriptionRecord(
                id: AccountDefaults.codexKey,
                planName: "ChatGPT Pro",
                status: .active,
                billingCycle: .monthly,
                renewsAt: now.addingTimeInterval(18 * 86_400),
                priceMinor: 20_000,
                currency: "USD"
            ),
        ]

        let claudeResets: [String: ClaudeResetStatus] = [
            personal: ClaudeResetStatus(
                eligible: true,
                atLimit: false,
                exhausted: [],
                grants: [
                    ClaudeResetGrant(id: "demo-weekly", kind: .weekly, resetsLeft: 1, resetsTotal: 1,
                                     clears: ["seven_day", "seven_day_overage_included"],
                                     endsAt: now.addingTimeInterval(23 * 86_400),
                                     usableNow: true, paused: false, isNext: true),
                    ClaudeResetGrant(id: "demo-fable", kind: .fable, resetsLeft: 2, resetsTotal: 2,
                                     clears: ["seven_day_overage_included"],
                                     endsAt: now.addingTimeInterval(112 * 86_400),
                                     usableNow: true, paused: false, isNext: false),
                ],
                readAt: now
            ),
        ]

        let history = demoHistory(now: now)
        let snapshot = CompanionSnapshot(
            generatedAt: now,
            lastRefresh: now,
            hostName: "Demo Mac",
            appVersion: "1.8.0",
            accounts: accounts,
            identities: identities,
            proxy: proxy,
            canEditExtraUsage: true,
            googleSessionActivity: GoogleSessionActivity(active: 2, known: 5, lastUsed: now.addingTimeInterval(-45)),
            workWeek: WorkWeek(),
            subscriptions: subscriptions,
            claudeResets: claudeResets
        )
        return (snapshot, history)
    }

    private static func demoHistory(now: Date) -> History {
        var history = History()
        let calendar = Calendar.current
        for entry in weeks {
            let start = now.addingTimeInterval(entry.resetIn * 3600 - week)
            func activity(_ time: Date) -> Double {
                let parts = calendar.dateComponents([.weekday, .hour], from: time)
                let workday = (2...6).contains(parts.weekday ?? 1), hour = parts.hour ?? 0
                return workday && (9..<19).contains(hour) ? 1 : 0.06
            }
            let step: TimeInterval = 900
            let times = stride(from: now.addingTimeInterval(-History.retention + step), through: now, by: step).map { $0 }
            let current = times.filter { $0 >= start }.reduce(0) { $0 + activity($1) }
            let before = stride(from: start.addingTimeInterval(-week), to: start, by: step).reduce(0) { $0 + activity($1) }
            var samples: [Sample] = []
            var burned = 0.0
            var earlier = stride(from: start.addingTimeInterval(-week), to: times[0], by: step)
                .reduce(0) { $0 + activity($1) }
            for time in times {
                var values: [String: Double]
                if time < start {
                    earlier += activity(time)
                    values = ["7d": (entry.previous * earlier / max(before, 1)).rounded()]
                } else {
                    burned += activity(time)
                    let progress = pow(burned / max(current, 1), entry.ramp)
                    values = ["7d": (entry.used * progress).rounded()]
                    if entry.id == personal { values["7d.fable"] = (44 * pow(burned / max(current, 1), 1.6)).rounded() }
                }
                if samples.last?.values != values
                    || time.timeIntervalSince(samples.last?.time ?? .distantPast) >= History.heartbeat {
                    samples.append(Sample(time: time, values: values))
                }
            }
            history.accounts[entry.id] = samples
        }
        return history
    }
}
