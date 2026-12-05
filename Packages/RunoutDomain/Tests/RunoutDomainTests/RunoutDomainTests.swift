import Foundation
import Testing
@testable import RunoutDomain

@Suite struct RunoutDomainTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func companionSnapshotAndWidgetSnapshotRoundTrip() throws {
        let (snapshot, history) = DemoSnapshot.make(now: now)
        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(CompanionSnapshot.self, from: data)
        #expect(decoded == snapshot)

        let widget = WidgetSnapshot.from(snapshot, history: history, now: now)
        let widgetData = try JSONEncoder().encode(widget)
        let decodedWidget = try JSONDecoder().decode(WidgetSnapshot.self, from: widgetData)
        #expect(decodedWidget == widget)
        #expect(widgetData.count < 3800)
        #expect(!widget.lanes.isEmpty)
        #expect(widget.accounts.count == snapshot.accounts.count)
    }

    @Test func pairingPayloadRoundTripsURLAndJSON() throws {
        let original = PairingPayload(
            tailscaleURL: "https://mac.tailnet.ts.net:8445",
            localURL: "http://192.168.1.42:47890",
            token: "secret_token_123",
            hostName: "Robin's Mac"
        )
        let url = try #require(original.deepLinkURL)
        #expect(PairingPayload(url: url) == original)
        #expect(PairingPayload(qrString: url.absoluteString) == original)

        let jsonString = String(decoding: try JSONEncoder().encode(original), as: UTF8.self)
        #expect(PairingPayload(qrString: jsonString) == original)
    }

    @Test func alertPreferencesQuietHoursHandlesMidnightWrap() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let prefs = AlertPreferences(quietHoursEnabled: true, quietStartMinutes: 23 * 60, quietEndMinutes: 7 * 60)

        let late = cal.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 23, minute: 30))!
        let early = cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 6, minute: 15))!
        let noon = cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 12, minute: 0))!
        #expect(prefs.isInQuietHours(at: late, calendar: cal))
        #expect(prefs.isInQuietHours(at: early, calendar: cal))
        #expect(!prefs.isInQuietHours(at: noon, calendar: cal))
    }

    @Test func runwayAndLowRemainingAlertsFireWithHysteresis() {
        let prefs = AlertPreferences(lowRemainingThreshold: 20)
        let reset1 = now.addingTimeInterval(3 * 86_400)
        func global(used: Double, state: PoolRunOut.State, reset: Date = reset1) -> (AccountSnapshot, GlobalRunOut) {
            var acct = AccountSnapshot(id: "ada@example.com", provider: .claude)
            acct.fetchedAt = now
            acct.windows = [LimitWindow(id: "7d", title: "Weekly", used: used, resetsAt: reset, duration: 7 * 86_400)]
            let lane = CapacityLane(id: "claude", provider: .claude, title: "Claude",
                                    kind: .pooled(proxy: "TeamClaude", switchThreshold: 98),
                                    accounts: [acct], threshold: 98)
            let runOut = PoolRunOut(at: state == .lasts ? nil : now.addingTimeInterval(3600),
                                    target: now.addingTimeInterval(2 * 86_400),
                                    ratePerWorkHour: 3, measuredOver: 4 * 3600,
                                    budgetPerWorkHour: 1.5, state: state)
            let entry = LaneRunOut(lane: lane, runOut: runOut, weeklyLeft: 100 - used,
                                   openAccounts: 1, bankedResets: 0)
            return (acct, GlobalRunOut(lanes: [entry], target: runOut.target,
                                       bottleneck: state >= .short ? entry : nil,
                                       shortCount: state >= .short ? 1 : 0, state: state))
        }

        let (a0, g0) = global(used: 40, state: .lasts)
        let (s1, n1) = Alerts.evaluate(accounts: [a0], proxyUp: true, latestTeamClaude: nil,
                                       installedTeamClaude: nil, previous: nil, now: now,
                                       label: { _ in "Personal" }, globalRunOut: g0, preferences: prefs)
        #expect(n1.isEmpty)

        // Worsens to short and drops below 20% remaining.
        let (a1, g1) = global(used: 82, state: .short)
        let (s2, n2) = Alerts.evaluate(accounts: [a1], proxyUp: true, latestTeamClaude: nil,
                                       installedTeamClaude: nil, previous: s1, now: now.addingTimeInterval(60),
                                       label: { _ in "Personal" }, globalRunOut: g1, preferences: prefs)
        #expect(n2.contains { $0.category == .runway && $0.interruption == .active })
        #expect(n2.contains { $0.category == .lowRemaining })

        // Staying at 81% (19% left) does NOT re-fire; wobbling to 78% (22% left, within 5% hysteresis) does NOT clear.
        let (a2, g2) = global(used: 78, state: .short)
        let (s3, n3) = Alerts.evaluate(accounts: [a2], proxyUp: true, latestTeamClaude: nil,
                                       installedTeamClaude: nil, previous: s2, now: now.addingTimeInterval(120),
                                       label: { _ in "Personal" }, globalRunOut: g2, preferences: prefs)
        #expect(n3.isEmpty)

        // Worsens to critical.
        let (a3, g3) = global(used: 85, state: .critical)
        let (_, n4) = Alerts.evaluate(accounts: [a3], proxyUp: true, latestTeamClaude: nil,
                                      installedTeamClaude: nil, previous: s3, now: now.addingTimeInterval(180),
                                      label: { _ in "Personal" }, globalRunOut: g3, preferences: prefs)
        #expect(n4.contains { $0.category == .runway && $0.interruption == .timeSensitive })
    }

    @Test func bankedResetExpiryAndSubscriptionAndUnderUtilizationAndPrepaidAlerts() {
        let prefs = AlertPreferences()

        func makeAccounts(resetGrantIn: TimeInterval, weeklyUsed: Double, weeklyResetIn: TimeInterval,
                          creditFraction: Double, creditCycleIn: TimeInterval) -> [AccountSnapshot] {
            var claude = AccountSnapshot(id: "ada@example.com", provider: .claude)
            claude.fetchedAt = now
            claude.windows = [LimitWindow(id: "7d", title: "Weekly", used: weeklyUsed,
                                          resetsAt: now.addingTimeInterval(weeklyResetIn), duration: 7 * 86_400)]
            claude.resets = ResetCredits(
                available: 1,
                nextExpiry: now.addingTimeInterval(resetGrantIn),
                grants: [ResetGrant(id: "g1", title: "Weekly gift", expiresAt: now.addingTimeInterval(resetGrantIn))]
            )

            var api = AccountSnapshot(id: "console-key", provider: .claude)
            api.kind = .apiKey
            api.fetchedAt = now
            api.credit = PrepaidCredit(
                source: "admin", isEstimate: false, amountMinor: 10_000,
                spentMinor: 10_000 * creditFraction,
                remainingMinor: max(0, 10_000 * (1 - creditFraction)),
                exceededMinor: creditFraction > 1 ? 10_000 * (creditFraction - 1) : 0,
                usedFraction: creditFraction,
                cycleEnd: now.addingTimeInterval(creditCycleIn)
            )
            return [claude, api]
        }

        let subDate = now.addingTimeInterval(10 * 86_400)
        func sub(daysLeft: Double, status: SubscriptionRecord.Status = .canceling) -> [String: SubscriptionRecord] {
            [
                "ada@example.com": SubscriptionRecord(
                    id: "ada@example.com",
                    planName: "Claude Max",
                    status: status,
                    renewsAt: now.addingTimeInterval(daysLeft * 86_400),
                    endsAt: now.addingTimeInterval(daysLeft * 86_400),
                    priceMinor: 20_000
                ),
            ]
        }
        _ = subDate

        // Baseline: everything comfortable (> 7d reset expiry, 30h weekly reset, 50% credit, 10d sub).
        let baseAccounts = makeAccounts(resetGrantIn: 10 * 86_400, weeklyUsed: 30, weeklyResetIn: 30 * 3600,
                                        creditFraction: 0.5, creditCycleIn: 10 * 86_400)
        let (s1, n1) = Alerts.evaluate(accounts: baseAccounts, proxyUp: true, latestTeamClaude: nil,
                                       installedTeamClaude: nil, previous: nil, now: now,
                                       label: { $0 == "console-key" ? "API" : "Personal" },
                                       subscriptions: sub(daysLeft: 10), preferences: prefs)
        #expect(n1.isEmpty)

        // Step 2: grant <= 6d, weekly reset <= 12h with 30% used, credit 82%, cycle <= 2d, sub <= 6d.
        let step2Accounts = makeAccounts(resetGrantIn: 6 * 86_400, weeklyUsed: 30, weeklyResetIn: 12 * 3600,
                                         creditFraction: 0.82, creditCycleIn: 2 * 86_400)
        let (s2, n2) = Alerts.evaluate(accounts: step2Accounts, proxyUp: true, latestTeamClaude: nil,
                                       installedTeamClaude: nil, previous: s1, now: now.addingTimeInterval(60),
                                       label: { $0 == "console-key" ? "API" : "Personal" },
                                       subscriptions: sub(daysLeft: 6), preferences: prefs)
        #expect(n2.contains { $0.category == .bankedResetExpiry })
        #expect(n2.contains { $0.category == .underUtilization && $0.interruption == .passive })
        #expect(n2.contains { $0.category == .prepaidCredit && $0.body.contains("80%+") })
        #expect(n2.contains { $0.category == .prepaidCredit && $0.body.contains("renews") })
        #expect(n2.contains { $0.category == .subscription && $0.body.contains("cancels") })

        // Step 3: re-evaluating same weekly reset does NOT duplicate under-utilization; sub at 18h fires timeSensitive.
        let step3Accounts = makeAccounts(resetGrantIn: 12 * 3600, weeklyUsed: 32, weeklyResetIn: 12 * 3600 - 120,
                                         creditFraction: 1.05, creditCycleIn: 12 * 3600)
        let (_, n3) = Alerts.evaluate(accounts: step3Accounts, proxyUp: true, latestTeamClaude: nil,
                                      installedTeamClaude: nil, previous: s2, now: now.addingTimeInterval(120),
                                      label: { $0 == "console-key" ? "API" : "Personal" },
                                      subscriptions: sub(daysLeft: 0.75), preferences: prefs)
        #expect(!n3.contains { $0.category == .underUtilization })
        #expect(n3.contains { $0.category == .bankedResetExpiry && $0.interruption == .active })
        #expect(n3.contains { $0.category == .prepaidCredit && $0.interruption == .timeSensitive })
        #expect(n3.contains { $0.category == .subscription && $0.interruption == .timeSensitive })
    }
}
