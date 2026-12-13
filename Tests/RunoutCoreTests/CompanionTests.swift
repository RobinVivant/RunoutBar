import CryptoKit
import Foundation
import Testing
@testable import RunoutCore

@Suite struct CompanionStoreTests {
    @Test func tokenAndAPNsStoreRoundtripWithRestrictedPermissions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("runout-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let tokenURL = dir.appendingPathComponent("companion-token")
        let token = try CompanionTokenStore.loadOrCreate(from: tokenURL)
        #expect(!token.isEmpty)
        #expect(CompanionTokenStore.load(from: tokenURL) == token)

        let attrs = try FileManager.default.attributesOfItem(atPath: tokenURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        let rotated = try CompanionTokenStore.regenerate(at: tokenURL)
        #expect(rotated != token)
        #expect(CompanionTokenStore.load(from: tokenURL) == rotated)

        let p8Key = P256.Signing.PrivateKey()
        let apnsURL = dir.appendingPathComponent("apns-config.json")
        let cfg = APNsConfig(teamID: "TESTTEAM12", keyID: "KEY1234567", bundleID: "com.robinvivant.runout-bar",
                             privateKeyPEM: p8Key.pemRepresentation)
        #expect(cfg.isValid)
        try APNsConfigStore.save(cfg, to: apnsURL)
        #expect(APNsConfigStore.load(from: apnsURL) == cfg)
        let apnsAttrs = try FileManager.default.attributesOfItem(atPath: apnsURL.path)
        #expect((apnsAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test func subscriptionAndDeviceStoresRoundtrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("runout-stores-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let subURL = dir.appendingPathComponent("subscriptions.json")
        let rec = SubscriptionRecord(id: "ada@example.com", planName: "Claude Max", status: .canceling,
                                     billingCycle: .monthly, endsAt: Date(timeIntervalSince1970: 1_900_000_000),
                                     priceMinor: 10_000)
        try SubscriptionStore.save(["ada@example.com": rec], to: subURL)
        #expect(SubscriptionStore.load(from: subURL)["ada@example.com"]?.planName == "Claude Max")

        let devURL = dir.appendingPathComponent("companion-devices.json")
        let dev = DeviceRegistration(id: "iphone-1", name: "Robin iPhone", apnsToken: "abcd", apnsEnvironment: .sandbox)
        let updated = DeviceStore.upsert(dev, into: [])
        try DeviceStore.save(updated, to: devURL)
        #expect(DeviceStore.load(from: devURL).first?.apnsToken == "abcd")
    }
}

@Suite struct APNsTests {
    final class MockPushTransport: PushTransport, @unchecked Sendable {
        struct SentCall: Sendable {
            var token: String
            var environment: APNsEnvironment
            var topic: String
            var pushType: APNsPushType
            var priority: Int
            var collapseID: String?
            var payload: Data
        }

        private let lock = NSLock()
        private(set) var calls: [SentCall] = []
        var nextOutcome: APNsDeliveryOutcome = .sent

        func send(token: String, environment: APNsEnvironment, topic: String, pushType: APNsPushType,
                  priority: Int, collapseID: String?, payload: Data, config: APNsConfig) async -> APNsDeliveryOutcome {
            lock.withLock {
                calls.append(SentCall(token: token, environment: environment, topic: topic,
                                      pushType: pushType, priority: priority, collapseID: collapseID,
                                      payload: payload))
                return nextOutcome
            }
        }
    }

