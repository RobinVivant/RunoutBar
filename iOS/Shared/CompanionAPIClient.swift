import Foundation
import RunoutDomain

public enum CompanionAPIError: LocalizedError, Sendable {
    case notConfigured
    case unauthorized
    case httpError(Int, String)
    case unreachable([String])
    case decodingFailed

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Mac companion endpoint or pairing token is not configured."
        case .unauthorized:
            return "Authentication failed (401). Re-scan the QR code on your Mac."
        case .httpError(let status, let message):
            return message.isEmpty ? "Server returned HTTP \(status)." : message
        case .unreachable(let attempts):
            if attempts.isEmpty {
                return "Could not reach your Mac over Tailscale or local Wi-Fi."
            }
            return "Could not reach your Mac (\(attempts.joined(separator: "; ")))."
        case .decodingFailed:
            return "Could not decode response from Runout Bar."
        }
    }
}

public struct EndpointTarget: Sendable {
    public var url: URL
    public var label: String

    public init(url: URL, label: String) {
        self.url = url
        self.label = label
    }
}

public actor CompanionAPIClient {
    private var config: CompanionEndpointConfig
    private var token: String

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public init(config: CompanionEndpointConfig, token: String) {
        self.config = config
        self.token = token
    }

    public func updateCredentials(config: CompanionEndpointConfig, token: String) {
        self.config = config
        self.token = token
    }

    // MARK: - Snapshots & History

    public func fetchSnapshot(
        etag: String? = nil,
        timeout: TimeInterval = 8
    ) async throws -> (snapshot: CompanionSnapshot?, etag: String?, transport: String, notModified: Bool) {
        var extraHeaders: [String: String] = [:]
        if let etag {
            extraHeaders["If-None-Match"] = etag
        }
        let (data, response, label) = try await performWithFallback(
            method: "GET",
            path: "v1/snapshot",
            queryItems: [],
            body: nil,
            extraHeaders: extraHeaders,
            timeout: timeout
        )
        if response.statusCode == 304 {
            return (nil, response.value(forHTTPHeaderField: "ETag") ?? etag, label, true)
        }
        guard (200..<300).contains(response.statusCode) else {
            throw decodeError(status: response.statusCode, data: data)
        }
        guard let snap = try? decoder.decode(CompanionSnapshot.self, from: data) else {
            throw CompanionAPIError.decodingFailed
        }
        let nextETag = response.value(forHTTPHeaderField: "ETag")
        return (snap, nextETag, label, false)
    }

    public func fetchHistory(since: Date? = nil, timeout: TimeInterval = 8) async throws -> HistoryDeltaResponse {
        var query: [URLQueryItem] = []
        if let since {
            query.append(URLQueryItem(name: "since", value: String(Int(since.timeIntervalSince1970))))
        }
        let (data, response, _) = try await performWithFallback(
            method: "GET",
            path: "v1/history",
            queryItems: query,
            body: nil,
            timeout: timeout
        )
        guard (200..<300).contains(response.statusCode) else {
            throw decodeError(status: response.statusCode, data: data)
        }
        guard let delta = try? decoder.decode(HistoryDeltaResponse.self, from: data) else {
            throw CompanionAPIError.decodingFailed
        }
        return delta
    }

    public func forceRefresh() async throws -> (snapshot: CompanionSnapshot, transport: String) {
        let (data, response, label) = try await performWithFallback(
            method: "POST",
            path: "v1/refresh",
            queryItems: [],
            body: nil,
            timeout: 20
        )
        guard (200..<300).contains(response.statusCode) else {
            throw decodeError(status: response.statusCode, data: data)
        }
        guard let snap = try? decoder.decode(CompanionSnapshot.self, from: data) else {
            throw CompanionAPIError.decodingFailed
        }
        return (snap, label)
    }

    // MARK: - Actions

    public func switchAccount(_ accountID: String) async throws -> ActionResponse {
        try await postAction(path: "v1/actions/switch", payload: SwitchAccountRequest(account: accountID))
    }

    public func updateExtraUsage(_ request: ExtraUsageRequest) async throws -> ActionResponse {
        try await postAction(path: "v1/actions/extra-usage", payload: request)
    }

    public func restartProxy() async throws -> ActionResponse {
        let (data, response, _) = try await performWithFallback(
            method: "POST",
            path: "v1/actions/proxy/restart",
            queryItems: [],
            body: nil,
            timeout: 25
        )
        if let parsed = try? decoder.decode(ActionResponse.self, from: data) {
            return parsed
        }
        guard (200..<300).contains(response.statusCode) else {
            throw decodeError(status: response.statusCode, data: data)
        }
        return ActionResponse(ok: true, message: "Restart requested")
    }

    public func cachedClaudeResets(_ accountID: String) async throws -> ClaudeResetStatus? {
        let encoded = Self.encodePathSegment(accountID)
        let (data, response, _) = try await performWithFallback(
            method: "GET",
            path: "v1/accounts/\(encoded)/resets",
            queryItems: [],
            body: nil,
            timeout: 8
        )
        if response.statusCode == 404 { return nil }
        guard (200..<300).contains(response.statusCode) else {
            throw decodeError(status: response.statusCode, data: data)
        }
        return try? decoder.decode(ClaudeResetStatus.self, from: data)
    }

    public func readClaudeResets(_ accountID: String) async throws -> ClaudeResetStatus {
        let encoded = Self.encodePathSegment(accountID)
        let (data, response, _) = try await performWithFallback(
            method: "POST",
            path: "v1/accounts/\(encoded)/resets/read",
            queryItems: [],
            body: nil,
            timeout: 22
        )
        guard (200..<300).contains(response.statusCode) else {
            throw decodeError(status: response.statusCode, data: data)
        }
        guard let status = try? decoder.decode(ClaudeResetStatus.self, from: data) else {
            throw CompanionAPIError.decodingFailed
        }
        return status
    }

    public func spendReset(_ request: SpendResetRequest) async throws -> ActionResponse {
        let body = try encoder.encode(request)
        let (data, response, _) = try await performWithFallback(
            method: "POST",
            path: "v1/actions/resets/spend",
            queryItems: [],
            body: body,
            timeout: 35
        )
        if let parsed = try? decoder.decode(ActionResponse.self, from: data) {
            return parsed
        }
        guard (200..<300).contains(response.statusCode) else {
            throw decodeError(status: response.statusCode, data: data)
        }
        return ActionResponse(ok: true, message: "Reset applied")
    }

    // MARK: - Subscriptions & Devices

    public func upsertSubscription(_ record: SubscriptionRecord) async throws -> CompanionSnapshot {
        let encoded = Self.encodePathSegment(record.id)
        let body = try encoder.encode(record)
        let (data, response, _) = try await performWithFallback(
            method: "PUT",
            path: "v1/subscriptions/\(encoded)",
            queryItems: [],
            body: body,
            timeout: 8
        )
        guard (200..<300).contains(response.statusCode) else {
            throw decodeError(status: response.statusCode, data: data)
        }
        guard let snap = try? decoder.decode(CompanionSnapshot.self, from: data) else {
            throw CompanionAPIError.decodingFailed
        }
        return snap
    }

    public func deleteSubscription(accountID: String) async throws -> CompanionSnapshot {
        let encoded = Self.encodePathSegment(accountID)
        let (data, response, _) = try await performWithFallback(
            method: "DELETE",
            path: "v1/subscriptions/\(encoded)",
            queryItems: [],
            body: nil,
            timeout: 8
        )
        guard (200..<300).contains(response.statusCode) else {
            throw decodeError(status: response.statusCode, data: data)
        }
        guard let snap = try? decoder.decode(CompanionSnapshot.self, from: data) else {
            throw CompanionAPIError.decodingFailed
        }
        return snap
    }

    public func upsertDevice(_ registration: DeviceRegistration) async throws -> DeviceRegistration {
        let encoded = Self.encodePathSegment(registration.id)
        let body = try encoder.encode(registration)
        let (data, response, _) = try await performWithFallback(
            method: "PUT",
            path: "v1/devices/\(encoded)",
            queryItems: [],
            body: body,
            timeout: 8
        )
        guard (200..<300).contains(response.statusCode) else {
            throw decodeError(status: response.statusCode, data: data)
        }
        guard let saved = try? decoder.decode(DeviceRegistration.self, from: data) else {
            throw CompanionAPIError.decodingFailed
        }
        return saved
    }

    public func deleteDevice(id: String) async throws {
        let encoded = Self.encodePathSegment(id)
        let (data, response, _) = try await performWithFallback(
            method: "DELETE",
            path: "v1/devices/\(encoded)",
            queryItems: [],
            body: nil,
            timeout: 8
        )
        guard (200..<300).contains(response.statusCode) else {
            throw decodeError(status: response.statusCode, data: data)
        }
    }

    public func sendTestPush(deviceID: String) async throws -> ActionResponse {
        let encoded = Self.encodePathSegment(deviceID)
        let (data, response, _) = try await performWithFallback(
            method: "POST",
            path: "v1/devices/\(encoded)/test-push",
            queryItems: [],
            body: nil,
            timeout: 12
        )
        if let parsed = try? decoder.decode(ActionResponse.self, from: data) {
            return parsed
        }
        guard (200..<300).contains(response.statusCode) else {
            throw decodeError(status: response.statusCode, data: data)
        }
        return ActionResponse(ok: true, message: "Test push sent")
    }

    // MARK: - SSE Stream

    public nonisolated func eventsStream() -> AsyncThrowingStream<(CompanionSnapshot, String), Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let targets = await self.orderedTargets()
                    let bearer = await self.currentToken()
                    guard !targets.isEmpty, !bearer.isEmpty else {
                        throw CompanionAPIError.notConfigured
                    }

                    var lastError: Error = CompanionAPIError.unreachable([])
                    for target in targets {
                        if Task.isCancelled { break }
                        guard let sseURL = Self.buildURL(base: target.url, percentEncodedRelativePath: "v1/events") else {
                            continue
                        }
                        var request = URLRequest(url: sseURL)
                        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
                        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                        request.timeoutInterval = targets.count > 1 ? 6 : 12

                        let config = URLSessionConfiguration.default
                        config.timeoutIntervalForRequest = targets.count > 1 ? 6 : 15
                        config.timeoutIntervalForResource = 60 * 60 * 24
                        let session = URLSession(configuration: config)
                        defer { session.invalidateAndCancel() }

                        do {
                            let (bytes, response) = try await session.bytes(for: request)
                            guard let http = response as? HTTPURLResponse else { continue }
                            if http.statusCode == 401 {
                                throw CompanionAPIError.unauthorized
                            }
                            guard (200..<300).contains(http.statusCode) else {
                                throw CompanionAPIError.httpError(http.statusCode, "SSE failed")
                            }

                            let sseDecoder = JSONDecoder()
                            sseDecoder.dateDecodingStrategy = .iso8601
                            var eventName = ""

                            for try await line in bytes.lines {
                                if Task.isCancelled { break }
                                if line.hasPrefix("event:") {
                                    eventName = String(line.dropFirst("event:".count))
                                        .trimmingCharacters(in: .whitespaces)
                                } else if line.hasPrefix("data:") {
                                    let payload = String(line.dropFirst("data:".count))
                                        .trimmingCharacters(in: .whitespaces)
                                    if (eventName.isEmpty || eventName == "snapshot"),
                                       let jsonData = payload.data(using: .utf8),
                                       let snap = try? sseDecoder.decode(CompanionSnapshot.self, from: jsonData) {
                                        continuation.yield((snap, target.label))
                                    }
                                    eventName = ""
                                } else if line.isEmpty {
                                    eventName = ""
                                }
                            }
                            continuation.finish()
                            return
                        } catch let err as CompanionAPIError {
                            if case .unauthorized = err { throw err }
                            lastError = err
                        } catch {
                            lastError = error
                        }
                    }
                    continuation.finish(throwing: lastError)
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    // MARK: - Static Helpers

    public static func probeHealth(baseURL: URL, timeout: TimeInterval = 4) async throws -> HealthResponse {
        guard let url = buildURL(base: baseURL, percentEncodedRelativePath: "v1/health") else {
            throw CompanionAPIError.notConfigured
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw CompanionAPIError.httpError((response as? HTTPURLResponse)?.statusCode ?? 0, "Health check failed")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let health = try? decoder.decode(HealthResponse.self, from: data) else {
            throw CompanionAPIError.decodingFailed
        }
        return health
    }

    public static func fetchWidgetSnapshot(timeout: TimeInterval = 6) async -> WidgetSnapshot? {
        guard let config = AppGroupStore.loadEndpointConfig(),
              !config.isDemoMode,
              let token = SharedKeychain.loadToken(),
              !token.isEmpty else {
            return nil
        }
        let client = CompanionAPIClient(config: config, token: token)
        guard let (maybeSnap, etag, transport, _) = try? await client.fetchSnapshot(timeout: timeout),
              let snap = maybeSnap else {
            return nil
        }
        var history = AppGroupStore.loadHistory()
        history.record(snap.accounts, now: snap.generatedAt)
        AppGroupStore.saveSnapshot(snap)
        AppGroupStore.saveHistory(history)
        AppGroupStore.saveETag(etag)
        AppGroupStore.saveLastSyncDate(Date())
        AppGroupStore.saveLastEndpointUsed(transport)
        let widget = WidgetSnapshot.from(snap, history: history, now: snap.generatedAt)
        AppGroupStore.saveWidgetSnapshot(widget)
        return widget
    }

    // MARK: - Internal Transport

    private func currentToken() -> String { token }

    private func orderedTargets() -> [EndpointTarget] {
        var result: [EndpointTarget] = []
        let ts = config.tailscaleURL.flatMap { Self.normalizedBaseURL($0) }
        let lan = config.localURL.flatMap { Self.normalizedBaseURL($0) }

        switch config.preferredMode {
        case .tailscaleOnly:
            if let ts { result.append(EndpointTarget(url: ts, label: "Tailscale")) }
        case .localOnly:
            if let lan { result.append(EndpointTarget(url: lan, label: "Local Wi-Fi")) }
        case .auto:
            if let ts { result.append(EndpointTarget(url: ts, label: "Tailscale")) }
            if let lan { result.append(EndpointTarget(url: lan, label: "Local Wi-Fi")) }
        }
        return result
    }

    private static func normalizedBaseURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var comps = URLComponents(string: trimmed) else { return nil }
        if comps.scheme == nil { comps.scheme = "https" }
        return comps.url
    }

    private func postAction<T: Encodable>(path: String, payload: T) async throws -> ActionResponse {
        let body = try encoder.encode(payload)
        let (data, response, _) = try await performWithFallback(
            method: "POST",
            path: path,
            queryItems: [],
            body: body,
            timeout: 15
        )
        if let parsed = try? decoder.decode(ActionResponse.self, from: data) {
            return parsed
        }
        guard (200..<300).contains(response.statusCode) else {
            throw decodeError(status: response.statusCode, data: data)
        }
        return ActionResponse(ok: true, message: "Done")
    }

    private func performWithFallback(
        method: String,
        path: String,
        queryItems: [URLQueryItem],
        body: Data?,
        extraHeaders: [String: String] = [:],
        timeout: TimeInterval
    ) async throws -> (Data, HTTPURLResponse, String) {
        let targets = orderedTargets()
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targets.isEmpty, !trimmedToken.isEmpty else {
            throw CompanionAPIError.notConfigured
        }

        var failureDescriptions: [String] = []
        for (index, target) in targets.enumerated() {
            guard let finalURL = Self.buildURL(
                base: target.url,
                percentEncodedRelativePath: path,
                queryItems: queryItems
            ) else { continue }

            var request = URLRequest(url: finalURL)
            request.httpMethod = method
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("Bearer \(trimmedToken)", forHTTPHeaderField: "Authorization")
            if body != nil {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = body
            }
            for (k, v) in extraHeaders {
                request.setValue(v, forHTTPHeaderField: k)
            }
            // Use short timeout for primary Tailscale attempt when LAN fallback is also configured.
            let isFallbackAvailable = index < targets.count - 1
            request.timeoutInterval = isFallbackAvailable ? min(timeout, 3.0) : timeout

            do {
                let (data, resp) = try await URLSession.shared.data(for: request)
                guard let http = resp as? HTTPURLResponse else { continue }
                if http.statusCode == 401 {
                    throw CompanionAPIError.unauthorized
                }
                return (data, http, target.label)
            } catch let err as CompanionAPIError {
                throw err
            } catch {
                failureDescriptions.append("\(target.label): \(error.localizedDescription)")
            }
        }
        throw CompanionAPIError.unreachable(failureDescriptions)
    }

    private func decodeError(status: Int, data: Data) -> CompanionAPIError {
        if status == 401 { return .unauthorized }
        if let action = try? decoder.decode(ActionResponse.self, from: data), !action.message.isEmpty {
            return .httpError(status, action.message)
        }
        return .httpError(status, "HTTP \(status)")
    }

    static func buildURL(base: URL, percentEncodedRelativePath: String, queryItems: [URLQueryItem] = []) -> URL? {
        guard var comps = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        var basePath = comps.percentEncodedPath
        while basePath.hasSuffix("/") { basePath.removeLast() }
        let trimmed = percentEncodedRelativePath.hasPrefix("/")
            ? String(percentEncodedRelativePath.dropFirst())
            : percentEncodedRelativePath
        comps.percentEncodedPath = basePath.isEmpty ? "/\(trimmed)" : "\(basePath)/\(trimmed)"
        if !queryItems.isEmpty { comps.queryItems = queryItems }
        return comps.url
    }

    private static func encodePathSegment(_ raw: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/%?&#")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }
}
