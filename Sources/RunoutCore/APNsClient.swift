import CryptoKit
import Foundation

public enum APNsPushType: String, Sendable {
    case alert
    case background
    case liveactivity
}

public enum APNsDeliveryOutcome: Sendable, Equatable {
    case sent
    case invalidToken
    case failed(status: Int?, reason: String)
}

public protocol PushTransport: Sendable {
    func send(token: String, environment: APNsEnvironment, topic: String,
              pushType: APNsPushType, priority: Int, collapseID: String?,
              payload: Data, config: APNsConfig) async -> APNsDeliveryOutcome
}

public enum APNsJWT {
    public static func makeToken(teamID: String, keyID: String, privateKeyPEM: String,
                                 issuedAt: Date = Date()) throws -> String {
        let key = try P256.Signing.PrivateKey(pemRepresentation: privateKeyPEM)
        let header = try JSONSerialization.data(withJSONObject: [
            "alg": "ES256",
            "kid": keyID.trimmingCharacters(in: .whitespacesAndNewlines),
        ])
        let claims = try JSONSerialization.data(withJSONObject: [
            "iss": teamID.trimmingCharacters(in: .whitespacesAndNewlines),
            "iat": Int(issuedAt.timeIntervalSince1970),
        ])
        let input = "\(base64URL(header)).\(base64URL(claims))"
        let signature = try key.signature(for: Data(input.utf8))
        return "\(input).\(base64URL(signature.rawRepresentation))"
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

public actor DirectAPNsTransport: PushTransport {
    private let session: URLSession
    private var cachedJWT: (fingerprint: String, issuedAt: Date, jwt: String)?

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func send(token: String, environment: APNsEnvironment, topic: String,
                     pushType: APNsPushType, priority: Int, collapseID: String?,
                     payload: Data, config: APNsConfig) async -> APNsDeliveryOutcome {
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanToken.isEmpty else { return .failed(status: nil, reason: "Empty device token") }
        let jwt: String
        do {
            jwt = try currentJWT(config: config, now: Date())
        } catch {
            return .failed(status: nil, reason: "Invalid APNs .p8 key: \(error.localizedDescription)")
        }

        let host = environment == .production ? "api.push.apple.com" : "api.sandbox.push.apple.com"
        guard let url = URL(string: "https://\(host)/3/device/\(cleanToken)") else {
            return .failed(status: nil, reason: "Malformed APNs URL")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.httpBody = payload
        request.setValue("bearer \(jwt)", forHTTPHeaderField: "authorization")
        request.setValue(topic, forHTTPHeaderField: "apns-topic")
        request.setValue(pushType.rawValue, forHTTPHeaderField: "apns-push-type")
        request.setValue("\(priority)", forHTTPHeaderField: "apns-priority")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        if let collapseID, !collapseID.isEmpty {
            request.setValue(String(collapseID.prefix(64)), forHTTPHeaderField: "apns-collapse-id")
        }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .failed(status: nil, reason: "Non-HTTP response from APNs")
            }
            if http.statusCode == 200 {
                return .sent
            }
            let reason = (try? JSONDecoder().decode(APNsErrorBody.self, from: data).reason)
                ?? "HTTP \(http.statusCode)"
            if http.statusCode == 410 || reason == "BadDeviceToken" || reason == "Unregistered"
                || reason == "DeviceTokenNotForTopic" {
                return .invalidToken
            }
            return .failed(status: http.statusCode, reason: reason)
        } catch {
            return .failed(status: nil, reason: error.localizedDescription)
        }
    }

    private func currentJWT(config: APNsConfig, now: Date) throws -> String {
        let fp = "\(config.teamID)|\(config.keyID)|\(config.privateKeyPEM.hashValue)"
        if let cached = cachedJWT, cached.fingerprint == fp, now.timeIntervalSince(cached.issuedAt) < 45 * 60 {
            return cached.jwt
        }
        let fresh = try APNsJWT.makeToken(teamID: config.teamID, keyID: config.keyID,
                                           privateKeyPEM: config.privateKeyPEM, issuedAt: now)
        cachedJWT = (fp, now, fresh)
        return fresh
    }

    private struct APNsErrorBody: Decodable {
        var reason: String?
    }
}

public actor APNsCoordinator {
    public struct SyncResult: Sendable, Equatable {
        public var invalidatedDeviceTokens: Set<String> = []
        public var clearedLiveActivityDevices: Set<String> = []
        public var errors: [String] = []
    }

    private let transport: PushTransport
    private var lastSilentPushAt: [String: Date] = [:]
    private var lastWidgetSnapshot: WidgetSnapshot?
    private var lastLiveActivityState: [String: LiveActivityContent] = [:]
    private var lastLiveActivityPushAt: [String: Date] = [:]
    private var activeLiveDevices: Set<String> = []

    static let maxPayloadBytes = 3_850
    static let silentThrottleInterval: TimeInterval = 20 * 60
    static let liveActivityUpdateMinInterval: TimeInterval = 60

    public init(transport: PushTransport = DirectAPNsTransport()) {
        self.transport = transport
    }

    public func sendAlerts(_ notices: [Notice], widgetSnapshot: WidgetSnapshot,
                           devices: [DeviceRegistration], config: APNsConfig,
                           now: Date = Date()) async -> SyncResult {
        var result = SyncResult()
        guard !notices.isEmpty, config.isValid else { return result }

        for device in devices {
            guard let token = device.apnsToken, !token.isEmpty else { continue }
            let prefs = device.alertPreferences
            guard prefs.enabled else { continue }
            let inQuiet = prefs.isInQuietHours(at: now)

            for notice in notices {
                guard shouldSend(notice, preferences: prefs) else { continue }
                if inQuiet && notice.interruption != .timeSensitive { continue }
                guard let payload = buildAlertPayload(notice: notice, widgetSnapshot: widgetSnapshot) else { continue }
                let outcome = await transport.send(
                    token: token,
                    environment: device.apnsEnvironment,
                    topic: config.bundleID,
                    pushType: .alert,
                    priority: notice.interruption == .passive ? 5 : 10,
                    collapseID: "runout.\(notice.category.rawValue).\(notice.accountID ?? "global")",
                    payload: payload,
                    config: config
                )
                handleOutcome(outcome, token: token, result: &result)
            }
        }
        return result
    }

    public func sendSilentWidgetUpdateIfNeeded(widgetSnapshot: WidgetSnapshot,
                                             devices: [DeviceRegistration],
                                             config: APNsConfig, now: Date = Date()) async -> SyncResult {
        var result = SyncResult()
        guard config.isValid else { return result }
        let significantChange = hasSignificantChange(from: lastWidgetSnapshot, to: widgetSnapshot)
        guard significantChange else { return result }
        lastWidgetSnapshot = widgetSnapshot

        for device in devices {
            guard let token = device.apnsToken, !token.isEmpty else { continue }
            if let prev = lastSilentPushAt[device.id], now.timeIntervalSince(prev) < Self.silentThrottleInterval {
                continue
            }
            guard let payload = buildSilentWidgetPayload(widgetSnapshot: widgetSnapshot) else { continue }
            lastSilentPushAt[device.id] = now
            let outcome = await transport.send(
                token: token,
                environment: device.apnsEnvironment,
                topic: config.bundleID,
                pushType: .background,
                priority: 5,
                collapseID: "runout.widget",
                payload: payload,
                config: config
            )
            handleOutcome(outcome, token: token, result: &result)
        }
        return result
    }

    public func syncLiveActivities(snapshot: CompanionSnapshot, history: History,
                                   devices: [DeviceRegistration], config: APNsConfig,
                                   now: Date = Date()) async -> SyncResult {
        var result = SyncResult()
        guard config.isValid else { return result }
        let topic = "\(config.bundleID).push-type.liveactivity"

        for device in devices {
            let state = LiveActivityContent.derive(from: snapshot, history: history,
                                                   preferences: device.alertPreferences, now: now)
            if let state {
                if let updateToken = device.liveActivityUpdateToken, !updateToken.isEmpty {
                    let prev = lastLiveActivityState[device.id]
                    let lastAt = lastLiveActivityPushAt[device.id] ?? .distantPast
                    let changed = prev?.mode != state.mode || prev?.headline != state.headline
                        || prev?.spendText != state.spendText || prev?.detail != state.detail
                    guard changed || now.timeIntervalSince(lastAt) >= Self.liveActivityUpdateMinInterval else {
                        continue
                    }
                    guard let payload = buildLiveActivityPayload(event: "update", state: state,
                                                                 hostName: nil, dismissalDate: nil, now: now) else {
                        continue
                    }
                    lastLiveActivityState[device.id] = state
                    lastLiveActivityPushAt[device.id] = now
                    activeLiveDevices.insert(device.id)
                    let outcome = await transport.send(
                        token: updateToken,
                        environment: device.apnsEnvironment,
                        topic: topic,
                        pushType: .liveactivity,
                        priority: 10,
                        collapseID: "runout.live",
                        payload: payload,
                        config: config
                    )
                    handleOutcome(outcome, token: updateToken, result: &result)
                } else if let startToken = device.liveActivityStartToken, !startToken.isEmpty,
                          !activeLiveDevices.contains(device.id) {
                    guard let payload = buildLiveActivityPayload(event: "start", state: state,
                                                                 hostName: snapshot.hostName,
                                                                 dismissalDate: nil, now: now) else {
                        continue
                    }
                    lastLiveActivityState[device.id] = state
                    lastLiveActivityPushAt[device.id] = now
                    activeLiveDevices.insert(device.id)
                    let outcome = await transport.send(
                        token: startToken,
                        environment: device.apnsEnvironment,
                        topic: topic,
                        pushType: .liveactivity,
                        priority: 10,
                        collapseID: "runout.live",
                        payload: payload,
                        config: config
                    )
                    handleOutcome(outcome, token: startToken, result: &result)
                }
            } else if let updateToken = device.liveActivityUpdateToken, !updateToken.isEmpty {
                let endState = lastLiveActivityState[device.id] ?? LiveActivityContent(
                    mode: .billing,
                    headline: "Resolved",
                    detail: "Back on included quota",
                    accountLabel: snapshot.hostName,
                    colorHex: AccountDefaults.palette[0],
                    updatedAt: now
                )
                guard let payload = buildLiveActivityPayload(event: "end", state: endState,
                                                             hostName: nil,
                                                             dismissalDate: now.addingTimeInterval(30),
                                                             now: now) else {
                    continue
                }
                lastLiveActivityState.removeValue(forKey: device.id)
                activeLiveDevices.remove(device.id)
                let outcome = await transport.send(
                    token: updateToken,
                    environment: device.apnsEnvironment,
                    topic: topic,
                    pushType: .liveactivity,
                    priority: 10,
                    collapseID: "runout.live",
                    payload: payload,
                    config: config
                )
                if outcome == .sent || outcome == .invalidToken {
                    result.clearedLiveActivityDevices.insert(device.id)
                }
                handleOutcome(outcome, token: updateToken, result: &result)
            } else {
                activeLiveDevices.remove(device.id)
                lastLiveActivityState.removeValue(forKey: device.id)
            }
        }
        return result
    }

    public func sendTestPush(device: DeviceRegistration, widgetSnapshot: WidgetSnapshot,
                             config: APNsConfig) async -> APNsDeliveryOutcome {
        guard config.isValid else { return .failed(status: nil, reason: "APNs configuration is incomplete") }
        guard let token = device.apnsToken, !token.isEmpty else {
            return .failed(status: nil, reason: "Device has no APNs token registered")
        }
        let notice = Notice(
            title: "Runout Bar",
            body: "Live pushes from \(widgetSnapshot.hostName) work.",
            category: .quotaTier,
            interruption: .active
        )
        guard let payload = buildAlertPayload(notice: notice, widgetSnapshot: widgetSnapshot) else {
            return .failed(status: nil, reason: "Failed to encode push payload")
        }
        return await transport.send(
            token: token,
            environment: device.apnsEnvironment,
            topic: config.bundleID,
            pushType: .alert,
            priority: 10,
            collapseID: "runout.test",
            payload: payload,
            config: config
        )
    }

    // MARK: - Payload Builders

    public func buildAlertPayload(notice: Notice, widgetSnapshot: WidgetSnapshot) -> Data? {
        let aps: [String: Any] = [
            "alert": ["title": notice.title, "body": notice.body],
            "sound": "default",
            "mutable-content": 1,
            "interruption-level": notice.interruption.apnsValue,
        ]
        var base: [String: Any] = [
            "aps": aps,
            "runout_category": notice.category.rawValue,
        ]
        if let acct = notice.accountID { base["runout_account"] = acct }
        if let signIn = notice.signIn { base["runout_sign_in"] = signIn }
        return encodeBounded(base: base, widgetSnapshot: widgetSnapshot)
    }

    public func buildSilentWidgetPayload(widgetSnapshot: WidgetSnapshot) -> Data? {
        let base: [String: Any] = [
            "aps": ["content-available": 1],
        ]
        return encodeBounded(base: base, widgetSnapshot: widgetSnapshot)
    }

    private func encodeBounded(base: [String: Any], widgetSnapshot: WidgetSnapshot) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let candidates: [WidgetSnapshot] = [
            widgetSnapshot,
            widgetSnapshot.compactForPush(maxAccounts: 4),
            widgetSnapshot.compactForPush(maxAccounts: 0),
        ]
        for candidate in candidates {
            if let widgetData = try? encoder.encode(candidate),
               let widgetString = String(data: widgetData, encoding: .utf8) {
                var full = base
                full["runout_widget"] = widgetString
                if let finalData = try? JSONSerialization.data(withJSONObject: full),
                   finalData.count <= Self.maxPayloadBytes {
                    return finalData
                }
            }
        }
        return try? JSONSerialization.data(withJSONObject: base)
    }

