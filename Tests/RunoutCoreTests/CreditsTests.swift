import Foundation
import Testing
@testable import RunoutCore

/// Paid credits carrying a spent week, from made-up TeamClaude readings.
@Suite struct CreditsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private struct Reading {
        var allowed = true
        var onCredits = false
        var unavailable = "quota"
        var fallbackTier: String?
        var cap: Int? = 500
        /// The `spend` object, or nil when the proxy holds none.
        var spend: String? = #"{"enabled": true, "usedMinor": 4210, "limitMinor": null, "currency": "USD", "exponent": 2}"#
        /// Age of the spending reading; nil when the proxy does not date it.
        var creditsReadAgo: TimeInterval? = 60
        var weekly = 1.0
        var probe = #""status": "error", "error": "HTTP 429: Rate limited.""#
    }

    private static let noCredits = """
    {"enabled": false, "usedMinor": 0, "limitMinor": null, "currency": "USD", "exponent": 2,
     "userDisabled": false, "disabledReason": "out_of_credits"}
    """

    /// Two spent accounts: `ada` with the given credits, `bob` without any. The limits were read just now.
    private func lane(_ reading: Reading) throws -> (ada: AccountSnapshot, credits: ExtraUsage, lane: CapacityLane) {
        func ms(_ ago: TimeInterval) -> Int { Int((now.timeIntervalSince1970 - ago) * 1000) }
        let quota = """
        "unified7d": \(reading.weekly), "unified7dReset": \(ms(-86_400)), "unified7dSeenAt": \(ms(30)), "sessionWindowStated": false
        """
        let json = """
        {"server": {"version": "1.1.38"}, "switchThreshold": 0.98,
         "probe": {"enabled": true, "intervalSeconds": 120,
                   "accounts": [{"name": "ada@example.com", "lastProbedAt": "2027-01-15T07:59:30Z", \(reading.probe)}]},
         "accounts": [
          {"name": "ada@example.com", "type": "oauth", "provider": "anthropic", "status": "active",
           "unavailable": "\(reading.unavailable)", "allowExtraUsage": \(reading.allowed),
           "onExtraUsage": \(reading.onCredits), "maxSpend": \(reading.cap.map(String.init) ?? "null"),
           "fallbackTier": \(reading.fallbackTier.map { "\"\($0)\"" } ?? "null"),
           "quota": {\(quota), "spend": \(reading.spend ?? "null"),
                     "resetCredits": \(reading.creditsReadAgo.map { "{\"available\": 0, \"seenAt\": \(ms($0))}" } ?? "null")}},
          {"name": "bob@example.com", "type": "oauth", "provider": "anthropic", "status": "active",
           "unavailable": "quota", "quota": {\(quota)}}
        ]}
        """
        let (accounts, proxy) = try TeamClaudeStatus.parse(Data(json.utf8), config: AppConfig())
        let lanes = CapacityLane.build(accounts: accounts, proxyThreshold: proxy.threshold) { $0.id }
        let lane = try #require(lanes.first)
        #expect(lane.isExhausted(at: now))
        return (accounts[0], try #require(accounts[0].extraUsageInfo), lane)
    }

    private func warning(_ lane: CapacityLane) -> String? {
        var proxy = ProxySnapshot()
        proxy.up = true
        let snapshot = CompanionSnapshot(generatedAt: now, hostName: "mac", appVersion: "1", accounts: lane.accounts,
                                         identities: [:], proxy: proxy)
        return WidgetSnapshot.from(snapshot, history: History(), now: now).warningText
    }

    @Test func creditsBelowTheCapCarryTheSpentPool() throws {
        let (ada, credits, lane) = try lane(Reading(onCredits: true, fallbackTier: "paid"))
        #expect(credits.state == .billing)
        #expect(credits.creditsStatus(at: now) == "on credits")
        #expect(credits.spendText(at: now) == "$42.10 / $500")
        #expect(credits.menuBarText(at: now) == "$42/$500")
        #expect(credits.capFraction.map { ($0 * 1000).rounded() } == 84)
        #expect(ada.weekly?.used == 100)
        #expect(lane.creditsAccount(at: now)?.id == "ada@example.com")
        #expect(lane.creditsObstacle(at: now) { $0.id } == nil)
    }

    @Test func creditsReadyForTheNextRequestKeepThePoolFromReadingAsOut() throws {
        let (_, credits, lane) = try lane(Reading(fallbackTier: "paid"))
        #expect(credits.state == .armed)
        #expect(credits.creditsStatus(at: now) == "credits ready")
        #expect(lane.creditsAccount(at: now)?.id == "ada@example.com")
        #expect(lane.reserve(at: now)?.kind == .credits)
        #expect(warning(lane) == "Claude quota spent, credits ready")
    }

    @Test func creditsStayASideNoteWhileIncludedQuotaIsLeft() throws {
        var (_, _, lane) = try lane(Reading(fallbackTier: "paid"))
        lane.accounts[1].windows[0].used = 40
        #expect(lane.creditsAccount(at: now) == nil)
    }

    @Test func reachedCapWinsOverTheServingMark() throws {
        let spend = #"{"enabled": true, "usedMinor": 50000, "limitMinor": null, "currency": "USD", "exponent": 2}"#
        for unavailable in ["quota", "spend-capped"] {
            let (ada, credits, lane) = try lane(Reading(onCredits: true, unavailable: unavailable, spend: spend))
            #expect(credits.state == .spendCapped)
            #expect(credits.creditsStatus(at: now) == "credits cap reached")
            #expect(credits.spendText(at: now) == "$500.00 / $500")
            #expect(!ada.isBillingExtraUsage)
            #expect(lane.creditsAccount(at: now) == nil)
            #expect(lane.creditsObstacle(at: now) { _ in "Ada" }?.text
                == "Ada reached its credits cap ($500.00 / $500).")
            #expect(warning(lane) == "Claude pool spent")
        }
    }

    @Test func creditsOffLeaveThePoolOut() throws {
        let off = #"{"enabled": false, "usedMinor": 0, "limitMinor": null, "currency": "USD", "exponent": 2, "userDisabled": true}"#
        let (_, credits, lane) = try lane(Reading(spend: off))
        #expect(credits.state == .off)
        #expect(credits.creditsStatus(at: now) == "credits off at Anthropic")
        #expect(lane.creditsAccount(at: now) == nil)
        #expect(lane.creditsObstacle(at: now) { $0.id } == nil)
        #expect(warning(lane) == "Claude pool spent")
    }

    @Test func creditsThatThisProxyMayNotUseAreNamed() throws {
        let (_, credits, lane) = try lane(Reading(allowed: false, cap: nil))
        #expect(credits.state == .availableNotArmed)
        #expect(credits.creditsStatus(at: now) == "credits not allowed in TeamClaude")
        #expect(lane.creditsAccount(at: now) == nil)
        #expect(lane.creditsObstacle(at: now) { _ in "Ada" }?.text
            == "Ada has credits, but TeamClaude is not allowed to use them.")
    }

    @Test func aMissingSpendingReadingIsNotZero() throws {
        // As after a restart of the proxy: it serves on credits before it has read the amount.
        let (_, serving, servingLane) = try lane(Reading(onCredits: true, fallbackTier: "paid", spend: nil))
        #expect(serving.state == .billing)
        #expect(!serving.isRead)
        #expect(serving.readAt == nil)
        #expect(serving.capFraction == nil)
        #expect(serving.spendText(at: now) == "spend not read yet · cap $500")
        #expect(serving.menuBarText(at: now) == "credits, cap $500")
        #expect(servingLane.creditsAccount(at: now) != nil)

        let (_, waiting, waitingLane) = try lane(Reading(fallbackTier: "paid", spend: nil))
        #expect(waiting.state == .unread)
        // Nobody has said that there are credits, so they are neither ready nor ruled out.
        #expect(waiting.creditsStatus(at: now) == "credits not read yet")
        #expect(waitingLane.creditsAccount(at: now) == nil)
        #expect(waitingLane.reserve(at: now)?.kind == .unreadCredits)
        #expect(warning(waitingLane) == "Claude quota spent, credits not read")

        // A reading that states no amount is not zero either.
        let noAmount = #"{"enabled": true, "usedMinor": null, "limitMinor": null, "currency": "USD", "exponent": 2}"#
        let (_, blank, _) = try lane(Reading(onCredits: true, fallbackTier: "paid", spend: noAmount))
        #expect(blank.formattedUsed == nil)
        #expect(blank.spendText(at: now) == "spend not read yet · cap $500")
        #expect(blank.menuBarText(at: now) == "credits, cap $500")
    }

    @Test func anOldReadingSaysWhenItWasTaken() throws {
        let read = now.addingTimeInterval(-3 * 3600)
        let (ada, credits, _) = try lane(Reading(onCredits: true, creditsReadAgo: 3 * 3600))
        // Traffic keeps the limits recent. Only a usage check reads the spending.
        #expect(!ada.isAged(at: now))
        #expect(credits.readAt == read)
        let note = try #require(credits.agedNote(at: now))
        #expect(note.contains(Format.time(read)))
        #expect(credits.spendText(at: now) == "$42.10 / $500 \(note)")
        #expect(credits.menuBarText(at: now) == "$42/$500 \(note)")
        #expect(credits.agedNote(at: read.addingTimeInterval(60)) == nil)
        #expect(credits.agedNote(at: read.addingTimeInterval(26 * 3600)) == "at " + Format.dayTime(read))
    }

    @Test func anOldNoCreditsReadingIsNotTakenAsTheCurrentState() throws {
        let (_, old, lane) = try lane(Reading(spend: Self.noCredits, creditsReadAgo: 3 * 3600))
        let note = try #require(old.agedNote(at: now))
        #expect(old.creditsUnconfirmed(at: now))
        #expect(old.creditsStatus(at: now) == "no credits \(note), not rechecked")
        // TeamClaude does not use credits on such a reading, so the pool is out, with the reason.
        #expect(lane.creditsAccount(at: now) == nil)
        #expect(lane.creditsObstacle(at: now) { _ in "Ada" }?.text
            == "Ada had no credits \(note). TeamClaude has not read them again since.")

        // Without a date it is no more certain.
        let (_, undated, undatedLane) = try self.lane(Reading(spend: Self.noCredits, creditsReadAgo: nil))
        #expect(undated.creditsStatus(at: now) == "no credits when last read, not rechecked")
        #expect(undatedLane.creditsObstacle(at: now) { _ in "Ada" }?.text
            == "Ada had no credits when last read. TeamClaude has not read them again since.")

        let (_, recent, recentLane) = try self.lane(Reading(spend: Self.noCredits))
        #expect(!recent.creditsUnconfirmed(at: now))
        #expect(recent.creditsStatus(at: now) == "out of credits")
        #expect(recentLane.creditsObstacle(at: now) { _ in "Ada" } == nil)
    }

    @Test func anUndatedAmountSaysSo() throws {
        let (_, credits, _) = try lane(Reading(onCredits: true, creditsReadAgo: nil))
        #expect(credits.spendText(at: now) == "$42.10 / $500 (undated)")
        #expect(credits.menuBarText(at: now) == "$42/$500 (undated)")
    }

    @Test func includedQuotaPastTheSwitchThresholdIsNotCredits() throws {
        let (_, _, lane) = try lane(Reading(fallbackTier: "free", weekly: 0.99))
        #expect(lane.reserve(at: now)?.kind == .includedQuota)
        #expect(lane.creditsAccount(at: now) == nil)
        #expect(lane.creditsObstacle(at: now) { $0.id } == nil)
        #expect(warning(lane) == "Claude nearly spent")
    }

    @Test func anAccountThatCannotServeHoldsNoCreditsReady() throws {
        let (ada, _, lane) = try lane(Reading(unavailable: "throttled"))
        #expect(!ada.hasPaidFallback)
        #expect(lane.reserve(at: now) == nil)
        #expect(warning(lane) == "Claude pool spent")
    }

    @Test func aCordonedAccountHoldsNoCreditsReady() throws {
        // TeamClaude reports it as out of quota, and names no fallback because it takes no new work.
        let (ada, _, lane) = try lane(Reading())
        #expect(!ada.hasPaidFallback)
        #expect(lane.paidFallbackAccounts.isEmpty)
        #expect(lane.reserve(at: now) == nil)
        let (rejected, _, _) = try self.lane(Reading(unavailable: "upstream-rejected"))
        #expect(!rejected.hasPaidFallback)
    }

    @Test func severalAccountsThatCouldPayNextAreAllNamed() throws {
        var (_, _, lane) = try lane(Reading(fallbackTier: "paid"))
        lane.accounts[1].extraUsageInfo = ExtraUsage(enabled: true, usedMinor: 100, allowed: true, maxSpend: 50,
                                                     fallbackTier: "paid", readAt: now)
        #expect(lane.reserve(at: now)?.accounts.map(\.id) == ["ada@example.com", "bob@example.com"])
        // No single amount and cap stand for both.
        #expect(lane.creditsAccount(at: now) == nil)
        #expect(lane.creditsObstacle(at: now) { $0.id } == nil)
        var calm = AlertState()
        calm.runwayStates = [:]
        let result = Alerts.evaluate(accounts: lane.accounts, proxyUp: true, latestTeamClaude: nil,
                                     installedTeamClaude: nil, previous: calm, now: now,
                                     label: { String($0.prefix(3)) })
        #expect(result.notices.contains { $0.body == "The next requests go on the paid extra usage of ada or bob." })

        // Known credits of one account do not vouch for those of the other.
        lane.accounts[1].extraUsageInfo?.isRead = false
        lane.accounts[1].extraUsageInfo?.enabled = false
        let mixed = try #require(lane.reserve(at: now))
        #expect(CapacityLane.names(of: mixed) { String($0.id.prefix(3)) } == "ada or bob (not read yet)")

        lane.accounts[0].extraUsageInfo?.active = true
        lane.accounts[1].extraUsageInfo?.active = true
        let both = try #require(lane.reserve(at: now))
        #expect(CapacityLane.names(of: both) { String($0.id.prefix(3)) } == "ada and bob")
        #expect(lane.creditsAccount(at: now) == nil)
        lane.accounts[0].extraUsageInfo?.active = false
        #expect(lane.creditsAccount(at: now)?.id == "bob@example.com")
    }

    @Test func aZeroCapDoesNotHideServingBeforeAnythingIsSpent() throws {
        let unspent = #"{"enabled": true, "usedMinor": 0, "limitMinor": null, "currency": "USD", "exponent": 2}"#
        let (_, serving, lane) = try lane(Reading(onCredits: true, cap: 0, spend: unspent))
        #expect(serving.state == .billing)
        #expect(lane.reserve(at: now)?.kind == .billing)
        let (_, next, nextLane) = try self.lane(Reading(fallbackTier: "paid", cap: 0, spend: unspent))
        #expect(next.state == .armed)
        #expect(nextLane.reserve(at: now)?.kind == .credits)
        let (_, spent, _) = try self.lane(Reading(onCredits: true, cap: 0))
        #expect(spent.state == .spendCapped)
    }

    @Test func billingShowsWhileAnotherAccountHasQuotaLeft() throws {
        var (_, _, lane) = try lane(Reading(onCredits: true, fallbackTier: "paid"))
        lane.accounts[1].windows[0].used = 40
        #expect(!lane.isExhausted(at: now))
        #expect(lane.reserve(at: now)?.kind == .billing)
    }

    @Test func amountsNearTheCapDoNotRoundUpToIt() {
        func credits(_ used: Double, _ cap: Double) -> ExtraUsage {
            ExtraUsage(enabled: true, usedMinor: used, allowed: true, active: true, maxSpend: cap, readAt: now)
        }
        #expect(credits(2_520, 25.25).spendText(at: now) == "$25.20 / $25.25")
        #expect(credits(2_520, 25.25).menuBarText(at: now) == "$25.20/$25.25")
        #expect(credits(49_960, 500).menuBarText(at: now) == "$499.60/$500")
        #expect(credits(999_000, 10_000).menuBarText(at: now) == "$9,990.00/$10k")
        #expect(credits(4_210, 1_250).menuBarText(at: now) == "$42/$1,250.00")
        #expect(credits(50_000, 500).menuBarText(at: now) == "$500/$500")
        #expect(credits(99_999, 1_000).menuBarText(at: now) == "$999.99/$1k")
        #expect(credits(2_525, 25.25).compactSpendSummary == "$25.25 / $25.25")
        #expect(credits(1_249_999, 12_500).menuBarText(at: now) == "$12,499.99/$12.5k")
        #expect(credits(1_050, 10.5).menuBarText(at: now) == "$10.50/$10.50")
        #expect(credits(1_050, 10.49).menuBarText(at: now) == "$10.50/$10.49")
        #expect(credits(2_575, 25.75).compactSpendSummary == "$25.75 / $25.75")
        let dinar = ExtraUsage(enabled: true, usedMinor: 5_124, currency: "KWD", exponent: 3, allowed: true,
                               active: true, maxSpend: 5.125, readAt: now)
        #expect(dinar.spendText(at: now) == "5.124 KWD / 5.125 KWD")
    }

    @Test func notificationsAgreeWithTheCredits() throws {
        let preferences = AlertPreferences()
        func notices(_ lane: CapacityLane, before: AlertState?) -> (AlertState, [String]) {
            let samples = [30.0, 20, 1].map { Sample(time: now.addingTimeInterval(-$0 * 3600), values: ["7d": 100]) }
            let history = History(accounts: ["ada@example.com": samples, "bob@example.com": samples])
            let out = PoolRunOut.make(lane: lane, history: history, now: now, week: WorkWeek())
            #expect(out?.state == .critical)
            let entry = LaneRunOut(lane: lane, runOut: out, weeklyLeft: 0, openAccounts: 0, bankedResets: 0)
            let global = GlobalRunOut(lanes: [entry], target: nil, bottleneck: entry, shortCount: 1, state: .critical)
            let result = Alerts.evaluate(accounts: lane.accounts, proxyUp: true, latestTeamClaude: nil,
                                         installedTeamClaude: nil, previous: before, now: now, label: { _ in "Ada" },
                                         globalRunOut: global, preferences: preferences)
            return (result.state, result.notices.map { "\($0.title): \($0.body)" })
        }
        func says(_ notices: [String], _ text: String) -> Bool { notices.contains { $0.contains(text) } }
        var calm = AlertState()
        calm.runwayStates = ["claude": .lasts]
        calm.billingAccounts = []
        calm.outOfCreditsAccounts = []
        calm.spendCappedAccounts = []

        let (carried, billing) = notices(try lane(Reading(onCredits: true, fallbackTier: "paid")).lane, before: calm)
        #expect(says(billing, "Ada — extra usage billing"))
        #expect(!says(billing, "Claude runway critical"))
        // The reserve ends while the pool is still spent: now it is out.
        let cap = #"{"enabled": true, "usedMinor": 50000, "limitMinor": null, "currency": "USD", "exponent": 2}"#
        let (_, capped) = notices(try lane(Reading(spend: cap)).lane, before: carried)
        #expect(says(capped, "Claude runway critical"))

        let (_, old) = notices(try lane(Reading(spend: Self.noCredits, creditsReadAgo: 3 * 3600)).lane, before: calm)
        #expect(!says(old, "Ada — extra usage out of credits"))
        let (_, recent) = notices(try lane(Reading(spend: Self.noCredits)).lane, before: calm)
        #expect(says(recent, "Ada — extra usage out of credits"))

        let (_, low) = notices(try lane(Reading(fallbackTier: "free", weekly: 0.99)).lane, before: calm)
        #expect(says(low, "Claude nearly spent"))
        #expect(!says(low, "No Claude capacity left"))
        let (_, unread) = notices(try lane(Reading(fallbackTier: "paid", spend: nil)).lane, before: calm)
        #expect(says(unread, "Included Claude quota spent"))

        // Serving on credits before the amount is read, or under a cap of 0 with nothing spent.
        let unspent = #"{"enabled": true, "usedMinor": 0, "limitMinor": null, "currency": "USD", "exponent": 2}"#
        for reading in [Reading(onCredits: true, spend: nil), Reading(onCredits: true, cap: 0, spend: unspent)] {
            let (_, serving) = notices(try lane(reading).lane, before: calm)
            #expect(says(serving, "Running on the paid extra usage of Ada"))
            #expect(!says(serving, "No Claude capacity left"))
        }
        // Credits are on, but TeamClaude names no fallback, as for a cordoned account.
        let (_, barred) = notices(try lane(Reading()).lane, before: calm)
        #expect(says(barred, "No Claude capacity left"))

        // An undated refusal is news only when billing was seen to end, and says what it rests on.
        let undated = try lane(Reading(spend: Self.noCredits, creditsReadAgo: nil)).lane
        #expect(!says(notices(undated, before: calm).1, "credits"))
        let ended = notices(undated, before: carried).1
        #expect(says(ended, "no extra-usage credits when it last read them"))
        #expect(!says(ended, "are empty"))

        // A pool that was critical before its credits took over is still announced once they end.
        var critical = calm
        critical.runwayStates = ["claude": .critical]
        let (resumed, _) = notices(try lane(Reading(onCredits: true, fallbackTier: "paid")).lane, before: critical)
        #expect(says(notices(try lane(Reading(spend: cap)).lane, before: resumed).1, "Claude runway critical"))

        // One account bills while the other has quota left.
        var partly = try lane(Reading(onCredits: true, fallbackTier: "paid")).lane
        partly.accounts[1].windows[0].used = 40
        let one = Alerts.evaluate(accounts: partly.accounts, proxyUp: true, latestTeamClaude: nil,
                                  installedTeamClaude: nil, previous: calm, now: now, label: { _ in "Ada" })
        #expect(one.notices.contains { $0.body.hasPrefix("Now billing extra usage") })
    }

    @Test func aSuccessfulUsageCheckDatesTheSpending() throws {
        let (_, credits, _) = try lane(Reading(creditsReadAgo: 3 * 3600, probe: #""status": "ok""#))
        #expect(credits.readAt == ISO8601DateFormatter().date(from: "2027-01-15T07:59:30Z"))
        #expect(!credits.isAged(at: now))
    }

    @Test func readingsFromAnOlderMacStillDecode() throws {
        let old = #"{"enabled": true, "allowed": true, "usedMinor": 100}"#
        let credits = try JSONDecoder().decode(ExtraUsage.self, from: Data(old.utf8))
        #expect(credits.isRead)
        #expect(credits.readAt == nil)
        #expect(credits.state == .armed)
    }
}
