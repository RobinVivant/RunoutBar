import Foundation

/// Reads and spends banked Claude and pooled Codex resets through the running proxy's control routes
/// (`GET /teamclaude/resets`, `POST /teamclaude/resets/read`, `POST /teamclaude/resets/redeem`,
/// and their `/teamrouter/...` aliases) without importing internal modules or reading tokens.
public enum ClaudeResets {
    public static let claimTTL: TimeInterval = ClaudeResetCopy.claimTTL

    static let apiKeyRequiredMessage = "The proxy requires an API key (401)"

    /// A request that produced no verdict.
    public struct Failure: LocalizedError, Equatable, RateLimitError {
        public var message: String
        /// When Anthropic asked the caller to come back.
        public var retryAt: Date?
        /// True when a spend request may have reached the proxy/Anthropic, so the reset may be spent.
        public var sent: Bool
        /// Anthropic refused the call for now (HTTP 429). The queue sends it again later.
        public var rateLimited: Bool
        /// The proxy rejected the call with HTTP 401 (`x-api-key` required or rejected).
        public var authRequired: Bool

        public init(message: String, retryAt: Date? = nil, sent: Bool = false,
                    rateLimited: Bool = false, authRequired: Bool = false) {
            self.message = message
            self.retryAt = retryAt
            self.sent = sent
            self.rateLimited = rateLimited
            self.authRequired = authRequired
        }

        public var errorDescription: String? { message }
    }

    public enum Verdict: Equatable, Sendable {
        /// A reset was spent. `replay` when this request id had already gone through.
        case spent(cleared: [String], resetsLeft: Int?, replay: Bool)
        /// The proxy or Anthropic answered and spent nothing.
        case declined(String)
    }

    /// "seven_day_overage_included" → "Fable weekly".
    static func limitName(_ raw: String) -> String { ClaudeResetCopy.limitName(raw) }

    /// ["seven_day", "five_hour"] → "the weekly and 5-hour limits".
    public static func limits(_ raw: [String]) -> String { ClaudeResetCopy.limits(raw) }

    static func words(_ raw: String) -> String { ClaudeResetCopy.words(raw) }

    public static func controlBaseURL(dashboard: String, port: Int? = nil) -> URL? {
        guard let parsed = URL(string: dashboard),
              let scheme = parsed.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parsed.host, !host.isEmpty else {
            return nil
        }
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        if dashboard == AppConfig().dashboard, let port, (1...65_535).contains(port) {
            components.port = port
        } else {
            components.port = parsed.port
        }
        return components.url
    }

    public static func routePrefix(dashboard: String) -> String {
        if let path = URL(string: dashboard)?.path,
           path == "/teamrouter" || path.hasPrefix("/teamrouter/") {
            return "/teamrouter"
        }
        return "/teamclaude"
    }

    static func endpoint(base: URL, route: String, prefix: String) -> URL? {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        let cleanRoute = route.hasPrefix("/") ? String(route.dropFirst()) : route
        components?.path = cleanRoute.isEmpty ? prefix : "\(prefix)/\(cleanRoute)"
        return components?.url
    }

    public static func parseDetails(_ details: JSONValue, readableAt: Date? = nil,
                                    defaultProvider: Provider = .claude,
                                    now: Date) throws -> ClaudeResetStatus {
        let provider: Provider
        switch details["provider"]?.string {
        case "codex": provider = .codex
        case "claude": provider = .claude
        default: provider = defaultProvider
        }
        let upstreamName = provider == .codex ? "Codex" : "Anthropic"
        let ineligibleReason = details["ineligibleReason"]?.string
        let eligible = details["eligible"]?.bool ?? (ineligibleReason == nil)
        let next = details["nextGrantId"]?.string
        let errorText = details["error"]?.string
        let retryAt = date(fromMillis: details["retryAt"])
        let grants = (details["grants"]?.array ?? []).compactMap { grant -> ClaudeResetGrant? in
            guard let id = grant["id"]?.string, !id.isEmpty else { return nil }
            let serverBlocked = grant["blocked"]?.string
            let serverWarnings = grant["warnings"]?.array?.compactMap(\.string)
            let usableNow = grant["usableNow"]?.bool ?? (serverBlocked == nil)
            let paused = grant["paused"]?.bool ?? false
            let isNext = (grant["next"]?.bool == true) || (id == next)
            let defaultKind: ClaudeResetGrant.Kind = provider == .codex ? .codex : .weekly
            return ClaudeResetGrant(
                id: id,
                kind: ClaudeResetGrant.Kind(rawValue: grant["kind"]?.string ?? "") ?? defaultKind,
                label: grant["label"]?.string,
                resetsLeft: grant["resetsLeft"]?.int ?? 0,
                resetsTotal: grant["resetsTotal"]?.int,
                clears: grant["clears"]?.array?.compactMap(\.string) ?? [],
                endsAt: date(fromMillis: grant["endsAt"]),
                usableNow: usableNow,
                paused: paused,
                useRequiresLimit: grant["useRequiresLimit"]?.bool,
                unavailableReason: grant["unavailableReason"]?.string,
                isNext: isNext,
                serverBlocked: serverBlocked,
                serverWarnings: serverWarnings)
        }
        if let errorText, !errorText.isEmpty, grants.isEmpty {
            let limited = errorText.contains("429") || retryAt != nil
            throw Failure(message: limited ? "\(upstreamName) rate-limited the read" : errorText,
                          retryAt: retryAt ?? readableAt, sent: false, rateLimited: limited)
        }
        let readAt = date(fromMillis: details["seenAt"]) ?? now
        return ClaudeResetStatus(
            provider: provider,
            eligible: eligible,
            ineligibleReason: ineligibleReason,
            atLimit: details["atLimit"]?.bool == true,
            exhausted: details["exhausted"]?.array?.compactMap(\.string) ?? [],
            cooldownUntil: date(fromMillis: details["cooldownUntil"]),
            weeklyResetsAt: date(fromMillis: details["weeklyResetsAt"]),
            grants: grants.sorted { ($0.endsAt ?? .distantFuture, $0.id) < ($1.endsAt ?? .distantFuture, $1.id) },
            readAt: readAt,
            readableAt: readableAt,
            stale: details["stale"]?.bool == true,
            error: errorText,
            fleetHoldUntil: date(fromMillis: details["fleetHoldUntil"]))
    }

