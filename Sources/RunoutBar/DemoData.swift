import Foundation
import RunoutCore

/// Made-up accounts and usage for `--demo`: the app and its snapshots run without TeamClaude,
/// Codex, Google AI or any account. Every time is relative to now, so the data always looks current.
enum DemoData {
    static let personal = "ada@example.com"
    static let work = "work@example.com"
    static let team = "team@example.com"
    static let studio = AccountDefaults.codexPoolPrefix + "studio@example.com"
    static let lab = AccountDefaults.codexPoolPrefix + "lab@example.com"
    static let gemini = "google.gemini"
    static let thirdParty = "google.claude-and-gpt"

    static var config: AppConfig {
        var config = AppConfig()
        config.accounts = [
            personal: AccountStyle(letter: "P", label: "Personal", color: "#0a84ff", noFiveHourLimit: true),
            work: AccountStyle(letter: "W", label: "Work", color: "#bf5af2"),
            team: AccountStyle(letter: "T", label: "Team", color: "#30d1b2"),
            AppConfig.codexKey: AccountStyle(letter: "O", label: "Codex", color: "#ff6482"),
            studio: AccountStyle(letter: "S", label: "Studio", color: "#ff6482"),
            lab: AccountStyle(letter: "L", label: "Lab", color: "#ff9f0a"),
            gemini: AccountStyle(color: "#e09f00"),
            thirdParty: AccountStyle(color: "#64d2ff"),
        ]
        config.order = [personal, work, team, studio, lab, AppConfig.codexKey, gemini, thirdParty]
        return config
    }

    /// Weekly use now, hours until the weekly reset, and the use the week before ended on.
    private static let weeks: [(id: String, used: Double, resetIn: Double, previous: Double, ramp: Double)] = [
        (personal, 71, 52, 88, 1.0),
        (work, 26, 99, 61, 1.0),
        (team, 76, 25, 97, 1.0),
        (AppConfig.codexKey, 18, 121, 40, 1.0),
        (studio, 18, 121, 40, 1.0),
        (lab, 64, 71, 82, 1.0),
        (gemini, 62, 88, 58, 2.3),
        (thirdParty, 0, 143, 0, 1.0),
    ]
    private static let week: TimeInterval = 7 * 86_400

