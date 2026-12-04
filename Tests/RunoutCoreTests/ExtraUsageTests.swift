import Foundation
import Testing
@testable import RunoutCore

private func at(_ text: String) -> Date {
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = TimeZone(identifier: "Europe/Paris")!
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    return formatter.date(from: text)!
}

@Suite struct ExtraUsageTests {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("runout-xu-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func formatsMoneyInFullAndCompactForms() {
        #expect(Format.money(0, currency: "USD", exponent: 2) == "$0.00")
        #expect(Format.money(14.35, currency: "USD", exponent: 2) == "$14.35")
        #expect(Format.money(10_000, currency: "USD", exponent: 2) == "$10,000.00")
        #expect(Format.money(12.5, currency: "EUR", exponent: 2) == "€12.50")
        #expect(Format.money(500, currency: "JPY", exponent: 0) == "¥500")
        #expect(Format.money(12.34, currency: "CHF", exponent: 2) == "12.34 CHF")
        #expect(Format.money(10, currency: "USD", exponent: -1) == "—")

        #expect(Format.money(0, currency: "USD", exponent: 2, compact: true) == "$0")
        #expect(Format.money(4.5, currency: "USD", exponent: 2, compact: true) == "$4.50")
        #expect(Format.money(14.35, currency: "USD", exponent: 2, compact: true) == "$14")
        #expect(Format.money(1_500, currency: "USD", exponent: 2, compact: true) == "$1.5k")
        #expect(Format.money(10_000, currency: "USD", exponent: 2, compact: true) == "$10k")
        // Extreme values must never trap in Int(Double).
        #expect(!Format.money(1e25, currency: "USD", exponent: 2, compact: true).isEmpty)
    }