    public static func parseStatus(_ answer: JSONValue, now: Date) throws -> ClaudeResetStatus {
        guard answer["ok"]?.bool == true else {
            let message = answer["error"]?.string ?? "No answer from the proxy"
            let limited = answer["status"]?.int == 429
            throw Failure(message: limited ? "Anthropic rate-limited the read" : message,
                          retryAt: date(fromMillis: answer["retryAt"]), rateLimited: limited)
        }
        if let details = answer["details"], details.object != nil {
            return try parseDetails(details, readableAt: date(fromMillis: answer["readableAt"]), now: now)
        }
        return try parseDetails(answer, readableAt: date(fromMillis: answer["readableAt"]), now: now)
    }

    public static func parseClaim(_ answer: JSONValue?) throws -> Verdict {
        guard let answer else { throw Failure(message: "No answer from the proxy", sent: true) }
        guard answer["ok"]?.bool == true else {
            let limited = answer["status"]?.int == 429
            throw Failure(message: limited ? "Anthropic rate-limited the request"
                          : answer["error"]?.string ?? "The spend request failed",
                          retryAt: date(fromMillis: answer["retryAt"]), sent: answer["sent"]?.bool != false,
                          rateLimited: limited)
        }
        let cleared = answer["cleared"]?.array?.compactMap(\.string) ?? []
        switch answer["result"]?.string {
        case "reset": return .spent(cleared: cleared, resetsLeft: answer["resetsLeft"]?.int, replay: false)
        case "already_used": return .spent(cleared: cleared, resetsLeft: answer["resetsLeft"]?.int, replay: true)
        case let result? where ["not_limited", "cooldown", "ineligible", "unavailable"].contains(result):
            return .declined(words(result) + (answer["reason"]?.string.map { ": \(words($0))" } ?? ""))
        case let other:
            throw Failure(message: "Unexpected answer \(other ?? "without a result")", sent: true)
        }
    }

    static func stripManualPrefix(_ text: String) -> String {
        if let range = text.range(of: #"^Manual reset on "[^"]*":\s*"#, options: .regularExpression) {
            return String(text[range.upperBound...])
        }
        return text
    }

    public static func parseRedeem(status: Int, json: JSONValue?, provider: Provider = .claude) throws -> Verdict {
        let rawError = json?["error"]?.string ?? json?["error"]?["message"]?.string
        let upstreamName = provider == .codex ? "Codex" : "Anthropic"
        switch status {
        case 200:
            guard json?["ok"]?.bool == true, json?["redeemed"]?.bool == true else {
                throw Failure(message: rawError ?? "Unexpected answer from the proxy", sent: true)
            }
            let cleared = json?["cleared"]?.array?.compactMap(\.string) ?? []
            let left = json?["resetsLeft"]?.int
            let result = json?["result"]?.string
            let replay = result == "already_used" || result == "already_redeemed"
            return .spent(cleared: cleared, resetsLeft: left, replay: replay)
        case 409:
            let message = stripManualPrefix(rawError ?? "The proxy declined the reset")
            return .declined(message)
        case 502:
            throw Failure(message: rawError ?? "No verdict from \(upstreamName)", sent: true)
        case 401:
            throw Failure(message: apiKeyRequiredMessage, sent: false, authRequired: true)
        case 400, 403, 404, 413, 501:
            throw Failure(message: rawError ?? "The proxy refused the request (HTTP \(status))", sent: false)
        default:
            throw Failure(message: rawError ?? "Unexpected proxy response (HTTP \(status))", sent: true)
        }
    }

