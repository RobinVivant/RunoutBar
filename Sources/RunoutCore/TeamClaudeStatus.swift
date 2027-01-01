import Foundation

/// Maps `teamclaude status --json` into account and proxy snapshots. This reads
/// quota the running proxy already probed for both providers.
public enum TeamClaudeStatus {
    static let fiveHours: TimeInterval = 5 * 3600
    static let week: TimeInterval = 7 * 86_400

    public static func parse(_ data: Data, config: AppConfig) throws -> (accounts: [AccountSnapshot], proxy: ProxySnapshot) {
        let status = try JSONValue.parse(data)
        guard status.object != nil else { throw ParseError.notAnObject }

        let threshold = (status["switchThreshold"]?.double ?? 0.98) * 100
        let fleetThresholds = status["switchThresholds"]
        let probes = status["probe"]?["accounts"]?.array ?? []
        guard let accounts = status["accounts"]?.array else { throw ParseError.missingAccounts }
        let current = status["currentAccounts"]
        func normalized(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let names = Dictionary(grouping: accounts.compactMap { $0["name"]?.string }, by: normalized)
        let codexNames = accounts.filter { $0["provider"]?.string == "codex" }.compactMap { $0["name"]?.string }
        let enabledCodexOAuthNames = accounts.compactMap { account -> String? in
            guard account["disabled"]?.bool != true,
                  account["provider"]?.string == "codex",
                  account["type"]?.string == "oauth",
                  let name = account["name"]?.string, !normalized(name).isEmpty else { return nil }
            return name
        }
        var usedIDs = Set(accounts.compactMap { $0["provider"]?.string == "anthropic" ? $0["name"]?.string : nil })

        var snapshots: [AccountSnapshot] = []
        var codexSignIns: [SignIn] = []
        var rateLimited = Set<String>()
        for (index, account) in accounts.enumerated() {
            guard account["disabled"]?.bool != true else { continue }
            // A partial response must not be interpreted as the removal of a subscription.
            guard let name = account["name"]?.string, !normalized(name).isEmpty,
                  let provider = account["provider"]?.string, !provider.isEmpty,
                  provider != "codex" || account["type"]?.string != nil else { throw ParseError.invalidAccount }
            let isCodex = provider == "codex"
            var id = name
            if isCodex {
                guard let login = signIn(name: name, account: account, holder: .teamclaudeCodex) else { continue }
                codexSignIns.append(login)
                let base = AccountDefaults.codexPoolPrefix + name
                id = base
                var suffix = 2
                while !usedIDs.insert(id).inserted {
                    id = "\(base)#\(suffix)"
                    suffix += 1
                }
            } else if provider != "anthropic" {
                continue
            }
            // Both arrays follow the router's account order. Names can repeat across
            // providers, so a name-keyed lookup could pick Codex's probe instead.
            var probe = index < probes.count ? probes[index] : nil
            if probe?["name"]?.string != name {
                let matches = probes.filter { $0["name"]?.string == name }
                probe = matches.count == 1 ? matches[0] : nil
            }
            var snapshot = proxyAccount(id: id, name: name, provider: isCodex ? .codex : .claude,
                                        account: account, probe: probe, threshold: threshold,
                                        fleetThresholds: fleetThresholds, config: config,
                                        codexDisplayNames: enabledCodexOAuthNames)
            if isRateLimited(probe?["error"]?.text) { rateLimited.insert(id) }
            snapshot.ambiguousRoute = (names[normalized(name)]?.count ?? 0) > 1
            // The cursor can stay on a just-spent subscription until the next request.
            // The proxy's preview accounts for fallback and can explicitly report no target.
            if isCodex, let target = status["defaultTargets"]?[provider] {
                snapshot.routing = target.string == name && (codexNames.count { $0 == name } == 1
                    || status["currentIndexes"]?[provider]?.int == index)
            } else if let cursor = status["currentIndexes"]?[provider] {
                snapshot.routing = cursor.int == index
            } else if let cursor = current?[provider] {
                snapshot.routing = cursor.string == name
            } else {
                snapshot.routing = !isCodex && current == nil && status["currentAccount"]?.string == name
            }
            snapshots.append(snapshot)
        }
        // A single subscription keeps the CLI's direct reading and its reset action.
        if codexSignIns.count < 2 || config.codexDisabled { snapshots.removeAll(where: \.isPooledCodex) }

        var proxy = ProxySnapshot()
        let server = status["server"]
        proxy.up = true
        proxy.version = server?["versionLabel"]?.string ?? server?["version"]?.string
        proxy.port = server?["port"]?.int
        proxy.updateFlag = server?["updateAvailable"]?.bool ?? false
        proxy.uptime = server?["uptimeSeconds"]?.double
        proxy.pid = server?["pid"]?.int
        proxy.eventLoopLagMs = server?["eventLoop"]?["lastLagMs"]?.double
        proxy.eventLoopMaxLagMs = server?["eventLoop"]?["maxLagMs"]?.double
        proxy.stallCount = server?["eventLoop"]?["stallCount"]?.int ?? 0
        let probe = status["probe"]
        proxy.probeInterval = probe?["enabled"]?.bool == true ? (probe?["intervalSeconds"]?.int ?? 0) : 0
        let staleAfter = Levels.staleAfter(probeInterval: proxy.probeInterval)
        for index in snapshots.indices {
            if snapshots[index].isApiKey {
                snapshots[index].staleAfter = max(staleAfter, 3600)
            } else {
                snapshots[index].staleAfter = rateLimited.contains(snapshots[index].id)
                    ? max(staleAfter, Levels.heldFor) : staleAfter
            }
        }
        proxy.activeSessions = status["sessions"]?["active"]?.int ?? 0
        proxy.knownSessions = status["sessions"]?["known"]?.int ?? 0
        proxy.currentAccount = snapshots.first { $0.provider == .claude && $0.routing }?.id
        proxy.threshold = threshold
        proxy.callbackLastSync = date(fromMillis: status["callbackSync"]?["lastSyncAt"])
        proxy.callbackError = status["callbackSync"]?["lastError"]?.text
        proxy.signInNeeded = status["callbackSync"]?["signInNeeded"]?.int ?? 0
        proxy.codexSignIns = codexSignIns
        proxy.accountCount = accounts.count { $0["disabled"]?.bool != true }
        proxy.upstreamActive = status["upstreamPool"]?["active"]?.int ?? 0
        proxy.upstreamQueued = status["upstreamPool"]?["queued"]?.int ?? 0
        if let tokens = status["sessions"]?["tokens"] {
            proxy.tokens = TokenTotals(input: tokens["input"]?.double ?? 0, output: tokens["output"]?.double ?? 0,
                                       cacheRead: tokens["cacheRead"]?.double ?? 0,
                                       cacheCreation: tokens["cacheCreation"]?.double ?? 0)
            proxy.activeContext = tokens["activeContext"]?.double
        }
        return (snapshots, proxy)
    }

    public enum ParseError: Error {
        case notAnObject
        case missingAccounts
        case invalidAccount
    }

    static func codexDisplayTitle(_ name: String, among codexNames: [String]) -> String {
        let suffix = " (Codex)"
        guard name.hasSuffix(suffix) else { return name }
        let base = String(name.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty else { return name }
        let baseKey = base.lowercased()
        let matches = codexNames.count { candidate in
            let stripped = candidate.hasSuffix(suffix)
                ? String(candidate.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                : candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            return stripped.lowercased() == baseKey
        }
        return matches == 1 ? base : name
    }

    static func proxyAccount(id: String, name: String, provider: Provider, account: JSONValue, probe: JSONValue?,
                             threshold: Double, fleetThresholds: JSONValue?, config: AppConfig,
                             codexDisplayNames: [String] = []) -> AccountSnapshot {
        let quota = account["quota"] ?? .object([:])
        var snapshot = AccountSnapshot(id: id, provider: provider)
        if provider == .codex {
            snapshot.title = codexDisplayTitle(name, among: codexDisplayNames)
            snapshot.plan = quota["planType"]?.string.map(Codex.planName)
        }
        let isApiKey = account["type"]?.string == "apikey"
        snapshot.kind = isApiKey ? .apiKey : .subscription
        let forecasts = quota["forecast"]

        func forecast(_ key: String, fallbackThreshold: Double) -> Forecast? {
            guard let entry = forecasts?[key], entry.object != nil else { return nil }
            let rate = entry["ratePerHour"]?.double.map { $0 * 100 }
            return Forecast(ratePerHour: rate, reachesThresholdAt: date(fromMillis: entry["reachesThresholdAt"]),
                            threshold: (entry["threshold"]?.double ?? fallbackThreshold / 100) * 100)
        }

        if isApiKey {
            snapshot.credit = prepaidCredit(account["credit"])
        } else {
            let acctThreshold = account["switchThreshold"]
            let threshold5h = resolveThreshold(account: acctThreshold, fleet: fleetThresholds, fallback: threshold,
                                               bucket: "unified5h")
            let threshold7d = resolveThreshold(account: acctThreshold, fleet: fleetThresholds, fallback: threshold,
                                               bucket: "unified7d")
            if abs(threshold7d - threshold) > 1e-9 { snapshot.switchThreshold = threshold7d }
            if abs(threshold5h - threshold7d) > 1e-9 { snapshot.windowThresholds["5h"] = threshold5h }

            switch sessionWindow(quota: quota, configuredNoLimit: config.noFiveHourLimit(id)) {
            case .present:
                snapshot.windows.append(LimitWindow(id: "5h", title: "5-hour", used: percent(quota["unified5h"]),
                                                    resetsAt: date(fromMillis: quota["unified5hReset"]),
                                                    duration: fiveHours,
                                                    forecast: forecast("unified5h", fallbackThreshold: threshold5h)))
            case .absent(let note):
                snapshot.sessionNote = note
            }
            snapshot.windows.append(LimitWindow(id: "7d", title: "Weekly", used: percent(quota["unified7d"]),
                                                resetsAt: date(fromMillis: quota["unified7dReset"]),
                                                duration: week,
                                                forecast: forecast("unified7d", fallbackThreshold: threshold7d)))
            let buckets = quota[provider == .codex ? "codexModelBuckets" : "scopedWeekly"]?.object ?? [:]
            for (model, scoped) in buckets.sorted(by: { $0.key < $1.key }) {
                let key = "unified7d" + model.prefix(1).uppercased() + model.dropFirst()
                let scopedThreshold = resolveThreshold(account: acctThreshold, fleet: fleetThresholds,
                                                       fallback: threshold, bucket: key)
                let windowID = "7d.\(model)"
                if abs(scopedThreshold - threshold7d) > 1e-9 { snapshot.windowThresholds[windowID] = scopedThreshold }
                let modelName = scoped["name"]?.string ?? model.capitalized
                snapshot.windows.append(LimitWindow(id: windowID, title: "\(modelName) weekly",
                                                    used: percent(scoped["utilization"]),
                                                    resetsAt: date(fromMillis: scoped["resetAt"]),
                                                    duration: week,
                                                    forecast: forecast(key, fallbackThreshold: scopedThreshold)))
            }
        }

        snapshot.warning = probeWarning(probe?["error"]?.text)
        var extraInfo = isApiKey || provider != .claude ? nil : extraUsage(account: account, spend: quota["spend"])
        if extraInfo?.isRead == true { extraInfo?.readAt = spendReadAt(quota: quota, probe: probe) }
        snapshot.extraUsageInfo = extraInfo
        if provider == .claude, !isApiKey, let spend = quota["spend"], spend.object != nil {
            snapshot.extraUsage = spend["enabled"]?.bool
            snapshot.spend = extraInfo?.spendSummary ?? spendText(spend)
        }
        snapshot.resets = resetCredits(quota["resetCredits"])
        snapshot.sessions = account["sessions"]?.int ?? 0
        snapshot.knownSessions = account["knownSessions"]?.int ?? 0
        snapshot.unavailable = account["unavailable"]?.text
        snapshot.status = account["status"]?.string
        snapshot.signIn = signIn(name: name, account: account, holder: provider == .codex ? .teamclaudeCodex : .teamclaude)
        snapshot.recentRequests = account["recentRequests"]?.int ?? 0
        if let usage = account["usage"] {
            snapshot.totalRequests = usage["totalRequests"]?.int ?? 0
            snapshot.lastUsed = usage["lastUsed"]?.string.flatMap(isoDate) ?? date(fromMillis: usage["lastUsed"])
            snapshot.tokens = TokenTotals(input: usage["totalInputTokens"]?.double ?? 0,
                                          output: usage["totalOutputTokens"]?.double ?? 0,
                                          cacheRead: usage["totalCacheReadTokens"]?.double ?? 0,
                                          cacheCreation: usage["totalCacheCreationTokens"]?.double ?? 0)
            let models = usage["recentModels"]?.object ?? [:]
            snapshot.recentModels = models.sorted { ($0.value.double ?? 0) > ($1.value.double ?? 0) }.map(\.key)
        }
        snapshot.fetchedAt = isApiKey
            ? (snapshot.credit?.asOf ?? snapshot.lastUsed)
            : quotaFetchedAt(quota: quota, probe: probe)
        return snapshot
    }

    static func resolveThreshold(account: JSONValue?, fleet: JSONValue?, fallback: Double, bucket: String) -> Double {
        func validPercent(_ value: JSONValue?) -> Double? {
            guard let v = value?.double, v.isFinite, v > 0, v <= 1 else { return nil }
            return (v * 10_000).rounded() / 100
        }
        if let account {
            if let direct = validPercent(account) { return direct }
            if let bucketValue = validPercent(account[bucket]) { return bucketValue }
            if let defaultValue = validPercent(account["default"]) { return defaultValue }
        }
        if let fleet {
            if let bucketValue = validPercent(fleet[bucket]) { return bucketValue }
            if let defaultValue = validPercent(fleet["default"]) { return defaultValue }
        }
        return fallback
    }

    static func extraUsage(account: JSONValue, spend: JSONValue?) -> ExtraUsage? {
        let hasSpendObject = spend?.object != nil
        let allowed = account["allowExtraUsage"]?.bool == true
        let preferred = account["preferExtraUsage"]?.bool == true
        let active = account["onExtraUsage"]?.bool == true
        let maxSpend = account["maxSpend"]?.double.flatMap {
            $0.isFinite && $0 >= 0 && $0 <= TeamClaudeExtraUsageConfig.maxAllowedSpend ? $0 : nil
        }
        let fallbackTier = account["fallbackTier"]?.string
        let spendCappedByProxy = account["unavailable"]?.string == "spend-capped"
        let billingUnavailable = account["unavailable"]?.string == "billing"
        guard hasSpendObject || allowed || preferred || active || maxSpend != nil || fallbackTier != nil
            || spendCappedByProxy || billingUnavailable else {
            return nil
        }
        return ExtraUsage(
            enabled: spend?["enabled"]?.bool ?? false,
            usedMinor: spend?["usedMinor"]?.double,
            limitMinor: spend?["limitMinor"]?.double,
            currency: spend?["currency"]?.string ?? "USD",
            exponent: spend?["exponent"]?.int ?? 2,
            userDisabled: spend?["userDisabled"]?.bool ?? false,
            disabledReason: spend?["disabledReason"]?.string,
            allowed: allowed,
            preferred: preferred,
            active: active,
            maxSpend: maxSpend,
            fallbackTier: fallbackTier,
            spendCappedByProxy: spendCappedByProxy,
            billingUnavailable: billingUnavailable,
            isRead: hasSpendObject
        )
    }

    static func prepaidCredit(_ value: JSONValue?) -> PrepaidCredit? {
        guard let value, value.object != nil,
              let amountMinor = value["amountMinor"]?.double, amountMinor.isFinite, amountMinor > 0 else {
            return nil
        }
        let source = value["source"]?.string ?? "local"
        let isEstimate = value["estimate"]?.bool ?? (source == "local")
        return PrepaidCredit(
            source: source,
            isEstimate: isEstimate,
            currency: value["currency"]?.string ?? "USD",
            exponent: value["exponent"]?.int ?? 2,
            amountMinor: amountMinor,
            spentMinor: value["spentMinor"]?.double,
            remainingMinor: value["remainingMinor"]?.double,
            exceededMinor: value["exceededMinor"]?.double,
            usedFraction: value["usedFraction"]?.double,
            cycleStart: value["cycleStart"]?.string.flatMap(isoDate) ?? date(fromMillis: value["cycleStart"]),
            cycleEnd: value["cycleEnd"]?.string.flatMap(isoDate) ?? date(fromMillis: value["cycleEnd"]),
            asOf: value["asOf"]?.string.flatMap(isoDate) ?? date(fromMillis: value["asOf"]),
            incomplete: value["incomplete"]?.bool == true || value["incomplete"]?.object != nil,
            errorMessage: value["error"]?["message"]?.text ?? value["error"]?.text
        )
    }

    /// An OAuth account's sign-in: when it lapses, where the proxy states it, and why it is refused once
    /// the proxy has put the account in `error`. An API key has no sign-in.
    static func signIn(name: String, account: JSONValue, holder: SignIn.Holder) -> SignIn? {
        guard account["type"]?.string == "oauth" else { return nil }
        // A long-lived token has no refresh token: the token itself lapses, at `expiresAt`.
        let longLived = account["longLived"]?.bool == true
        var signIn = SignIn(holder: holder, account: name,
                            expiresAt: date(fromMillis: account[longLived ? "expiresAt" : "refreshTokenExpiresAt"]),
                            manual: longLived)
        if account["status"]?.string == "error" {
            let reason = account["errorReason"]
            signIn.failure = SignIn.Failure(code: reason?["code"]?.string ?? "error",
                                            detail: reason?["detail"]?.string ?? "The proxy took it out of rotation",
                                            since: date(fromMillis: reason?["since"]), link: reason?["link"]?.string)
        }
        return signIn
    }

    enum SessionWindow: Equatable {
        case present
        case absent(SessionWindowNote)
    }

    /// Whether to show a 5-hour window. An explicit `sessionWindowStated` wins. A
    /// 5-hour reading counts only while it keeps arriving with the weekly one: when
    /// the weekly reading is fresh and the 5-hour one is more than a window older,
    /// the subscription stopped reporting it. A missing counter alone is not proof.
    static func sessionWindow(quota: JSONValue, configuredNoLimit: Bool) -> SessionWindow {
        if let stated = quota["sessionWindowStated"]?.bool {
            return stated ? .present : .absent(.noLimit)
        }
        let hasReading = quota["unified5h"]?.double != nil || quota["unified5hReset"]?.double != nil
        if hasReading {
            if let seen5h = date(fromMillis: quota["unified5hSeenAt"]),
               let seen7d = date(fromMillis: quota["unified7dSeenAt"]),
               seen7d.timeIntervalSince(seen5h) > fiveHours {
                return .absent(configuredNoLimit ? .noLimit : .notReportedSince(seen5h))
            }
            return .present
        }
        return configuredNoLimit ? .absent(.noLimit) : .present
    }

    /// The proxy reports counts only; it keeps the ids it would spend to itself.
    static func resetCredits(_ value: JSONValue?) -> ResetCredits? {
        guard let value, let available = value["available"]?.int, available > 0 else { return nil }
        return ResetCredits(available: available, usableNow: value["applicable"]?.int,
                            fableOnly: min(available, value["fable"]?.int ?? 0),
                            nextExpiry: date(fromMillis: value["expiresAt"]), seenAt: date(fromMillis: value["seenAt"]))
    }

    static func percent(_ value: JSONValue?) -> Double? {
        value?.double.map { ($0 * 10_000).rounded() / 100 }
    }

    /// A failed probe is an attempt, not a fresh observation of quota.
    static func quotaFetchedAt(quota: JSONValue, probe: JSONValue?) -> Date? {
        var seen: [Date] = []
        for (key, value) in quota.object ?? [:] where key.hasSuffix("SeenAt") {
            let base = String(key.dropLast("SeenAt".count))
            if quota[base]?.double != nil, let date = date(fromMillis: value) { seen.append(date) }
        }
        if probe?["status"]?.string == "ok", let probed = probe?["lastProbedAt"]?.string.flatMap(isoDate) {
            seen.append(probed)
        }
        return seen.max()
    }

    /// When the spending was read. Only a usage check reads it, while the limits also follow traffic, so
    /// their times do not count. The proxy does not date the spending itself; the banked resets come from
    /// the same check and are dated. That is an estimate: a read of the resets alone, or a check whose answer
    /// left the spending out, looks the same here.
    static func spendReadAt(quota: JSONValue, probe: JSONValue?) -> Date? {
        if probe?["status"]?.string == "ok", let probed = probe?["lastProbedAt"]?.string.flatMap(isoDate) {
            return probed
        }
        return date(fromMillis: quota["resetCredits"]?["seenAt"])
    }

    /// The provider refused the usage check for its rate, which says nothing about the account.
    static func isRateLimited(_ error: String?) -> Bool { error?.contains("429") == true }

    static func probeWarning(_ error: String?) -> String? {
        guard let error, !error.isEmpty else { return nil }
        if isRateLimited(error) { return "Usage check rate-limited; values update with traffic" }
        return "Usage check failed: \(error.prefix(60))"
    }

    static let currencySymbols = ["EUR": "€", "USD": "$", "GBP": "£"]

    static func spendText(_ spend: JSONValue) -> String? {
        let exponent = Double(spend["exponent"]?.int ?? 2)
        let code = spend["currency"]?.string ?? ""
        let symbol = currencySymbols[code] ?? (code.isEmpty ? "" : code + " ")
        func money(_ minor: Double) -> String { symbol + String(format: "%.2f", minor / pow(10, exponent)) }
        var parts: [String] = []
        if let used = spend["usedMinor"]?.double {
            if let limit = spend["limitMinor"]?.double {
                parts.append("\(money(used)) of \(money(limit))")
            } else {
                parts.append("\(money(used)) spent")
            }
        }
        if let reason = spend["disabledReason"]?.string {
            parts.append(reason.replacingOccurrences(of: "_", with: " "))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
