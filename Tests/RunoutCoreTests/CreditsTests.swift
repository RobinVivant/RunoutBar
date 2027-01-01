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
        var creditsReadAgo: TimeInterval = 60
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
        "unified7d": 1.0, "unified7dReset": \(ms(-86_400)), "unified7dSeenAt": \(ms(30)), "sessionWindowStated": false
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
                     "resetCredits": {"available": 0, "seenAt": \(ms(reading.creditsReadAgo))}}},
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
        #expect(warning(lane) == "Claude on credits")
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
        #expect(serving.menuBarText(at: now) == "credits")
        #expect(servingLane.creditsAccount(at: now) != nil)

        let (_, waiting, waitingLane) = try lane(Reading(fallbackTier: "paid", spend: nil))
        #expect(waiting.state == .unread)
        #expect(waiting.creditsStatus(at: now) == "credits ready")
        #expect(waitingLane.creditsAccount(at: now) != nil)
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

        let (_, recent, recentLane) = try self.lane(Reading(spend: Self.noCredits))
        #expect(!recent.creditsUnconfirmed(at: now))
        #expect(recent.creditsStatus(at: now) == "out of credits")
        #expect(recentLane.creditsObstacle(at: now) { _ in "Ada" } == nil)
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