    /// Read all cached Claude and Codex reset listings held in memory by the proxy (`GET /teamclaude/resets`).
    /// Sends no request upstream. Codex entries are keyed by `codex:<account>` to match `AccountSnapshot.id`.
    public static func fetchCached(dashboard: String, port: Int? = nil, apiKey: String? = nil,
                                   session: URLSession = .shared, now: Date = Date(),
                                   timeout: TimeInterval = 15) async throws -> [String: ClaudeResetStatus] {
        let (status, json) = try await requestJSON(
            dashboard: dashboard, port: port, apiKey: apiKey, route: "resets", method: "GET",
            body: nil, session: session, timeout: timeout, sentOnTransportError: false)
        try ensureSuccess(status: status, json: json)
        var result: [String: ClaudeResetStatus] = [:]
        for entry in json?["accounts"]?.array ?? [] {
            guard let rawProvider = entry["provider"]?.string,
                  rawProvider == "claude" || rawProvider == "codex",
                  let name = entry["account"]?.string, !name.isEmpty,
                  let details = entry["details"], details.object != nil else { continue }
            let provider: Provider = rawProvider == "codex" ? .codex : .claude
            let accountID = provider == .codex ? AccountDefaults.codexPoolPrefix + name : name
            let readable = date(fromMillis: entry["readableAt"])
            if let parsed = try? parseDetails(details, readableAt: readable, defaultProvider: provider, now: now) {
                result[accountID] = parsed
            }
        }
        return result
    }

    /// Read one pooled account's resets through the proxy (`POST /teamclaude/resets/read`). Spends nothing.
    public static func list(dashboard: String, port: Int? = nil, apiKey: String? = nil,
                            account: String, provider: Provider = .claude, session: URLSession = .shared,
                            now: Date = Date(), timeout: TimeInterval = 30) async throws -> ClaudeResetStatus {
        let (status, json) = try await requestJSON(
            dashboard: dashboard, port: port, apiKey: apiKey, route: "resets/read", method: "POST",
            body: ["account": account], session: session, timeout: timeout, sentOnTransportError: false)
        try ensureSuccess(status: status, json: json, provider: provider)
        guard let details = json?["details"], details.object != nil else {
            throw Failure(message: json?["error"]?.string ?? "The proxy returned no reset status", sent: false)
        }
        return try parseDetails(details, readableAt: date(fromMillis: json?["readableAt"]),
                                defaultProvider: provider, now: now)
    }

    /// Spend one banked reset through the proxy (`POST /teamclaude/resets/redeem`). Cannot be undone.
    public static func claim(dashboard: String, port: Int? = nil, apiKey: String? = nil,
                             account: String, grantID: String, provider: Provider = .claude,
                             session: URLSession = .shared, timeout: TimeInterval = 45) async throws -> Verdict {
        let pattern = provider == .codex ? #"^[A-Za-z0-9._:-]{1,128}$"# : #"^[a-z0-9_-]{1,40}$"#
        guard grantID.range(of: pattern, options: .regularExpression) != nil else {
            throw Failure(message: "malformed reset id", sent: false)
        }
        let (status, json) = try await requestJSON(
            dashboard: dashboard, port: port, apiKey: apiKey, route: "resets/redeem", method: "POST",
            body: ["account": account, "grantId": grantID], session: session, timeout: timeout,
            sentOnTransportError: true)
        return try parseRedeem(status: status, json: json, provider: provider)
    }

    private static func requestJSON(dashboard: String, port: Int?, apiKey: String?, route: String,
                                    method: String, body: [String: Any]?, session: URLSession,
                                    timeout: TimeInterval, sentOnTransportError: Bool) async throws -> (Int, JSONValue?) {
        guard let base = controlBaseURL(dashboard: dashboard, port: port),
              let url = endpoint(base: base, route: route, prefix: routePrefix(dashboard: dashboard)) else {
            throw Failure(message: "Invalid dashboard URL \"\(dashboard)\"", sent: false)
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        if let apiKey, !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure(message: error.localizedDescription, sent: sentOnTransportError)
        }
        guard let http = response as? HTTPURLResponse else {
            throw Failure(message: "Invalid response from proxy", sent: sentOnTransportError)
        }
        let parsed = try? JSONValue.parse(data)
        return (http.statusCode, parsed)
    }

    private static func ensureSuccess(status: Int, json: JSONValue?, provider: Provider = .claude) throws {
        if status == 401 {
            throw Failure(message: apiKeyRequiredMessage, sent: false, authRequired: true)
        }
        let message = json?["error"]?.string ?? json?["error"]?["message"]?.string
        let retryAt = date(fromMillis: json?["retryAt"]) ?? date(fromMillis: json?["details"]?["retryAt"])
        if status == 429 {
            let upstreamName = provider == .codex ? "Codex" : "Anthropic"
            throw Failure(message: "\(upstreamName) rate-limited the read", retryAt: retryAt, sent: false, rateLimited: true)
        }
        guard status == 200, json?["ok"]?.bool == true else {
            throw Failure(message: message ?? "The proxy returned HTTP \(status)", retryAt: retryAt, sent: false)
        }
    }
}