    @Test func jwtSignsWithValidES256HeaderAndClaims() throws {
        let privateKey = P256.Signing.PrivateKey()
        let jwt = try APNsJWT.makeToken(teamID: "TESTTEAM12", keyID: "ABC123DEF4",
                                        privateKeyPEM: privateKey.pemRepresentation,
                                        issuedAt: Date(timeIntervalSince1970: 1_750_000_000))
        let parts = jwt.split(separator: ".")
        #expect(parts.count == 3)

        func decodePart(_ s: Substring) throws -> [String: Any] {
            var b64 = String(s).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while b64.count % 4 != 0 { b64.append("=") }
            let data = try #require(Data(base64Encoded: b64))
            return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }

        let header = try decodePart(parts[0])
        #expect(header["alg"] as? String == "ES256")
        #expect(header["kid"] as? String == "ABC123DEF4")

        let claims = try decodePart(parts[1])
        #expect(claims["iss"] as? String == "TESTTEAM12")
        #expect(claims["iat"] as? Int == 1_750_000_000)

        let signingInput = Data("\(parts[0]).\(parts[1])".utf8)
        var sigB64 = String(parts[2]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while sigB64.count % 4 != 0 { sigB64.append("=") }
        let sigData = try #require(Data(base64Encoded: sigB64))
        let sig = try P256.Signing.ECDSASignature(rawRepresentation: sigData)
        #expect(privateKey.publicKey.isValidSignature(sig, for: signingInput))
    }

    @Test func coordinatorRespectsQuietHoursInterruptionLevelsAndPayloadSize() async throws {
        let mock = MockPushTransport()
        let coordinator = APNsCoordinator(transport: mock)
        let privateKey = P256.Signing.PrivateKey()
        let apnsCfg = APNsConfig(teamID: "TESTTEAM12", keyID: "KEY1", bundleID: "com.robinvivant.runout-bar",
                                 privateKeyPEM: privateKey.pemRepresentation)

        // Quiet hours all day (00:00 -> 23:59) suppresses passive/active but lets timeSensitive through.
        let prefs = AlertPreferences(quietHoursEnabled: true, quietStartMinutes: 0, quietEndMinutes: 23 * 60 + 59)
        let device = DeviceRegistration(id: "dev1", name: "iPhone", apnsToken: "tok1",
                                        apnsEnvironment: .sandbox, alertPreferences: prefs)
        let demo = DemoSnapshot.make()
        let widgetSnap = WidgetSnapshot.from(demo.snapshot, history: demo.history)
        let notices = [
            Notice(title: "Passive", body: "Under use", category: .underUtilization, interruption: .passive),
            Notice(title: "Active", body: "High usage", category: .quotaTier, interruption: .active),
            Notice(title: "Urgent", body: "Sign in expired", category: .signIn, interruption: .timeSensitive),
        ]

        let result = await coordinator.sendAlerts(notices, widgetSnapshot: widgetSnap, devices: [device],
                                                  config: apnsCfg, now: Date())
        #expect(result.errors.isEmpty)
        #expect(mock.calls.count == 1)
        #expect(mock.calls[0].payload.count <= APNsCoordinator.maxPayloadBytes)

        let obj = try #require(JSONSerialization.jsonObject(with: mock.calls[0].payload) as? [String: Any])
        let aps = try #require(obj["aps"] as? [String: Any])
        #expect(aps["interruption-level"] as? String == "time-sensitive")
        #expect(aps["mutable-content"] as? Int == 1)
    }

    @Test func coordinatorHandlesLiveActivityAndInvalidTokens() async throws {
        let mock = MockPushTransport()
        mock.nextOutcome = .invalidToken
        let coordinator = APNsCoordinator(transport: mock)
        let apnsCfg = APNsConfig(teamID: "TESTTEAM12", keyID: "KEY1", bundleID: "com.robinvivant.runout-bar",
                                 privateKeyPEM: P256.Signing.PrivateKey().pemRepresentation)

        var snap = DemoSnapshot.make().snapshot
        snap.accounts[0].extraUsageInfo = ExtraUsage(enabled: true, usedMinor: 420, limitMinor: 5000,
                                                    currency: "USD", exponent: 2, allowed: true, active: true)
        let device = DeviceRegistration(id: "dev1", name: "iPhone", apnsToken: "dead-token",
                                        apnsEnvironment: .production, liveActivityStartToken: "start-tok")
        let res = await coordinator.syncLiveActivities(snapshot: snap, history: History(), devices: [device],
                                                       config: apnsCfg, now: Date())
        #expect(res.invalidatedDeviceTokens.contains("start-tok"))
        #expect(mock.calls.first?.topic == "com.robinvivant.runout-bar.push-type.liveactivity")
        #expect(mock.calls.first?.pushType == .liveactivity)
    }
}

@Suite struct CompanionServerTests {
    actor MockDelegate: CompanionServerDelegate {
        var currentSnap = DemoSnapshot.make().snapshot
        var switchCalls: [String] = []
        var readResetCalls: [String] = []
        var spendCalls: [SpendResetRequest] = []
        var spendOutcome = "spent"
        var subscriptions: [String: SubscriptionRecord] = [:]
        var devices: [String: DeviceRegistration] = [:]
        var cachedResets: [String: ClaudeResetStatus] = [:]

        func setSpendOutcome(_ v: String) { spendOutcome = v }
        func setCachedReset(_ id: String, status: ClaudeResetStatus) { cachedResets[id] = status }

        func snapshot() async -> CompanionSnapshot { currentSnap }
        func history(since: Date?) async -> HistoryDeltaResponse {
            HistoryDeltaResponse(samples: [
                "ada@example.com": [Sample(time: Date(timeIntervalSince1970: 1_700_000_000), values: ["7d": 42])]
            ])
        }
        func forceRefresh() async -> CompanionSnapshot { currentSnap }
        func switchClaudeAccount(_ accountID: String) async -> ActionResponse {
            switchCalls.append(accountID)
            return ActionResponse(ok: true, message: "Switched to \(accountID)", snapshot: currentSnap)
        }
        func updateExtraUsage(_ request: ExtraUsageRequest) async -> ActionResponse {
            ActionResponse(ok: true, message: "Updated", snapshot: currentSnap)
        }
        func restartProxy() async -> ActionResponse {
            ActionResponse(ok: true, message: "Restarted", snapshot: currentSnap)
        }
        func cachedClaudeResets(_ accountID: String) async -> ClaudeResetStatus? { cachedResets[accountID] }
        func readClaudeResets(_ accountID: String) async -> Result<ClaudeResetStatus, CompanionFailure> {
            readResetCalls.append(accountID)
            if let status = cachedResets[accountID] { return .success(status) }
            return .failure(CompanionFailure("none"))
        }
        func spendReset(_ request: SpendResetRequest) async -> ActionResponse {
            spendCalls.append(request)
            return ActionResponse(ok: spendOutcome == "spent", message: spendOutcome, outcome: spendOutcome, snapshot: currentSnap)
        }
        func upsertSubscription(_ record: SubscriptionRecord) async -> CompanionSnapshot {
            subscriptions[record.id] = record
            currentSnap.subscriptions = subscriptions
            return currentSnap
        }
        func deleteSubscription(accountID: String) async -> CompanionSnapshot {
            subscriptions.removeValue(forKey: accountID)
            currentSnap.subscriptions = subscriptions
            return currentSnap
        }
        func upsertDevice(_ registration: DeviceRegistration) async -> DeviceRegistration {
            devices[registration.id] = registration
            return registration
        }
        func deleteDevice(id: String) async {
            devices.removeValue(forKey: id)
        }
        func sendTestPush(deviceID: String) async -> ActionResponse {
            ActionResponse(ok: true, message: "Sent to \(deviceID)")
        }
    }