    private func buildLiveActivityPayload(event: String, state: LiveActivityContent,
                                          hostName: String?, dismissalDate: Date?, now: Date) -> Data? {
        let encoder = JSONEncoder()
        guard let stateData = try? encoder.encode(state),
              let stateObj = try? JSONSerialization.jsonObject(with: stateData) else {
            return nil
        }
        var aps: [String: Any] = [
            "timestamp": Int(now.timeIntervalSince1970),
            "event": event,
            "content-state": stateObj,
        ]
        if let dismissalDate {
            aps["dismissal-date"] = Int(dismissalDate.timeIntervalSince1970)
        }
        if event == "start", let hostName {
            aps["attributes-type"] = "RunoutActivityAttributes"
            aps["attributes"] = ["hostName": hostName]
            aps["alert"] = ["title": state.headline, "body": state.detail]
        }
        return try? JSONSerialization.data(withJSONObject: ["aps": aps])
    }

    private func shouldSend(_ notice: Notice, preferences: AlertPreferences) -> Bool {
        switch notice.category {
        case .quotaTier: return preferences.quotaTierAlerts
        case .poolExhausted: return preferences.quotaTierAlerts || preferences.extraUsageAlerts
        case .extraUsage: return preferences.extraUsageAlerts
        case .signIn: return preferences.signInExpiryAlerts
        case .proxyHealth: return preferences.proxyHealthAlerts
        case .update: return true
        case .runway: return preferences.runwayAlerts
        case .lowRemaining: return preferences.lowRemainingThreshold != nil
        case .bankedResetExpiry: return preferences.bankedResetExpiryAlerts
        case .subscription: return preferences.subscriptionAlerts
        case .underUtilization: return preferences.underUtilizationAlerts
        case .prepaidCredit: return preferences.prepaidCreditAlerts
        }
    }