    @Test func parsesExtraUsageFieldsPerAccountThresholdsAndApiKeyCredits() throws {
        let nowMs = 1_796_382_500_000.0
        let resetMs = 1_796_637_600_000.0
        let json = """
        {
          "server": { "version": "1.1.31", "port": 3456 },
          "switchThreshold": 0.98,
          "switchThresholds": { "default": 0.98, "unified7d": 0.96 },
          "currentAccounts": { "anthropic": "team@example.com" },
          "probe": {
            "enabled": true,
            "intervalSeconds": 120,
            "accounts": [
              { "name": "team@example.com", "status": "ok", "lastProbedAt": "2026-12-04T11:08:00Z" },
              { "name": "personal@example.com", "status": "ok", "lastProbedAt": "2026-12-04T11:08:00Z" },
              { "name": "console-key", "status": "not-applicable" }
            ]
          },
          "accounts": [
            {
              "name": "team@example.com",
              "type": "oauth",
              "provider": "anthropic",
              "status": "active",
              "unavailable": "quota",
              "allowExtraUsage": true,
              "preferExtraUsage": false,
              "onExtraUsage": true,
              "maxSpend": 10000,
              "fallbackTier": "paid",
              "switchThreshold": { "unified7d": 0.95, "unified7dFable": 0.85 },
              "quota": {
                "unified5h": 0,
                "unified7d": 1.04,
                "unified5hReset": \(resetMs),
                "unified7dReset": \(resetMs),
                "unified5hSeenAt": \(nowMs),
                "unified7dSeenAt": \(nowMs),
                "sessionWindowStated": true,
                "scopedWeekly": { "fable": { "utilization": 0.22, "resetAt": \(resetMs) } },
                "spend": {
                  "enabled": true,
                  "usedMinor": 1435,
                  "limitMinor": null,
                  "currency": "USD",
                  "exponent": 2,
                  "userDisabled": false,
                  "disabledReason": null
                }
              }
            },
            {
              "name": "personal@example.com",
              "type": "oauth",
              "provider": "anthropic",
              "status": "active",
              "allowExtraUsage": false,
              "onExtraUsage": false,
              "quota": {
                "unified7d": 0.50,
                "unified7dReset": \(resetMs),
                "unified7dSeenAt": \(nowMs),
                "sessionWindowStated": false,
                "spend": {
                  "enabled": true,
                  "usedMinor": 0,
                  "limitMinor": 50000,
                  "currency": "USD",
                  "exponent": 2,
                  "userDisabled": false,
                  "disabledReason": null
                }
              }
            },
            {
              "name": "console-key",
              "type": "apikey",
              "provider": "anthropic",
              "status": "active",
              "quota": {},
              "credit": {
                "source": "admin",
                "estimate": false,
                "currency": "USD",
                "exponent": 2,
                "amountMinor": 20000,
                "spentMinor": 2345,
                "remainingMinor": 17655,
                "exceededMinor": 0,
                "usedFraction": 0.11725,
                "cycleStart": "2026-12-01T00:00:00.000Z",
                "cycleEnd": "2027-01-01T00:00:00.000Z",
                "asOf": "2026-12-04T11:05:00.000Z",
                "incomplete": null,
                "error": null
              }
            }
          ]
        }
        """

        let (accounts, proxy) = try TeamClaudeStatus.parse(Data(json.utf8), config: AppConfig())
        #expect(accounts.count == 3)
        #expect(proxy.threshold == 98)

        let team = accounts[0]
        #expect(!team.isApiKey)
        #expect(team.switchThreshold == 95)
        #expect(team.effectiveThreshold(for: "7d", proxyThreshold: proxy.threshold) == 95)
        #expect(team.effectiveThreshold(for: "5h", proxyThreshold: proxy.threshold) == 98)
        #expect(team.effectiveThreshold(for: "7d.fable", proxyThreshold: proxy.threshold) == 85)
        #expect(team.window("7d")?.used == 104)
        let xu = try #require(team.extraUsageInfo)
        #expect(xu.state == .billing)
        #expect(xu.enabled)
        #expect(xu.allowed)
        #expect(xu.active)
        #expect(xu.maxSpend == 10_000)
        #expect(xu.usedMajor == 14.35)
        #expect(xu.effectiveCapMajor == 10_000)
        #expect(xu.compactSpendSummary == "$14 / $10k")
        #expect(team.isBillingExtraUsage)
        #expect(team.hasPaidFallback)

        let personal = accounts[1]
        // Inherits fleet switchThresholds.unified7d (96%) rather than scalar switchThreshold (98%).
        #expect(personal.switchThreshold == 96)
        let pxu = try #require(personal.extraUsageInfo)
        #expect(pxu.state == .availableNotArmed)
        #expect(pxu.limitMajor == 500)
        #expect(!personal.hasPaidFallback)

        let apiKey = accounts[2]
        #expect(apiKey.isApiKey)
        #expect(apiKey.windows.isEmpty)
        let credit = try #require(apiKey.credit)
        #expect(credit.source == "admin")
        #expect(!credit.isEstimate)
        #expect(credit.remainingMajor == 176.55)
        #expect(credit.compactBalance == "$177 left")
        #expect(credit.sourceLabel == "org cost report")
    }

    @Test func apiKeyAccountsDoNotBreakClaudePoolLaneOrRunway() throws {
        let now = at("2026-11-12 14:00")
        var sub = AccountSnapshot(id: "sub@example.com", provider: .claude)
        sub.fetchedAt = now
        sub.windows = [LimitWindow(id: "7d", title: "Weekly", used: 60, resetsAt: at("2026-11-15 19:00"),
                                   duration: 7 * 86_400)]

        var key = AccountSnapshot(id: "console-key", provider: .claude)
        key.kind = .apiKey
        key.fetchedAt = now
        key.credit = PrepaidCredit(source: "local", isEstimate: true, amountMinor: 20_000, spentMinor: 5_000,
                                   remainingMinor: 15_000, exceededMinor: 0, usedFraction: 0.25)

        let lanes = CapacityLane.build(accounts: [sub, key], proxyThreshold: 98) { $0.id }
        #expect(lanes.count == 1)
        #expect(lanes[0].accounts.map(\.id) == ["sub@example.com"])
        #expect(lanes[0].weeklyLeft(at: now) == 40)

        let history = History(accounts: [
            "sub@example.com": [
                Sample(time: at("2026-11-12 09:00"), values: ["7d": 50]),
                Sample(time: at("2026-11-12 14:00"), values: ["7d": 60]),
            ],
        ])
        let runOut = PoolRunOut.make(accounts: [sub, key], history: history, now: now, threshold: 98,
                                     week: WorkWeek())
        #expect(runOut != nil)

        let summary = PoolSummary.make(accounts: [sub, key], history: history, now: now, threshold: 98)
        #expect(summary.claudeLeft == 40)
        #expect(!summary.exhausted)
    }