    @Test func httpRoutesAuthETagIdempotencyAndSSEWork() async throws {
        let delegate = MockDelegate()
        let token = "test-secret-token-123"
        let server = CompanionServer(token: token, delegate: delegate)
        let port = try await server.start(port: 0, allowLocalNetwork: false, hostName: "TestMac")
        defer { Task { await server.stop() } }

        let base = URL(string: "http://127.0.0.1:\(port)")!
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.urlCache = nil
        let session = URLSession(configuration: sessionConfig)
        defer { session.invalidateAndCancel() }

        // 1. /v1/health is public
        let (healthData, healthResp) = try await session.data(from: base.appendingPathComponent("v1/health"))
        #expect((healthResp as? HTTPURLResponse)?.statusCode == 200)
        let health = try decoder.decode(HealthResponse.self, from: healthData)
        #expect(health.hostName == DemoSnapshot.make().snapshot.hostName)

        // 2. /v1/snapshot rejects missing or wrong token
        let (_, unauthResp) = try await session.data(from: base.appendingPathComponent("v1/snapshot"))
        #expect((unauthResp as? HTTPURLResponse)?.statusCode == 401)

        var snapReq = URLRequest(url: base.appendingPathComponent("v1/snapshot"))
        snapReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (snapData, snapResp) = try await session.data(for: snapReq)
        let httpSnap = try #require(snapResp as? HTTPURLResponse)
        #expect(httpSnap.statusCode == 200)
        let etag = try #require(httpSnap.value(forHTTPHeaderField: "ETag"))
        let decodedSnap = try decoder.decode(CompanionSnapshot.self, from: snapData)
        #expect(!decodedSnap.accounts.isEmpty)

        // 3. ETag returns 304 Not Modified
        snapReq.setValue(etag, forHTTPHeaderField: "If-None-Match")
        let (_, notModResp) = try await session.data(for: snapReq)
        #expect((notModResp as? HTTPURLResponse)?.statusCode == 304)

        // 4. Switch action reaches delegate
        var switchReq = URLRequest(url: base.appendingPathComponent("v1/actions/switch"))
        switchReq.httpMethod = "POST"
        switchReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        switchReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        switchReq.httpBody = try encoder.encode(SwitchAccountRequest(account: "work@example.com"))
        let (switchData, switchResp) = try await session.data(for: switchReq)
        #expect((switchResp as? HTTPURLResponse)?.statusCode == 200)
        let actionResp = try decoder.decode(ActionResponse.self, from: switchData)
        #expect(actionResp.ok)
        #expect(await delegate.switchCalls == ["work@example.com"])

        // 5. Spend reset idempotency key deduplicates retries
        var spendReq = URLRequest(url: base.appendingPathComponent("v1/actions/resets/spend"))
        spendReq.httpMethod = "POST"
        spendReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        spendReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        spendReq.httpBody = try encoder.encode(SpendResetRequest(account: "ada@example.com", grantID: "g1", idempotencyKey: "k-1"))
        let (_, r1) = try await session.data(for: spendReq)
        let (_, r2) = try await session.data(for: spendReq)
        #expect((r1 as? HTTPURLResponse)?.statusCode == 200)
        #expect((r2 as? HTTPURLResponse)?.statusCode == 200)
        #expect(await delegate.spendCalls.count == 1)

        // 6. Subscription upsert + device registration + test-push
        var subReq = URLRequest(url: base.appendingPathComponent("v1/subscriptions/ada@example.com"))
        subReq.httpMethod = "PUT"
        subReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        subReq.httpBody = try encoder.encode(SubscriptionRecord(id: "ada@example.com", planName: "Claude Pro"))
        let (subData, subResp) = try await session.data(for: subReq)
        #expect((subResp as? HTTPURLResponse)?.statusCode == 200)
        let subSnap = try decoder.decode(CompanionSnapshot.self, from: subData)
        #expect(subSnap.subscriptions["ada@example.com"]?.planName == "Claude Pro")

        // 7. SSE stream receives initial snapshot frame
        var sseReq = URLRequest(url: base.appendingPathComponent("v1/events"))
        sseReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (bytes, sseResp) = try await session.bytes(for: sseReq)
        #expect((sseResp as? HTTPURLResponse)?.statusCode == 200)
        var collected = ""
        for try await line in bytes.lines {
            collected += line + "\n"
            if line.hasPrefix("data: ") { break }
        }
        #expect(collected.contains("event: snapshot"))
        #expect(collected.contains("data: "))
    }

