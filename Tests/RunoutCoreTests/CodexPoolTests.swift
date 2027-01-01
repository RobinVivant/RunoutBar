import Foundation
import Testing
@testable import RunoutCore

@Suite struct CodexPoolTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func recentCodexModelsKeepTheVersionAndVariant() {
        #expect(Format.modelName("gpt-5.4") == "GPT-5.4")
        #expect(Format.modelName("gpt-5.4-mini") == "GPT-5.4-mini")
    }

    @Test func twoSubscriptionsBecomeAnIndependentPool() throws {
        let data = Data("""
        {
          "switchThreshold": 0.96, "currentAccount": "studio", "currentIndexes": {"anthropic": 0, "codex": 3},
          "currentAccounts": {"anthropic": "ada@example.com", "codex": "studio"},
          "accounts": [
            {"provider":"anthropic","type":"oauth","name":"ada@example.com"},
            {"provider":"codex","type":"oauth","name":"off","disabled":true},
            {"provider":"codex","type":"oauth","name":"ada@example.com","sessions":2,
             "switchThreshold":{"unified5h":0.83,"unified7d":0.95},
             "quota":{"unified5h":0.84,"unified5hSeenAt":1800000000000,
                      "unified7d":0.7,"unified7dReset":1800400000000,"unified7dSeenAt":1800000000000,
                      "planType":"self_serve_business_prolite","resetCredits":{"available":2,"applicable":1}}},
            {"provider":"codex","type":"oauth","name":"studio","quota":{"sessionWindowStated":false,
             "unified7d":0.1,"unified7dSeenAt":1800000000000,"planType":"pro"}}
          ]
        }
        """.utf8)
        let (accounts, proxy) = try TeamClaudeStatus.parse(data, config: AppConfig())
        #expect(accounts.filter(\.routing).map(\.id) == ["ada@example.com", "codex:studio"])
        #expect(proxy.codexSignIns.map(\.account) == ["ada@example.com", "studio"])
        let codex = accounts.filter { $0.provider == .codex }
        #expect(codex.map(\.id) == ["codex:ada@example.com", "codex:studio"])
        let ada = try #require(codex.first)
        #expect(ada.signIn?.holder == .teamclaudeCodex)
        #expect(ada.signIn?.account == "ada@example.com")
        #expect(ada.switchName == nil)
        #expect(accounts.first?.switchName == nil)
        #expect(codex.last?.switchName == "studio")
        #expect(ada.signIn?.accountID(in: accounts) == ada.id)
        #expect(ada.signIn?.accountID(in: [accounts[0]]) == nil)
        #expect(!accounts[0].canManageClaudeResets)
        #expect(!ada.canManageClaudeResets)
        #expect(ada.sessions == 2)
        #expect(ada.weekly?.used == 70)
        #expect(ada.plan == "Business Prolite")
        #expect(ada.resets?.available == 2)
        #expect(ada.effectiveThreshold(for: "5h", proxyThreshold: 96) == 83)
        #expect(ada.effectiveThreshold(for: "7d", proxyThreshold: 96) == 95)
        #expect(codex.last?.sessionNote == .noLimit)
        let lanes = CapacityLane.build(accounts: accounts, proxyThreshold: proxy.threshold) { $0.id }
        #expect(lanes.map(\.id) == ["claude", "codex"])
        let pool = try #require(lanes.last)
        #expect(pool.kind.isPooled)
        #expect(pool.weeklyLeft(at: now) == 60)
        #expect(pool.openAccountsCount(at: now) == 1)
        #expect(pool.hasHeadroom(excluding: ada.id, at: now))
        #expect(!pool.hasHeadroom(excluding: "codex:studio", at: now))
    }

    @Test func oneEnabledSubscriptionKeepsTheDirectCLI() throws {
        let data = Data("""
        {"accounts":[{"provider":"codex","type":"oauth","name":"one"},
                     {"provider":"codex","type":"oauth","name":"off","disabled":true},
                     {"provider":"codex","type":"apikey","name":"key"}]}
        """.utf8)
        let (accounts, proxy) = try TeamClaudeStatus.parse(data, config: AppConfig())
        #expect(accounts.isEmpty)
        #expect(proxy.codexSignIns.map(\.account) == ["one"])
        let direct = AccountSnapshot(id: "openai", provider: .codex)
        #expect(direct.effectiveThreshold(proxyThreshold: 95) == 100)
    }

    @Test func nextCodexRouteCanDifferFromThePreviousSelection() throws {
        let data = Data("""
        {"currentIndexes":{"codex":0},"currentAccounts":{"codex":"a"},"defaultTargets":{"codex":"b"},
         "accounts":[{"provider":"codex","type":"oauth","name":"a","unavailable":"quota"},
                     {"provider":"codex","type":"oauth","name":"b"}]}
        """.utf8)
        let (accounts, proxy) = try TeamClaudeStatus.parse(data, config: AppConfig())
        #expect(accounts.filter(\.routing).map(\.id) == ["codex:b"])
        #expect(proxy.currentAccount == nil)
        var disabled = AppConfig()
        disabled.codex = ""
        #expect(try TeamClaudeStatus.parse(data, config: disabled).accounts.isEmpty)
    }

    @Test func malformedStatusCannotShrinkAPool() throws {
        for value in [#"{}"#, #"{"accounts":null}"#, #"{"accounts":[null]}"#,
                      #"{"accounts":[{"provider":"codex","type":"oauth"}]}"#] {
            #expect(throws: Error.self) { try TeamClaudeStatus.parse(Data(value.utf8), config: AppConfig()) }
        }
    }

    @Test func exhaustedAndSignInNoticesStayWithTheRightPool() throws {
        let data = Data("""
        {"accounts":[{"provider":"anthropic","type":"oauth","name":"a"},
                     {"provider":"codex","type":"oauth","name":"a","quota":{"sessionWindowStated":false,
                      "unified7d":1,"unified7dSeenAt":1800000000000}},
                     {"provider":"codex","type":"oauth","name":"b","quota":{"sessionWindowStated":false,
                      "unified7d":0.2,"unified7dSeenAt":1800000000000}}]}
        """.utf8)
        var (rows, _) = try TeamClaudeStatus.parse(data, config: AppConfig())
        func evaluate(_ old: AlertState?) -> (state: AlertState, notices: [Notice]) {
            Alerts.evaluate(accounts: rows, signIns: rows.compactMap(\.signIn), proxyUp: true,
                            latestTeamClaude: nil, installedTeamClaude: nil, previous: old, now: now, label: { $0 })
        }
        let baseline = evaluate(nil)
        #expect(baseline.state.codexExhausted == false)
        rows[2].windows[0].used = 99
        rows[2].error = "unavailable"
        let stale = evaluate(baseline.state)
        #expect(stale.state.codexExhausted == false)
        rows[2].error = nil
        rows[1].signIn?.failure = .init(code: "signed_out", detail: "Renew")
        let full = evaluate(stale.state)
        #expect(full.state.codexExhausted == true)
        #expect(!full.state.exhausted)
        #expect(full.notices.filter { $0.category == .poolExhausted }.map(\.title) == ["No Codex capacity left"])
        #expect(full.notices.first { $0.category == .signIn }?.accountID == "codex:a")
        #expect(evaluate(full.state).notices.isEmpty)
        var proxy = ProxySnapshot()
        proxy.up = true
        let snapshot = CompanionSnapshot(generatedAt: now, hostName: "test", appVersion: "1",
            accounts: rows, identities: [:], proxy: proxy)
        let roundTrip = try JSONDecoder().decode(CompanionSnapshot.self, from: JSONEncoder().encode(snapshot))
        #expect(roundTrip.accounts[1].switchName == nil)
        let widget = WidgetSnapshot.from(roundTrip, history: History(), now: now)
        #expect(widget.warningText?.hasPrefix("Codex · a") == true)
        #expect(widget.lanes.map(\.id) == ["claude", "codex"])
    }

    @Test func disambiguatedCodexNamesAllowRoutingResetsAndCleanLabels() throws {
        let data = Data("""
        {
          "currentIndexes": {"anthropic": 0, "codex": 2},
          "currentAccounts": {"anthropic": "ada@example.com", "codex": "studio@example.com (Codex)"},
          "defaultTargets": {"anthropic": "ada@example.com", "codex": "studio@example.com (Codex)"},
          "accounts": [
            {"provider":"anthropic","type":"oauth","name":"ada@example.com"},
            {"provider":"codex","type":"oauth","name":"ada@example.com (Codex)",
             "quota":{"sessionWindowStated":false,"unified7d":1,"unified7dSeenAt":1800000000000,
                      "resetCredits":{"available":1,"applicable":1}}},
            {"provider":"codex","type":"oauth","name":"studio@example.com (Codex)",
             "quota":{"sessionWindowStated":false,"unified7d":0.05,"unified7dSeenAt":1800000000000}}
          ]
        }
        """.utf8)
        let (accounts, proxy) = try TeamClaudeStatus.parse(data, config: AppConfig())
        #expect(accounts.count == 3)
        #expect(accounts.allSatisfy { !$0.ambiguousRoute })
        #expect(accounts.allSatisfy { $0.canManageProxyResets })
        #expect(accounts[0].switchName == "ada@example.com")
        #expect(accounts[1].id == "codex:ada@example.com (Codex)")
        #expect(accounts[1].switchName == "ada@example.com (Codex)")
        #expect(accounts[1].title == "ada@example.com")
        #expect(accounts[2].id == "codex:studio@example.com (Codex)")
        #expect(accounts[2].switchName == "studio@example.com (Codex)")
        #expect(accounts[2].title == "studio@example.com")
        #expect(accounts[2].routing)
        #expect(!CodexRouting.hasCodexNameCollision(accounts: accounts, proxy: proxy))

        var cfg = AppConfig()
        cfg.accounts["codex:ada@example.com"] = AccountStyle(letter: "A", label: "Work Codex", color: "#30d1b2")
        let styled = cfg.identity(for: accounts[1].id, provider: .codex, index: 1, title: accounts[1].title)
        #expect(styled.label == "Work Codex")
        #expect(styled.color == "#30d1b2")
        let signIn = try #require(accounts[1].signIn)
        #expect(Alerts.signInTitle(signIn, accounts: accounts) { id in
            let row = accounts.first { $0.id == id }
            return cfg.identity(for: id, provider: row?.provider ?? .codex, index: 1, title: row?.title).label
        } == "Codex · Work Codex")

        // When two Codex entries would collapse to the same stripped name, keep their distinguishing suffix.
        let dupeCodex = Data("""
        {"accounts":[
          {"provider":"codex","type":"oauth","name":"ada@example.com"},
          {"provider":"codex","type":"oauth","name":"ada@example.com (Codex)"}
        ]}
        """.utf8)
        let (dupeRows, _) = try TeamClaudeStatus.parse(dupeCodex, config: AppConfig())
        #expect(dupeRows.map(\.title) == ["ada@example.com", "ada@example.com (Codex)"])
    }
}