    static func accounts(now: Date, pooled: Bool = true) -> [AccountSnapshot] {
        weeks.compactMap { entry in
            let inPool = entry.id.hasPrefix(AccountDefaults.codexPoolPrefix)
            if pooled ? entry.id == AppConfig.codexKey : inPool { return nil }
            let reset = now.addingTimeInterval(entry.resetIn * 3600)
            let provider: Provider = entry.id == AppConfig.codexKey || inPool ? .codex
                : GoogleAI.isKey(entry.id) ? .google : .claude
            var account = AccountSnapshot(id: entry.id, provider: provider)
            account.fetchedAt = now
            account.windows = [LimitWindow(id: "7d", title: "Weekly", used: entry.used, resetsAt: reset, duration: week)]
            switch entry.id {
            case personal:
                account.windows[0].forecast = Forecast(ratePerHour: 2.4, reachesThresholdAt: now.addingTimeInterval(11.25 * 3600),
                                                       threshold: 98)
                account.windows.append(LimitWindow(id: "7d.fable", title: "Fable weekly", used: 44, resetsAt: reset,
                                                   duration: week))
                account.sessionNote = .noLimit
                account.routing = true
                account.sessions = 4
                account.knownSessions = 23
                account.recentRequests = 212
                account.totalRequests = 1840
                account.lastUsed = now.addingTimeInterval(-8)
                account.tokens = TokenTotals(input: 410_000, output: 1_300_000, cacheRead: 196_000_000, cacheCreation: 9_400_000)
                account.recentModels = ["claude-opus-5-5", "claude-fable-5-2", "claude-haiku-5-5"]
                account.extraUsage = false
                account.spend = "$0.00 spent"
                account.extraUsageInfo = ExtraUsage(enabled: false, usedMinor: 0, limitMinor: nil, currency: "USD",
                                                    exponent: 2, userDisabled: true, readAt: now)
                account.resets = ResetCredits(available: 3, usableNow: 3, fableOnly: 2,
                                              nextExpiry: now.addingTimeInterval(23 * 86_400), seenAt: now)
                account.signIn = SignIn(holder: .teamclaude, account: entry.id, expiresAt: now.addingTimeInterval(26 * 86_400))
            case work:
                account.windows.insert(LimitWindow(id: "5h", title: "5-hour", used: 41,
                                                   resetsAt: now.addingTimeInterval(2.6 * 3600), duration: 5 * 3600), at: 0)
                account.sessions = 1
                account.knownSessions = 9
                account.recentRequests = 38
                account.totalRequests = 620
                account.lastUsed = now.addingTimeInterval(-340)
                account.tokens = TokenTotals(input: 96_000, output: 280_000, cacheRead: 41_000_000, cacheCreation: 2_100_000)
                account.recentModels = ["claude-sonnet-5-5"]
                account.extraUsage = true
                account.spend = "$0.00 spent"
                account.extraUsageInfo = ExtraUsage(enabled: true, usedMinor: 0, limitMinor: nil, currency: "USD",
                                                    exponent: 2, allowed: true, active: false, maxSpend: 10_000, readAt: now)
                account.resets = ResetCredits(available: 1, usableNow: 1, nextExpiry: now.addingTimeInterval(40 * 86_400),
                                              seenAt: now)
                account.signIn = SignIn(holder: .teamclaude, account: entry.id, expiresAt: now.addingTimeInterval(11 * 86_400))
            case team:
                account.windows.insert(LimitWindow(id: "5h", title: "5-hour", used: 12,
                                                   resetsAt: now.addingTimeInterval(4.1 * 3600), duration: 5 * 3600), at: 0)
                account.knownSessions = 14
                account.totalRequests = 2310
                account.lastUsed = now.addingTimeInterval(-3 * 3600)
                account.tokens = TokenTotals(input: 220_000, output: 610_000, cacheRead: 88_000_000, cacheCreation: 4_000_000)
                account.recentModels = ["claude-opus-5-5"]
                // Inside the warning window, so the demo shows a sign-in to renew.
                account.signIn = SignIn(holder: .teamclaude, account: entry.id, expiresAt: now.addingTimeInterval(52.4 * 3600))
            case studio, lab:
                let active = entry.id == studio
                account.title = active ? "studio@example.com" : "lab@example.com"
                account.plan = active ? "Pro" : "Plus"
                account.routing = active
                account.sessions = active ? 2 : 0
                account.knownSessions = active ? 8 : 5
                account.lastUsed = now.addingTimeInterval(active ? -28 : -5200)
                account.recentRequests = active ? 49 : 0
                account.totalRequests = active ? 640 : 307
                account.recentModels = ["gpt-5.4"]
                account.signIn = SignIn(holder: .teamclaudeCodex, account: String(entry.id.dropFirst(AccountDefaults.codexPoolPrefix.count)))
                account.windows.insert(LimitWindow(id: "5h", title: "5-hour", used: active ? 27 : 99,
                                                   resetsAt: now.addingTimeInterval(active ? 7800 : 2100), duration: 5 * 3600), at: 0)
                if active { account.resets = ResetCredits(available: 2, seenAt: now) }
            case gemini:
                account.title = "Gemini"
                account.covers = "Gemini 4 Neon, Gemini 4 Carbon, Gemini 4 Argon"
                account.sessions = 2
                account.knownSessions = 5
                account.lastUsed = now.addingTimeInterval(-45)
                account.signIn = SignIn(holder: .google, account: GoogleAI.key)
                account.windows.insert(LimitWindow(id: "5h", title: "5-hour", used: 63,
                                                   resetsAt: now.addingTimeInterval(1.8 * 3600), duration: 5 * 3600), at: 0)
            case thirdParty:
                account.title = "Claude and GPT"
                account.covers = "Claude Opus 5.5, Claude Sonnet 5.5, GPT-OSS 120B"
                account.signIn = SignIn(holder: .google, account: GoogleAI.key)
                // Untouched since its last reset: nothing counts down.
                account.windows = [
                    LimitWindow(id: "5h", title: "5-hour", used: 0, resetsAt: nil, duration: 5 * 3600),
                    LimitWindow(id: "7d", title: "Weekly", used: 0, resetsAt: nil, duration: week),
                ]
            default:
                account.plan = "Pro"
                account.signIn = SignIn(holder: .codex, account: entry.id)
                account.resets = ResetCredits(
                    available: 2, nextExpiry: now.addingTimeInterval(12 * 86_400), seenAt: now,
                    grants: [ResetGrant(id: "demo-1", title: "Weekly reset", expiresAt: now.addingTimeInterval(12 * 86_400)),
                             ResetGrant(id: "demo-2", title: "Weekly reset", expiresAt: now.addingTimeInterval(33 * 86_400))])
            }
            return account
        }
    }