    @Test func pooledCodexAccountIDsWithSpacesAndParensRouteCleanlyThroughCompanionServer() async throws {
        let delegate = MockDelegate()
        let codexID = "codex:ada@example.com (Codex)"
        let creditID = "RateLimitResetCredit_6959a05252008191ae616fc97d19b365"
        let resetStatus = ClaudeResetStatus(
            provider: .codex, eligible: true, atLimit: true, exhausted: ["weekly"],
            grants: [ClaudeResetGrant(id: creditID, kind: .codex, label: "Weekly reset",
                                      resetsLeft: 1, clears: [], usableNow: true, paused: false, isNext: false)],
            readAt: Date()
        )
        await delegate.setCachedReset(codexID, status: resetStatus)

        let token = "test-secret-token-codex"
        let server = CompanionServer(token: token, delegate: delegate)
        let port = try await server.start(port: 0, allowLocalNetwork: false, hostName: "TestMac")
        defer { Task { await server.stop() } }

        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/%?&#")
        let encodedID = try #require(codexID.addingPercentEncoding(withAllowedCharacters: allowed))
        var comps = URLComponents(string: "http://127.0.0.1:\(port)")!
        comps.percentEncodedPath = "/v1/accounts/\(encodedID)/resets/read"
        let readURL = try #require(comps.url)
        #expect(!readURL.absoluteString.contains("%2520"))

        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        var readReq = URLRequest(url: readURL)
        readReq.httpMethod = "POST"
        readReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (readData, readResp) = try await session.data(for: readReq)
        #expect((readResp as? HTTPURLResponse)?.statusCode == 200)
        let decoded = try decoder.decode(ClaudeResetStatus.self, from: readData)
        #expect(decoded.provider == .codex)
        #expect(decoded.grants.first?.id == creditID)
        #expect(await delegate.readResetCalls == [codexID])

        var spendReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/actions/resets/spend")!)
        spendReq.httpMethod = "POST"
        spendReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        spendReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        spendReq.httpBody = try encoder.encode(SpendResetRequest(account: codexID, grantID: creditID, idempotencyKey: "codex-k1"))
        let (_, spendResp) = try await session.data(for: spendReq)
        #expect((spendResp as? HTTPURLResponse)?.statusCode == 200)
        #expect(await delegate.spendCalls.first?.account == codexID)
        #expect(await delegate.spendCalls.first?.grantID == creditID)
    }
}