    private func hasSignificantChange(from old: WidgetSnapshot?, to new: WidgetSnapshot) -> Bool {
        guard let old else { return true }
        if old.proxyUp != new.proxyUp || old.globalState != new.globalState
            || old.billingAccount != new.billingAccount || old.warningText != new.warningText {
            return true
        }
        for lane in new.lanes {
            guard let prevLane = old.lanes.first(where: { $0.id == lane.id }) else { return true }
            if prevLane.runOutState != lane.runOutState { return true }
            if let a = prevLane.weeklyLeft, let b = lane.weeklyLeft, abs(a - b) >= 5 { return true }
        }
        for acct in new.accounts {
            guard let prev = old.accounts.first(where: { $0.id == acct.id }) else { return true }
            if prev.routing != acct.routing || prev.billing != acct.billing || prev.stale != acct.stale {
                return true
            }
            if let a = prev.weeklyUsed, let b = acct.weeklyUsed, abs(a - b) >= 5 { return true }
            if let a = prev.sessionUsed, let b = acct.sessionUsed, abs(a - b) >= 10 { return true }
        }
        return false
    }

    private func handleOutcome(_ outcome: APNsDeliveryOutcome, token: String, result: inout SyncResult) {
        switch outcome {
        case .sent:
            break
        case .invalidToken:
            result.invalidatedDeviceTokens.insert(token)
        case .failed(let status, let reason):
            let code = status.map { " (\($0))" } ?? ""
            result.errors.append("APNs\(code): \(reason)")
        }
    }
}
