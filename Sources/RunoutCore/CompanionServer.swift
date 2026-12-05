import Foundation
import Network

public struct CompanionFailure: Error, Sendable, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

public protocol CompanionServerDelegate: Sendable {
    func snapshot() async -> CompanionSnapshot
    func history(since: Date?) async -> HistoryDeltaResponse
    func forceRefresh() async -> CompanionSnapshot
    func switchClaudeAccount(_ accountID: String) async -> ActionResponse
    func updateExtraUsage(_ request: ExtraUsageRequest) async -> ActionResponse
    func restartProxy() async -> ActionResponse
    func cachedClaudeResets(_ accountID: String) async -> ClaudeResetStatus?
    func readClaudeResets(_ accountID: String) async -> Result<ClaudeResetStatus, CompanionFailure>
    func spendReset(_ request: SpendResetRequest) async -> ActionResponse
    func upsertSubscription(_ record: SubscriptionRecord) async -> CompanionSnapshot
    func deleteSubscription(accountID: String) async -> CompanionSnapshot
    func upsertDevice(_ registration: DeviceRegistration) async -> DeviceRegistration
    func deleteDevice(id: String) async
    func sendTestPush(deviceID: String) async -> ActionResponse
}

/// Embedded HTTP/1.1 + SSE companion API server bound to loopback (and optionally LAN) using `NWListener`.
public actor CompanionServer {
    public private(set) var boundPort: UInt16?
    public private(set) var isRunning = false
    public private(set) var lastError: String?

    private var token: String
    private let delegate: CompanionServerDelegate
    private var listener: NWListener?
    private var sseClients: [UUID: NWConnection] = [:]
    private var keepaliveTask: Task<Void, Never>?
    private var spendCache: [String: ActionResponse] = [:]

    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]
        return enc
    }()

    private let decoder: JSONDecoder = {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }()

    public init(token: String, delegate: CompanionServerDelegate) {
        self.token = token
        self.delegate = delegate
    }

    public func updateToken(_ newToken: String) {
        token = newToken
    }

    public func start(port: UInt16, allowLocalNetwork: Bool, hostName: String) async throws -> UInt16 {
        stop()
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let nwPort: NWEndpoint.Port = port == 0 ? .any : (NWEndpoint.Port(rawValue: port) ?? .any)
        let listener: NWListener
        if !allowLocalNetwork {
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: nwPort)
            listener = try NWListener(using: params)
        } else {
            listener = try NWListener(using: params, on: nwPort)
            listener.service = NWListener.Service(name: hostName, type: "_runoutbar._tcp")
        }
        self.listener = listener

        let (stream, continuation) = AsyncStream<Result<UInt16, Error>>.makeStream()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                continuation.yield(.success(listener.port?.rawValue ?? port))
                continuation.finish()
            case .failed(let error):
                continuation.yield(.failure(error))
                continuation.finish()
            case .cancelled:
                continuation.finish()
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { await self?.accept(connection) }
        }
        listener.start(queue: .global())

        var iterator = stream.makeAsyncIterator()
        guard let outcome = await iterator.next() else {
            throw ServerError.failedToStart("Listener cancelled before becoming ready")
        }
        let actualPort = try outcome.get()
        self.boundPort = actualPort
        self.isRunning = true
        self.lastError = nil
        startKeepaliveLoop()
        return actualPort
    }

    public func stop() {
        keepaliveTask?.cancel()
        keepaliveTask = nil
        listener?.cancel()
        listener = nil
        for conn in sseClients.values { conn.cancel() }
        sseClients.removeAll()
        boundPort = nil
        isRunning = false
    }

    public func broadcast(snapshot: CompanionSnapshot) {
        guard !sseClients.isEmpty, let data = try? encoder.encode(snapshot) else { return }
        let frame = Data("event: snapshot\ndata: \(String(decoding: data, as: UTF8.self))\n\n".utf8)
        for (id, conn) in sseClients {
            conn.send(content: frame, completion: .contentProcessed { [weak self] error in
                if error != nil {
                    Task { await self?.removeSSEClient(id) }
                }
            })
        }
    }

    private func startKeepaliveLoop() {
        keepaliveTask?.cancel()
        keepaliveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(25))
                guard !Task.isCancelled else { break }
                await self?.sendKeepalive()
            }
        }
    }

    private func sendKeepalive() {
        guard !sseClients.isEmpty else { return }
        let frame = Data(": keepalive\n\n".utf8)
        for (id, conn) in sseClients {
            conn.send(content: frame, completion: .contentProcessed { [weak self] error in
                if error != nil {
                    Task { await self?.removeSSEClient(id) }
                }
            })
        }
    }

    private func removeSSEClient(_ id: UUID) {
        sseClients.removeValue(forKey: id)?.cancel()
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: .global())
        readHTTPRequest(connection: connection, buffer: Data()) { [weak self] request in
            guard let self else { connection.cancel(); return }
            guard let request else { connection.cancel(); return }
            Task { await self.handle(request, on: connection) }
        }
    }

    private func handle(_ req: ParsedHTTPRequest, on connection: NWConnection) async {
        let (path, query) = splitPathAndQuery(req.target)

        if req.method == "GET", path == "/v1/health" {
            let snap = await delegate.snapshot()
            let health = HealthResponse(ok: true, hostName: snap.hostName, appVersion: snap.appVersion,
                                        schemaVersion: snap.schemaVersion)
            sendJSON(status: 200, reason: "OK", value: health, on: connection)
            return
        }

        guard isAuthorized(headers: req.headers) else {
            sendError(status: 401, message: "Unauthorized", on: connection)
            return
        }

        switch (req.method, path) {
        case ("GET", "/v1/events"):
            let id = UUID()
            sseClients[id] = connection
            connection.stateUpdateHandler = { [weak self] state in
                if case .cancelled = state { Task { await self?.removeSSEClient(id) } }
                if case .failed = state { Task { await self?.removeSSEClient(id) } }
            }
            let headers = "HTTP/1.1 200 OK\r\n"
                + "Content-Type: text/event-stream\r\n"
                + "Cache-Control: no-cache\r\n"
                + "Connection: keep-alive\r\n\r\n"
            let snap = await delegate.snapshot()
            var payload = Data(headers.utf8)
            if let data = try? encoder.encode(snap) {
                payload.append(Data("event: snapshot\ndata: \(String(decoding: data, as: UTF8.self))\n\n".utf8))
            }
            connection.send(content: payload, completion: .contentProcessed { [weak self] error in
                if error != nil {
                    Task { await self?.removeSSEClient(id) }
                }
            })

        case ("GET", "/v1/snapshot"):
            let snap = await delegate.snapshot()
            guard let data = try? encoder.encode(snap) else {
                sendError(status: 500, message: "Encoding error", on: connection)
                return
            }
            let etag = Self.etag(for: data)
            if req.headers["if-none-match"] == etag {
                sendRaw(status: 304, reason: "Not Modified", headers: ["ETag": etag], body: Data(), on: connection)
                return
            }
            sendRaw(status: 200, reason: "OK", headers: [
                "Content-Type": "application/json",
                "ETag": etag,
            ], body: data, on: connection)

        case ("GET", "/v1/history"):
            let since = query["since"].flatMap(Double.init).map { Date(timeIntervalSince1970: $0) }
            let delta = await delegate.history(since: since)
            sendJSON(status: 200, reason: "OK", value: delta, on: connection)

        case ("POST", "/v1/refresh"):
            let snap = await delegate.forceRefresh()
            sendJSON(status: 200, reason: "OK", value: snap, on: connection)

        case ("POST", "/v1/actions/switch"):
            guard let body = try? decoder.decode(SwitchAccountRequest.self, from: req.body) else {
                sendError(status: 400, message: "Invalid switch payload", on: connection)
                return
            }
            let resp = await delegate.switchClaudeAccount(body.account)
            sendJSON(status: resp.ok ? 200 : 400, reason: resp.ok ? "OK" : "Bad Request", value: resp, on: connection)

        case ("POST", "/v1/actions/extra-usage"):
            guard let body = try? decoder.decode(ExtraUsageRequest.self, from: req.body) else {
                sendError(status: 400, message: "Invalid extra-usage payload", on: connection)
                return
            }
            let resp = await delegate.updateExtraUsage(body)
            sendJSON(status: resp.ok ? 200 : 400, reason: resp.ok ? "OK" : "Bad Request", value: resp, on: connection)

        case ("POST", "/v1/actions/proxy/restart"):
            let resp = await delegate.restartProxy()
            sendJSON(status: resp.ok ? 200 : 500, reason: resp.ok ? "OK" : "Error", value: resp, on: connection)

        case ("POST", "/v1/actions/resets/spend"):
            guard let body = try? decoder.decode(SpendResetRequest.self, from: req.body),
                  !body.idempotencyKey.isEmpty else {
                sendError(status: 400, message: "Invalid spend reset payload", on: connection)
                return
            }
            if let cached = spendCache[body.idempotencyKey] {
                sendJSON(status: cached.ok ? 200 : 400, reason: "OK", value: cached, on: connection)
                return
            }
            let resp = await delegate.spendReset(body)
            if resp.outcome != "uncertain" {
                spendCache[body.idempotencyKey] = resp
                if spendCache.count > 128 { spendCache.removeAll() }
            }
            sendJSON(status: resp.ok ? 200 : 400, reason: resp.ok ? "OK" : "Bad Request", value: resp, on: connection)

        default:
            await handleDynamicRoute(method: req.method, path: path, body: req.body, on: connection)
        }
    }

    private func handleDynamicRoute(method: String, path: String, body: Data, on connection: NWConnection) async {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map {
            String($0).removingPercentEncoding ?? String($0)
        }
        // /v1/accounts/:id/resets  or  /v1/accounts/:id/resets/read
        if parts.count >= 4, parts[0] == "v1", parts[1] == "accounts", parts[3] == "resets" {
            let accountID = parts[2]
            if method == "GET", parts.count == 4 {
                if let cached = await delegate.cachedClaudeResets(accountID) {
                    sendJSON(status: 200, reason: "OK", value: cached, on: connection)
                } else {
                    sendError(status: 404, message: "No cached resets for \(accountID)", on: connection)
                }
                return
            }
            if method == "POST", parts.count == 5, parts[4] == "read" {
                switch await delegate.readClaudeResets(accountID) {
                case .success(let status):
                    sendJSON(status: 200, reason: "OK", value: status, on: connection)
                case .failure(let failure):
                    sendError(status: 502, message: failure.message, on: connection)
                }
                return
            }
        }

        // /v1/subscriptions/:accountID
        if parts.count == 3, parts[0] == "v1", parts[1] == "subscriptions" {
            let accountID = parts[2]
            if method == "PUT" {
                guard var record = try? decoder.decode(SubscriptionRecord.self, from: body) else {
                    sendError(status: 400, message: "Invalid subscription payload", on: connection)
                    return
                }
                record.id = accountID
                let snap = await delegate.upsertSubscription(record)
                sendJSON(status: 200, reason: "OK", value: snap, on: connection)
                return
            }
            if method == "DELETE" {
                let snap = await delegate.deleteSubscription(accountID: accountID)
                sendJSON(status: 200, reason: "OK", value: snap, on: connection)
                return
            }
        }

        // /v1/devices/:id  or  /v1/devices/:id/test-push
        if parts.count >= 3, parts[0] == "v1", parts[1] == "devices" {
            let deviceID = parts[2]
            if method == "PUT", parts.count == 3 {
                guard var reg = try? decoder.decode(DeviceRegistration.self, from: body) else {
                    sendError(status: 400, message: "Invalid device registration", on: connection)
                    return
                }
                reg.id = deviceID
                reg.updatedAt = Date()
                let saved = await delegate.upsertDevice(reg)
                sendJSON(status: 200, reason: "OK", value: saved, on: connection)
                return
            }
            if method == "DELETE", parts.count == 3 {
                await delegate.deleteDevice(id: deviceID)
                sendJSON(status: 200, reason: "OK", value: ActionResponse(ok: true, message: "Removed"), on: connection)
                return
            }
            if method == "POST", parts.count == 4, parts[3] == "test-push" {
                let resp = await delegate.sendTestPush(deviceID: deviceID)
                sendJSON(status: resp.ok ? 200 : 400, reason: resp.ok ? "OK" : "Error", value: resp, on: connection)
                return
            }
        }

        sendError(status: 404, message: "Not Found", on: connection)
    }

    // MARK: - HTTP Parsing & Auth

    public enum ServerError: LocalizedError {
        case failedToStart(String)
        public var errorDescription: String? {
            if case .failedToStart(let msg) = self { return msg }
            return nil
        }
    }

    private struct ParsedHTTPRequest: Sendable {
        var method: String
        var target: String
        var headers: [String: String]
        var body: Data
    }

    private func isAuthorized(headers: [String: String]) -> Bool {
        guard let auth = headers["authorization"], auth.lowercased().hasPrefix("bearer ") else {
            return false
        }
        let presented = String(auth.dropFirst("bearer ".count)).trimmingCharacters(in: .whitespaces)
        return Self.constantTimeEquals(presented, token)
    }

    private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let lhs = Array(a.utf8)
        let rhs = Array(b.utf8)
        guard !lhs.isEmpty, lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<lhs.count { diff |= lhs[i] ^ rhs[i] }
        return diff == 0
    }

    private static func etag(for data: Data) -> String {
        // FNV-1a 64-bit hash for fast lightweight ETag comparison.
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in data {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return "\"\(String(hash, radix: 16))\""
    }

    private func splitPathAndQuery(_ target: String) -> (String, [String: String]) {
        guard let qIndex = target.firstIndex(of: "?") else { return (target, [:]) }
        let path = String(target[..<qIndex])
        let queryString = String(target[target.index(after: qIndex)...])
        var query: [String: String] = [:]
        for pair in queryString.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            let k = String(parts[0]).removingPercentEncoding ?? String(parts[0])
            let v = parts.count > 1 ? (String(parts[1]).removingPercentEncoding ?? String(parts[1])) : ""
            query[k] = v
        }
        return (path, query)
    }

    private func sendJSON<T: Encodable>(status: Int, reason: String, value: T, on connection: NWConnection) {
        guard let data = try? encoder.encode(value) else {
            sendError(status: 500, message: "Encoding failure", on: connection)
            return
        }
        sendRaw(status: status, reason: reason, headers: ["Content-Type": "application/json"], body: data,
                on: connection)
    }

    private func sendError(status: Int, message: String, on connection: NWConnection) {
        sendJSON(status: status, reason: message, value: ActionResponse(ok: false, message: message), on: connection)
    }

    private func sendRaw(status: Int, reason: String, headers: [String: String], body: Data,
                         on connection: NWConnection) {
        var headerText = "HTTP/1.1 \(status) \(reason)\r\n"
        for (k, v) in headers { headerText += "\(k): \(v)\r\n" }
        headerText += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(headerText.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in connection.cancel() })
    }

    private nonisolated func readHTTPRequest(connection: NWConnection, buffer: Data,
                                             done: @escaping @Sendable (ParsedHTTPRequest?) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { chunk, _, isComplete, error in
            if error != nil { done(nil); return }
            var data = buffer
            if let chunk { data.append(chunk) }
            if data.count > 1_048_576 { done(nil); return }
            if let split = data.range(of: Data("\r\n\r\n".utf8)) {
                let headerText = String(decoding: data[..<split.lowerBound], as: UTF8.self)
                let lines = headerText.split(separator: "\r\n", omittingEmptySubsequences: false)
                let requestLine = lines.first?.split(separator: " ") ?? []
                guard requestLine.count >= 2 else { done(nil); return }
                let method = String(requestLine[0]).uppercased()
                let target = String(requestLine[1])
                var headers: [String: String] = [:]
                for line in lines.dropFirst() {
                    if let colon = line.firstIndex(of: ":") {
                        let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                        let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                        headers[k] = v
                    }
                }
                let contentLength = max(0, min(1_048_576, headers["content-length"].flatMap(Int.init) ?? 0))
                let bodyData = Data(data[split.upperBound...])
                if bodyData.count >= contentLength {
                    done(ParsedHTTPRequest(method: method, target: target, headers: headers,
                                           body: Data(bodyData.prefix(contentLength))))
                    return
                }
                if isComplete { done(nil); return }
            } else if isComplete {
                done(nil)
                return
            }
            self.readHTTPRequest(connection: connection, buffer: data, done: done)
        }
    }
}