    @Test func perAccountSwitchThresholdGovernsLaneAndRunway() throws {
        let now = at("2026-11-12 14:00")
        var early = AccountSnapshot(id: "early@example.com", provider: .claude)
        early.fetchedAt = now
        early.switchThreshold = 90
        early.windows = [LimitWindow(id: "7d", title: "Weekly", used: 90, resetsAt: at("2026-11-15 19:00"),
                                     duration: 7 * 86_400)]

        let lanes = CapacityLane.build(accounts: [early], proxyThreshold: 98) { $0.id }
        #expect(lanes[0].weeklyLeft(at: now) == 0)
        #expect(lanes[0].openAccountsCount(at: now) == 0)

        let history = History(accounts: [
            "early@example.com": [
                Sample(time: at("2026-11-12 09:00"), values: ["7d": 80]),
                Sample(time: at("2026-11-12 14:00"), values: ["7d": 90]),
            ],
        ])
        let runOut = try #require(PoolRunOut.make(lane: lanes[0], history: history, now: now, week: WorkWeek()))
        #expect(runOut.at == now)
        #expect(runOut.state == .critical)
    }

    @Test func alertsCoverBillingTransitionsSpendCapAndPaidFallback() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func makeAccount(used: Double, active: Bool, capped: Bool = false, at: Date) -> AccountSnapshot {
            var a = AccountSnapshot(id: "team@example.com", provider: .claude)
            a.fetchedAt = at
            a.windows = [LimitWindow(id: "7d", title: "Weekly", used: used,
                                     resetsAt: at.addingTimeInterval(86_400), duration: 7 * 86_400)]
            a.unavailable = capped ? "spend-capped" : (used >= 98 ? "quota" : nil)
            a.extraUsageInfo = ExtraUsage(
                enabled: true,
                usedMinor: capped ? 100_000 : (active ? 1_250 : 0),
                limitMinor: nil,
                currency: "USD",
                exponent: 2,
                allowed: true,
                active: active,
                maxSpend: 1_000
            )
            return a
        }

        // Baseline: under limit, armed, not billing.
        let (state1, notices1) = Alerts.evaluate(
            accounts: [makeAccount(used: 92, active: false, at: now)],
            proxyUp: true, latestTeamClaude: nil, installedTeamClaude: "1.1.31",
            previous: nil, now: now, label: { _ in "Work" }
        )
        #expect(notices1.isEmpty)
        #expect(state1.billingAccounts == [])

        // Hits 98% and starts billing: tailored included-quota notice + billing-started notice.
        let t2 = now.addingTimeInterval(60)
        let (state2, notices2) = Alerts.evaluate(
            accounts: [makeAccount(used: 100, active: true, at: t2)],
            proxyUp: true, latestTeamClaude: nil, installedTeamClaude: "1.1.31",
            previous: state1, now: t2, label: { _ in "Work" }
        )
        #expect(notices2.contains { $0.title == "Included Claude quota spent" && $0.body.contains("Work") })
        #expect(notices2.contains { $0.title == "Work — extra usage billing" && $0.body.contains("$12 / $1k") })
        #expect(state2.billingAccounts == ["team@example.com"])

        // Hits spend cap and stops billing: fires spend-cap alert, NOT false "back on included quota".
        let t3 = now.addingTimeInterval(120)
        let (state3, notices3) = Alerts.evaluate(
            accounts: [makeAccount(used: 100, active: false, capped: true, at: t3)],
            proxyUp: true, latestTeamClaude: nil, installedTeamClaude: "1.1.31",
            previous: state2, now: t3, label: { _ in "Work" }
        )
        #expect(!notices3.contains { $0.title == "Work — back on included quota" })
        #expect(notices3.contains { $0.title == "Work — spend cap reached" })
        #expect(state3.spendCappedAccounts == ["team@example.com"])

