import Foundation

public struct Notice: Sendable, Hashable {
    public var title: String
    public var body: String
    /// The id of the sign-in the notice is about, which a click on it opens.
    public var signIn: String?

    public init(title: String, body: String, signIn: String? = nil) {
        self.title = title
        self.body = body
        self.signIn = signIn
    }
}

/// What the last evaluation saw, so only changes notify.
public struct AlertState: Codable, Sendable, Hashable {
    public var tiers: [String: Tier] = [:]
    public var exhausted = false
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

    public init() {}
}

public enum Alerts {
    /// Compare with the previous state. With no previous state, record only.
    /// `proxyRestarting` is true while the app itself restarts the proxy, which is not an outage.
    public static func evaluate(accounts: [AccountSnapshot], signIns: [SignIn] = [], proxyUp: Bool,
                                proxyRestarting: Bool = false,
                                latestTeamClaude: String?, installedTeamClaude: String?, previous: AlertState?,
                                now: Date, label: (String) -> String, threshold: Double = Levels.full)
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
                notices.append(Notice(title: name, body: "\(top.title) limit reached.\(reset)"))
            case (.ok, .high):
                notices.append(Notice(title: name, body: "\(top.title) limit at \(Int((top.used ?? 0).rounded()))%."))
            case (.full, .ok):
                notices.append(Notice(title: name, body: "Limit reset. Available again."))
            case (.full, .high):
                let prefix = account.provider == .claude ? "Back in rotation." : "Available again."
                notices.append(Notice(title: name,
                                      body: "\(prefix) \(top.title) at \(Int((top.used ?? 0).rounded()))%."))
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
                let fallbacks = claudeSubs.filter(\.hasPaidFallback).map { label($0.id) }
                if fallbacks.isEmpty {
                    notices.append(Notice(title: "No Claude capacity left",
                                          body: "Every Claude account is past its limit."))
                } else {
                    notices.append(Notice(title: "Included Claude quota spent",
                                          body: "Falling back to paid extra usage on \(fallbacks.joined(separator: ", "))."))
                }
            }
            state.exhausted = exhausted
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
                                              body: "Included Claude quota is spent; now billing extra usage\(spendNote)."))
                    }
                } else {
                    billing.remove(account.id)
                    if !first, hadBillingBaseline, wasBilling, !nowCapped, !nowOutOfCredits {
                        let title = stillFull ? "\(name) — extra usage billing stopped"
                            : "\(name) — back on included quota"
                        notices.append(Notice(title: title,
                                              body: "Extra usage billing stopped\(spendNote)."))
                    }
                }

                if nowCapped {
                    capped.insert(account.id)
                    if !first, hadCapBaseline, !wasCapped {
                        notices.append(Notice(title: "\(name) — spend cap reached",
                                              body: "Monthly extra-usage spend cap reached\(spendNote)."))
                    }
                } else {
                    capped.remove(account.id)
                }

                if nowOutOfCredits {
                    outOfCredits.insert(account.id)
                    if !first, hadCreditsBaseline, !wasOutOfCredits {
                        let billingErr = account.extraUsageInfo?.billingUnavailable == true
                            && account.extraUsageInfo?.disabledReason != "out_of_credits"
                        let title = billingErr ? "\(name) — extra usage billing error"
                            : "\(name) — extra usage out of credits"
                        let body = billingErr
                            ? "Anthropic returned a billing error\(spendNote); paid fallback is paused."
                            : "Org or account extra-usage credits are empty\(spendNote); only included quota is served."
                        notices.append(Notice(title: title, body: body))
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
            notices.append(Notice(title: signInTitle(signIn, label: label), body: signInBody(signIn, now: now),
                                  signIn: signIn.id))
        }
        state.signIns = stages

        if !proxyRestarting {
            if proxyUp {
                if !first, state.proxyUp == false {
                    notices.append(Notice(title: "TeamClaude proxy", body: "Responding again."))
                }
                state.proxyUp = true
                state.proxyFailures = nil
            } else {
                let failures = (state.proxyFailures ?? 0) + 1
                state.proxyFailures = failures
                if failures >= 2 || state.proxyUp == nil {
                    if !first, state.proxyUp == true {
                        notices.append(Notice(title: "TeamClaude proxy", body: "Not responding."))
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
                                          body: "You have \(installed). Update from the Sources tab."))
                }
                state.announcedUpdate = latest
            }
        }
        return (state, notices)
    }

    /// A Codex account in the proxy goes by its role: its name there says nothing next to the Codex row.
    public static func signInTitle(_ signIn: SignIn, label: (String) -> String) -> String {
        signIn.holder == .teamclaudeCodex ? "Codex in TeamClaude" : label(signIn.account)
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