    static func proxy(now: Date, pooled: Bool = true) -> ProxySnapshot {
        var proxy = ProxySnapshot()
        proxy.up = true
        proxy.version = "1.1.34"
        proxy.uptime = 3.4 * 86_400
        proxy.pid = 4242
        proxy.probeInterval = 60
        proxy.activeSessions = pooled ? 7 : 5
        proxy.knownSessions = pooled ? 59 : 46
        proxy.currentAccount = personal
        let rows = accounts(now: now, pooled: pooled)
        proxy.codexSignIns = pooled ? rows.filter(\.isPooledCodex).compactMap(\.signIn)
            : [SignIn(holder: .teamclaudeCodex, account: "studio@example.com")]
        proxy.accountCount = rows.count { $0.provider == .claude } + proxy.codexSignIns.count
        proxy.eventLoopLagMs = 1.1
        proxy.eventLoopMaxLagMs = 18
        proxy.callbackLastSync = now.addingTimeInterval(-40)
        proxy.upstreamActive = 2
        proxy.tokens = TokenTotals(input: 726_000, output: 2_190_000, cacheRead: 325_000_000, cacheCreation: 15_500_000)
        proxy.activeContext = 412_000
        return proxy
    }

    /// Eight days of samples: use climbs during work hours, barely moves at night and at the
    /// weekend, and drops to zero at each weekly reset.
    static func history(now: Date) -> History {
        var history = History()
        let calendar = Calendar.current
        for entry in weeks {
            let start = now.addingTimeInterval(entry.resetIn * 3600 - week)
            func activity(_ time: Date) -> Double {
                let parts = calendar.dateComponents([.weekday, .hour], from: time)
                let workday = (2...6).contains(parts.weekday ?? 1), hour = parts.hour ?? 0
                return workday && (9..<19).contains(hour) ? 1 : 0.06
            }
            // Burn so far in the current week, and over the whole of the week before.
            let step: TimeInterval = 900
            let times = stride(from: now.addingTimeInterval(-History.retention + step), through: now, by: step).map { $0 }
            let current = times.filter { $0 >= start }.reduce(0) { $0 + activity($1) }
            let before = stride(from: start.addingTimeInterval(-week), to: start, by: step).reduce(0) { $0 + activity($1) }
            var samples: [Sample] = []
            var burned = 0.0, earlier = stride(from: start.addingTimeInterval(-week), to: times[0], by: step)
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
                if samples.last?.values != values || time.timeIntervalSince(samples.last?.time ?? .distantPast) >= History.heartbeat {
                    samples.append(Sample(time: time, values: values))
                }
            }
            history.accounts[entry.id] = samples
        }
        return history
    }

    /// What TeamClaude would list for a demo Claude or pooled Codex account.
    static func resets(now: Date, provider: Provider = .claude) -> ClaudeResetStatus? {
        func millis(_ days: Double) -> Double { now.addingTimeInterval(days * 86_400).timeIntervalSince1970 * 1000 }
        if provider == .codex {
            let json = """
            {"ok": true, "details": {"provider": "codex", "atLimit": false, "exhausted": [], "seenAt": \(millis(0)),
             "grants": [
              {"id": "RateLimitResetCredit_demo1", "kind": "codex", "label": "Weekly reset", "resetsLeft": 1,
               "resetsTotal": null, "clears": [], "endsAt": \(millis(12)), "next": false, "blocked": null,
               "warnings": ["weekly window is not exhausted"]},
              {"id": "RateLimitResetCredit_demo2", "kind": "codex", "label": "Weekly reset", "resetsLeft": 1,
               "resetsTotal": null, "clears": [], "endsAt": \(millis(33)), "next": false, "blocked": null,
               "warnings": ["weekly window is not exhausted"]}]}}
            """
            return try? ClaudeResets.parseStatus(JSONValue.parse(Data(json.utf8)), now: now)
        }
        let json = """
        {"ok": true, "eligible": true, "atLimit": false, "exhausted": [], "nextGrantId": "demo-weekly", "grants": [
          {"id": "demo-weekly", "kind": "weekly", "resetsLeft": 1, "resetsTotal": 1,
           "clears": ["seven_day", "seven_day_overage_included"], "endsAt": \(millis(23)), "usableNow": true, "paused": false},
          {"id": "demo-fable", "kind": "fable", "resetsLeft": 2, "resetsTotal": 2,
           "clears": ["seven_day_overage_included"], "endsAt": \(millis(112)), "usableNow": true, "paused": false}]}
        """
        return try? ClaudeResets.parseStatus(JSONValue.parse(Data(json.utf8)), now: now)
    }
}