        // Disabling billing while still at 100% says "billing stopped", not "back on included quota".
        let t4 = now.addingTimeInterval(180)
        let (state4, notices4) = Alerts.evaluate(
            accounts: [makeAccount(used: 100, active: false, capped: false, at: t4)],
            proxyUp: true, latestTeamClaude: nil, installedTeamClaude: "1.1.31",
            previous: state2, now: t4, label: { _ in "Work" }
        )
        #expect(notices4.contains { $0.title == "Work — extra usage billing stopped" })
        #expect(!notices4.contains { $0.title == "Work — back on included quota" })
        #expect(state4.billingAccounts == [])

        // Stopping billing after quota resets says "back on included quota".
        let t5 = now.addingTimeInterval(240)
        let (_, notices5) = Alerts.evaluate(
            accounts: [makeAccount(used: 5, active: false, capped: false, at: t5)],
            proxyUp: true, latestTeamClaude: nil, installedTeamClaude: "1.1.31",
            previous: state2, now: t5, label: { _ in "Work" }
        )
        #expect(notices5.contains { $0.title == "Work — back on included quota" })

        // Legacy AlertState JSON without new fields still decodes cleanly.
        let legacy = try JSONDecoder().decode(AlertState.self, from: Data(#"{"tiers":{},"exhausted":false}"#.utf8))
        #expect(legacy.billingAccounts == nil)
        #expect(legacy.spendCappedAccounts == nil)
    }

    @Test func spendCapStateStaysConsistentBetweenProxyFlagAllowedFlagAndZeroCap() throws {
        // Proxy reports unavailable == "spend-capped" while probe spend lags under maxSpend.
        let json = """
        {
          "server": { "version": "1.1.31", "port": 3456 },
          "accounts": [{
            "name": "team@example.com", "type": "oauth", "provider": "anthropic",
            "status": "active", "unavailable": "spend-capped",
            "allowExtraUsage": true, "onExtraUsage": false, "maxSpend": 100,
            "quota": {
              "unified7d": 1.0, "unified7dSeenAt": 1796382500000,
              "spend": { "enabled": true, "usedMinor": 9500, "limitMinor": null, "currency": "USD", "exponent": 2 }
            }
          }]
        }
        """
        let (accounts, _) = try TeamClaudeStatus.parse(Data(json.utf8), config: AppConfig())
        let acct = try #require(accounts.first)
        let xu = try #require(acct.extraUsageInfo)
        #expect(acct.isSpendCapped)
        #expect(xu.isSpendCapped)
        #expect(xu.state == .spendCapped)

        // Disabled local opt-in must not read as spendCapped even with prior spend >= maxSpend.
        let disabledWithSpend = ExtraUsage(enabled: true, usedMinor: 50_000, limitMinor: nil,
                                           allowed: false, active: false, maxSpend: 100)
        #expect(!disabledWithSpend.isSpendCapped)
        #expect(disabledWithSpend.state == .availableNotArmed)

        // Zero cap blocks paid fallback and reports full cap fraction.
        let zeroCap = ExtraUsage(enabled: true, usedMinor: 0, limitMinor: nil,
                                 allowed: true, active: false, maxSpend: 0)
        #expect(zeroCap.isSpendCapped)
        #expect(zeroCap.capFraction == 1)
    }

    @Test func parsesMaxSpendInputs() {
        #expect(TeamClaudeExtraUsageConfig.parseMaxSpend("") == .some(nil))
        #expect(TeamClaudeExtraUsageConfig.parseMaxSpend("   ") == .some(nil))
        #expect(TeamClaudeExtraUsageConfig.parseMaxSpend("0") == .some(0))
        #expect(TeamClaudeExtraUsageConfig.parseMaxSpend("10000") == .some(10_000))
        #expect(TeamClaudeExtraUsageConfig.parseMaxSpend("$10,000") == .some(10_000))
        #expect(TeamClaudeExtraUsageConfig.parseMaxSpend("10k") == .some(10_000))
        #expect(TeamClaudeExtraUsageConfig.parseMaxSpend("1.5K") == .some(1_500))
        #expect(TeamClaudeExtraUsageConfig.parseMaxSpend("25.50") == .some(25.5))
        // European decimal comma and sub-cent normalization.
        #expect(TeamClaudeExtraUsageConfig.parseMaxSpend("€25,50") == .some(25.5))
        #expect(TeamClaudeExtraUsageConfig.parseMaxSpend("25.555") == .some(25.56))
        #expect(TeamClaudeExtraUsageConfig.formatInput(25.555) == "25.56")
        // Reject negative, malformed commas, and Int.max / overflow boundaries.
        #expect(TeamClaudeExtraUsageConfig.parseMaxSpend("-5") == nil)
        #expect(TeamClaudeExtraUsageConfig.parseMaxSpend("abc") == nil)
        #expect(TeamClaudeExtraUsageConfig.parseMaxSpend("10kk") == nil)
        #expect(TeamClaudeExtraUsageConfig.parseMaxSpend("10,00") == .some(10))
        #expect(TeamClaudeExtraUsageConfig.parseMaxSpend("1,2,3") == nil)
        #expect(TeamClaudeExtraUsageConfig.parseMaxSpend("9223372036854775807") == nil)
        #expect(TeamClaudeExtraUsageConfig.parseMaxSpend("1e25") == nil)
        #expect(TeamClaudeExtraUsageConfig.parseMaxSpend("1e307") == nil)
        #expect(TeamClaudeExtraUsageConfig.formatInput(Double(Int.max)) == "")
    }

    @Test func editsOnlyMatchingAnthropicOAuthAccountAndPreservesSecretsAndPermissions() throws {
        let home = try tempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let configDir = home.appendingPathComponent(".config")
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        let tcFile = configDir.appendingPathComponent("teamclaude.json")
        let localDashboard = "http://127.0.0.1:3456/teamclaude/dashboard"

        let initial = """
        {
          "proxy": { "port": 3456, "apiKey": "tc-proxy-secret", "trustLoopback": false },
          "switchThreshold": 0.98,
          "upstream": "https://api.anthropic.com",
          "accounts": [
            {
              "name": "team@example.com",
              "type": "oauth",
              "orgName": "Acme",
              "hasClaudeMax": false,
              "accessToken": "sk-ant-oauth-keep-me",
              "refreshToken": "sk-ant-refresh-keep-me",
              "expiresAt": 1796388945133
            },
            {
              "name": "team@example.com",
              "type": "oauth",
              "provider": "codex",
              "accessToken": "codex-token-keep-me"
            },
            {
              "name": "team@example.com",
              "type": "apikey",
              "apiKey": "sk-ant-api-keep-me"
            },
            {
              "name": "team@example.com",
              "apiKey": "sk-ant-untyped-api-keep-me"
            }
          ]
        }
        """
        try Data(initial.utf8).write(to: tcFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: tcFile.path)

        // Enable allowExtraUsage + 10k cap.
        let written = try TeamClaudeExtraUsageConfig.update(
            account: "team@example.com",
            settings: .init(allowExtraUsage: true, maxSpend: 10_000),
            dashboard: localDashboard,
            home: home.path,
            environment: [:]
        )
        #expect(written == tcFile.resolvingSymlinksInPath().path)

        let attrs = try FileManager.default.attributesOfItem(atPath: tcFile.path)
        #expect((attrs[.posixPermissions] as? Int) == 0o600)

        let updatedData = try Data(contentsOf: tcFile)
        let parsed = try JSONValue.parse(updatedData)
        #expect(parsed["proxy"]?["apiKey"]?.string == "tc-proxy-secret")
        #expect(parsed["proxy"]?["trustLoopback"]?.bool == false)
        #expect(parsed["upstream"]?.string == "https://api.anthropic.com")
        let accounts = try #require(parsed["accounts"]?.array)
        #expect(accounts.count == 4)
        // Matched Anthropic OAuth account updated; tokens preserved.
        #expect(accounts[0]["allowExtraUsage"]?.bool == true)
        #expect(accounts[0]["maxSpend"]?.double == 10_000)
        #expect(accounts[0]["accessToken"]?.string == "sk-ant-oauth-keep-me")
        #expect(accounts[0]["refreshToken"]?.string == "sk-ant-refresh-keep-me")
        #expect(accounts[0]["hasClaudeMax"]?.bool == false)
        // Same-email Codex, typed API-key, and untyped API-key entries untouched.
        #expect(accounts[1]["allowExtraUsage"] == nil)
        #expect(accounts[1]["accessToken"]?.string == "codex-token-keep-me")
        #expect(accounts[2]["allowExtraUsage"] == nil)
        #expect(accounts[2]["apiKey"]?.string == "sk-ant-api-keep-me")
        #expect(accounts[3]["allowExtraUsage"] == nil)
        #expect(accounts[3]["apiKey"]?.string == "sk-ant-untyped-api-keep-me")

        // Disable and clear cap removes both keys cleanly.
        try TeamClaudeExtraUsageConfig.update(
            account: "team@example.com",
            settings: .init(allowExtraUsage: false, maxSpend: nil),
            dashboard: localDashboard,
            home: home.path,
            environment: [:]
        )
        let cleared = try JSONValue.parse(try Data(contentsOf: tcFile))
        let clearedAcct = try #require(cleared["accounts"]?.array?.first)
        #expect(clearedAcct["allowExtraUsage"] == nil)
        #expect(clearedAcct["maxSpend"] == nil)
        #expect(clearedAcct["accessToken"]?.string == "sk-ant-oauth-keep-me")
    }

    @Test func rejectsRemoteMissingAmbiguousAndInvalidConfigEdits() throws {
        let home = try tempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let localDashboard = "http://127.0.0.1:3456/teamclaude/dashboard"

        #expect(throws: TeamClaudeExtraUsageConfig.EditError.notLocalProxy) {
            try TeamClaudeExtraUsageConfig.update(
                account: "a@example.com", settings: .init(allowExtraUsage: true, maxSpend: 100),
                dashboard: "https://proxy.example.com/teamclaude/dashboard", home: home.path, environment: [:]
            )
        }
        #expect(throws: TeamClaudeExtraUsageConfig.EditError.invalidMaxSpend) {
            try TeamClaudeExtraUsageConfig.update(
                account: "a@example.com", settings: .init(allowExtraUsage: true, maxSpend: -1),
                dashboard: localDashboard, home: home.path, environment: [:]
            )
        }
        #expect(throws: TeamClaudeExtraUsageConfig.EditError.invalidMaxSpend) {
            try TeamClaudeExtraUsageConfig.update(
                account: "a@example.com", settings: .init(allowExtraUsage: true, maxSpend: Double(Int.max)),
                dashboard: localDashboard, home: home.path, environment: [:]
            )
        }
        #expect(throws: TeamClaudeExtraUsageConfig.EditError.configNotFound) {
            try TeamClaudeExtraUsageConfig.update(
                account: "a@example.com", settings: .init(allowExtraUsage: true, maxSpend: nil),
                dashboard: localDashboard, home: home.path, environment: [:]
            )
        }

        let dupFile = home.appendingPathComponent("dup.json")
        try Data("""
        {"accounts":[
          {"name":"a@example.com","type":"oauth"},
          {"name":"a@example.com","type":"oauth","provider":"anthropic"}
        ]}
        """.utf8).write(to: dupFile)
        #expect(throws: TeamClaudeExtraUsageConfig.EditError.ambiguousAccount("a@example.com")) {
            try TeamClaudeExtraUsageConfig.update(
                account: "a@example.com", settings: .init(allowExtraUsage: true, maxSpend: nil),
                dashboard: localDashboard, home: home.path, environment: ["TEAMCLAUDE_CONFIG": dupFile.path]
            )
        }
        #expect(throws: TeamClaudeExtraUsageConfig.EditError.accountNotFound("other@example.com")) {
            try TeamClaudeExtraUsageConfig.update(
                account: "other@example.com", settings: .init(allowExtraUsage: true, maxSpend: nil),
                dashboard: localDashboard, home: home.path, environment: ["TEAMCLAUDE_CONFIG": dupFile.path]
            )
        }
    }

    @Test func generatesRemoteConfigSnippet() throws {
        let snippet = TeamClaudeExtraUsageConfig.configSnippet(
            account: "team\"special\"@example.com",
            settings: .init(allowExtraUsage: true, maxSpend: 10_000)
        )
        let parsed = try JSONValue.parse(Data(snippet.utf8))
        #expect(parsed["name"]?.string == "team\"special\"@example.com")
        #expect(parsed["allowExtraUsage"]?.bool == true)
        #expect(parsed["maxSpend"]?.double == 10_000)
    }

    @Test func perWindowThresholdsDriveTierFreeAgainAtHeadlineResetLaneAndAlerts() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let reset5h = now.addingTimeInterval(3_600)
        let reset7d = now.addingTimeInterval(3 * 86_400)
        let json = """
        {
          "server": { "version": "1.1.31", "port": 3456 },
          "switchThreshold": 0.98,
          "accounts": [{
            "name": "a@example.com", "type": "oauth", "provider": "anthropic", "status": "active",
            "switchThreshold": { "unified5h": 0.85, "unified7d": 0.98 },
            "quota": {
              "unified5h": 0.88, "unified5hReset": \(Int(reset5h.timeIntervalSince1970 * 1000)),
              "unified5hSeenAt": \(Int(now.timeIntervalSince1970 * 1000)),
              "unified7d": 0.90, "unified7dReset": \(Int(reset7d.timeIntervalSince1970 * 1000)),
              "unified7dSeenAt": \(Int(now.timeIntervalSince1970 * 1000))
            }
          }]
        }
        """
        let (accounts, proxy) = try TeamClaudeStatus.parse(Data(json.utf8), config: AppConfig())
        let acct = try #require(accounts.first)
        #expect(acct.switchThreshold == nil)
        #expect(acct.windowThresholds["5h"] == 85)
        let scalarLimit = acct.effectiveThreshold(proxyThreshold: proxy.threshold)
        #expect(scalarLimit == 98)

        // 5h is 88% >= 85% override -> account is .full and blocked until reset5h even though 7d (90%) < 98%.
        #expect(acct.tier(at: now, full: scalarLimit) == .full)
        #expect(acct.freeAgainAt(full: scalarLimit) == reset5h)
        #expect(acct.headlineReset(full: scalarLimit) == reset5h)

        let lanes = CapacityLane.build(accounts: accounts, proxyThreshold: proxy.threshold, label: \.id)
        #expect(lanes.count == 1)
        #expect(lanes[0].openAccountsCount(at: now) == 0)
        #expect(lanes[0].weeklyLeft(at: now) == 10)

        let summary = PoolSummary.make(accounts: accounts, history: History(), now: now, threshold: proxy.threshold)
        #expect(summary.exhausted)
        #expect(summary.freeAgainAt == reset5h)

        // Alerts see the transition into .full when 5h crosses its 85% override.
        var okAcct = acct
        okAcct.windows[0].used = 70
        okAcct.windows[1].used = 70
        let (state1, _) = Alerts.evaluate(
            accounts: [okAcct], proxyUp: true, latestTeamClaude: nil, installedTeamClaude: "1.1.31",
            previous: nil, now: now, label: { _ in "Personal" }, threshold: proxy.threshold
        )
        let t2 = now.addingTimeInterval(60)
        var fullAcct = acct
        fullAcct.fetchedAt = t2
        let (state2, notices) = Alerts.evaluate(
            accounts: [fullAcct], proxyUp: true, latestTeamClaude: nil, installedTeamClaude: "1.1.31",
            previous: state1, now: t2, label: { _ in "Personal" }, threshold: proxy.threshold
        )
        #expect(state2.tiers["a@example.com"] == .full)
        #expect(notices.contains { $0.title.contains("Personal") })
    }

    @Test func outOfCreditsAndBillingErrorSurfaceStateDisableFallbackAndAlert() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // 1. Proxy reports unavailable == "billing" while probe spend.enabled hasn't refreshed yet.
        let billingErrJSON = """
        {
          "server": { "version": "1.1.31", "port": 3456 },
          "accounts": [{
            "name": "team@example.com", "type": "oauth", "provider": "anthropic",
            "status": "active", "unavailable": "billing",
            "allowExtraUsage": true, "onExtraUsage": false, "maxSpend": 10000,
            "quota": {
              "unified7d": 1.0, "unified7dSeenAt": \(Int(now.timeIntervalSince1970 * 1000)),
              "spend": { "enabled": true, "usedMinor": 50000, "limitMinor": null, "currency": "USD", "exponent": 2 }
            }
          }]
        }
        """
        let (billingErrAccounts, _) = try TeamClaudeStatus.parse(Data(billingErrJSON.utf8), config: AppConfig())
        let errAcct = try #require(billingErrAccounts.first)
        #expect(errAcct.extraUsageInfo?.billingUnavailable == true)
        #expect(errAcct.extraUsageInfo?.state == .outOfCredits)
        #expect(errAcct.isOutOfCredits)
        #expect(!errAcct.hasPaidFallback)

        // 2. Probe reports disabled_reason == "out_of_credits" on an armed account -> .outOfCredits.
        let armedEmpty = ExtraUsage(enabled: false, usedMinor: 0, limitMinor: nil,
                                    disabledReason: "out_of_credits", allowed: true, active: false, maxSpend: 10_000)
        #expect(armedEmpty.state == .outOfCredits)
        #expect(!armedEmpty.canServePaidFallback)

        // 3. Unarmed accounts with disabledReason == "out_of_credits" (even with prior spend) stay quietly .off.
        let unarmedEmpty = ExtraUsage(enabled: false, usedMinor: 0, limitMinor: nil,
                                      disabledReason: "out_of_credits", allowed: false, active: false)
        #expect(unarmedEmpty.state == .off)
        let unarmedPriorSpendEmpty = ExtraUsage(enabled: false, usedMinor: 50_000, limitMinor: nil,
                                                disabledReason: "out_of_credits", allowed: false, active: false)
        #expect(unarmedPriorSpendEmpty.state == .off)

        // 4. Alert transition from billing -> out of credits fires out-of-credits notice, NOT duplicate "billing stopped".
        var billingAcct = AccountSnapshot(id: "team@example.com", provider: .claude)
        billingAcct.fetchedAt = now
        billingAcct.windows = [LimitWindow(id: "7d", title: "Weekly", used: 100,
                                           resetsAt: now.addingTimeInterval(86_400), duration: 7 * 86_400)]
        billingAcct.extraUsageInfo = ExtraUsage(enabled: true, usedMinor: 50_000, allowed: true, active: true,
                                                maxSpend: 10_000)
        let (s1, _) = Alerts.evaluate(
            accounts: [billingAcct], proxyUp: true, latestTeamClaude: nil, installedTeamClaude: "1.1.31",
            previous: nil, now: now, label: { _ in "Work" }
        )
        let t2 = now.addingTimeInterval(60)
        var emptyAcct = billingAcct
        emptyAcct.fetchedAt = t2
        emptyAcct.unavailable = "quota"
        emptyAcct.extraUsageInfo = ExtraUsage(enabled: false, usedMinor: 50_000, disabledReason: "out_of_credits",
                                              allowed: true, active: false, maxSpend: 10_000)
        let (s2, notices2) = Alerts.evaluate(
            accounts: [emptyAcct], proxyUp: true, latestTeamClaude: nil, installedTeamClaude: "1.1.31",
            previous: s1, now: t2, label: { _ in "Work" }
        )
        #expect(s2.outOfCreditsAccounts == ["team@example.com"])
        #expect(notices2.contains { $0.title == "Work — extra usage out of credits" })
        #expect(!notices2.contains { $0.title == "Work — extra usage billing stopped" })
        #expect(!notices2.contains { $0.title == "Work — back on included quota" })
    }
}
