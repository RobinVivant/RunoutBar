import Foundation
import RunoutCore

extension AppModel {
    var companionTailscaleURL: String? {
        if let override = companionSettings.tailscaleURLOverride?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return override
        }
        return tailscaleStatus.serveConfigured ? tailscaleStatus.serveURL : nil
    }

    var companionLocalURL: String? {
        guard companionSettings.allowLocalNetwork,
              let ip = localLANIP, !ip.isEmpty else { return nil }
        let port = companionPort ?? companionSettings.port
        return "http://\(ip):\(port)"
    }

    var pairingPayload: PairingPayload? {
        guard let token = companionToken, !token.isEmpty else { return nil }
        let ts = companionTailscaleURL
        let lan = companionLocalURL
        guard ts != nil || lan != nil else { return nil }
        return PairingPayload(
            tailscaleURL: ts,
            localURL: lan,
            token: token,
            hostName: TailscaleHelper.currentHostName()
        )
    }

    var effectiveAlertPreferences: AlertPreferences {
        let active = companionDevices.filter { $0.alertPreferences.enabled }
        guard !active.isEmpty else { return AlertPreferences() }
        var combined = AlertPreferences(
            enabled: true,
            quotaTierAlerts: active.contains { $0.alertPreferences.quotaTierAlerts },
            runwayAlerts: active.contains { $0.alertPreferences.runwayAlerts },
            lowRemainingThreshold: active.compactMap { $0.alertPreferences.lowRemainingThreshold }.max(),
            extraUsageAlerts: active.contains { $0.alertPreferences.extraUsageAlerts },
            signInExpiryAlerts: active.contains { $0.alertPreferences.signInExpiryAlerts },
            bankedResetExpiryAlerts: active.contains { $0.alertPreferences.bankedResetExpiryAlerts },
            subscriptionAlerts: active.contains { $0.alertPreferences.subscriptionAlerts },
            underUtilizationAlerts: active.contains { $0.alertPreferences.underUtilizationAlerts },
            underUtilizationWindowHours: active.map { $0.alertPreferences.underUtilizationWindowHours }.max() ?? 24,
            underUtilizationMaxUsedPercent: active.map { $0.alertPreferences.underUtilizationMaxUsedPercent }.max() ?? 50,
            prepaidCreditAlerts: active.contains { $0.alertPreferences.prepaidCreditAlerts },
            proxyHealthAlerts: active.contains { $0.alertPreferences.proxyHealthAlerts },
            liveActivityOnBilling: active.contains { $0.alertPreferences.liveActivityOnBilling },
            liveActivityOnCriticalRunway: active.contains { $0.alertPreferences.liveActivityOnCriticalRunway },
            quietHoursEnabled: false
        )
        // Ensure a single low-threshold alert fires cleanly even if all active devices use custom thresholds.
        if combined.lowRemainingThreshold == nil && companionDevices.isEmpty {
            combined.lowRemainingThreshold = 20
        }
        return combined
    }

    func makeCompanionSnapshot() -> CompanionSnapshot {
        var identityMap: [String: AccountIdentity] = [:]
        for account in accounts {
            identityMap[account.id] = identity(account.id)
        }
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.8.0"
        return CompanionSnapshot(
            schemaVersion: 1,
            generatedAt: Date(),
            lastRefresh: lastRefresh,
            hostName: TailscaleHelper.currentHostName(),
            appVersion: appVersion,
            accounts: accounts,
            identities: identityMap,
            proxy: proxy,
            teamClaudeDisabled: teamClaudeDisabled,
            teamClaudeFound: teamClaudeFound,
            proxyServiceInstalled: proxyServiceInstalled,
            installedTeamClaude: installedTeamClaude,
            latestTeamClaude: latestTeamClaude,
            canEditExtraUsage: canEditLocalTeamClaudeConfig,
            googleSessionActivity: googleSessionActivity,
            workWeek: config.workWeek,
            subscriptions: subscriptions,
            claudeResets: claudeResets,
            tailscaleURL: companionTailscaleURL
        )
    }

    func startCompanionIfEnabled() async {
        guard !demo, !readOnly else { return }
        localLANIP = TailscaleHelper.localLANAddress()
        await refreshCompanionNetworkStatus()
        guard companionSettings.enabled else { return }
        do {
            let token = try CompanionTokenStore.loadOrCreate()
            companionToken = token
            try await startOrRestartCompanionServer(token: token)
            await autoConfigureTailscaleServeIfNeeded()
        } catch {
            companionRunning = false
            companionError = error.localizedDescription
        }
    }

    func setCompanionEnabled(_ enabled: Bool) async {
        if refusedInDemo() { return }
        companionSettings.enabled = enabled
        saveCompanionSettings()
        companionError = nil
        tailscaleServeSetupURL = nil
        if enabled {
            tailscaleAutoAttempted = false
            do {
                let token = try CompanionTokenStore.loadOrCreate()
                companionToken = token
                try await startOrRestartCompanionServer(token: token)
                await refreshCompanionNetworkStatus()
                await autoConfigureTailscaleServeIfNeeded()
            } catch {
                companionRunning = false
                companionError = error.localizedDescription
            }
        } else {
            await companionServer?.stop()
            companionServer = nil
            companionPort = nil
            companionRunning = false
            await TailscaleHelper.disableServe(httpsPort: companionSettings.tailscaleHTTPSPort)
            await refreshCompanionNetworkStatus()
        }
    }

    func setCompanionAllowLocalNetwork(_ allow: Bool) async {
        if refusedInDemo() { return }
        companionSettings.allowLocalNetwork = allow
        saveCompanionSettings()
        localLANIP = TailscaleHelper.localLANAddress()
        if companionSettings.enabled, let token = companionToken {
            do {
                try await startOrRestartCompanionServer(token: token)
            } catch {
                companionRunning = false
                companionError = error.localizedDescription
            }
        }
    }

    func setCompanionPorts(local: UInt16, tailscaleHTTPS: UInt16) async {
        if refusedInDemo() { return }
        let oldHTTPS = companionSettings.tailscaleHTTPSPort
        if oldHTTPS != tailscaleHTTPS {
            await TailscaleHelper.disableServe(httpsPort: oldHTTPS)
        }
        companionSettings.port = local
        companionSettings.tailscaleHTTPSPort = tailscaleHTTPS
        tailscaleAutoAttempted = false
        saveCompanionSettings()
        if companionSettings.enabled, let token = companionToken {
            do {
                try await startOrRestartCompanionServer(token: token)
            } catch {
                companionRunning = false
                companionError = error.localizedDescription
            }
        }
        await refreshCompanionNetworkStatus()
        await autoConfigureTailscaleServeIfNeeded()
    }

    func setCompanionTailscaleOverride(_ rawURL: String?) {
        if refusedInDemo() { return }
        let trimmed = rawURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        companionSettings.tailscaleURLOverride = (trimmed?.isEmpty == false) ? trimmed : nil
        saveCompanionSettings()
    }

    func regenerateCompanionToken() async {
        if refusedInDemo() { return }
        do {
            let newToken = try CompanionTokenStore.regenerate()
            companionToken = newToken
            await companionServer?.updateToken(newToken)
            flash("Rotated companion pairing token")
        } catch {
            companionError = error.localizedDescription
        }
    }

    func refreshCompanionNetworkStatus() async {
        localLANIP = TailscaleHelper.localLANAddress()
        let localPort = companionPort ?? companionSettings.port
        tailscaleStatus = await TailscaleHelper.detectStatus(
            localPort: localPort,
            httpsPort: companionSettings.tailscaleHTTPSPort
        )
    }

    func configureTailscaleServe() async {
        if refusedInDemo() { return }
        guard !tailscaleConfiguring else { return }
        tailscaleConfiguring = true
        tailscaleAutoAttempted = false
        tailscaleServeSetupURL = nil
        companionError = nil
        defer { tailscaleConfiguring = false }
        do {
            let localPort = companionPort ?? companionSettings.port
            let url = try await TailscaleHelper.configureServe(
                localPort: localPort,
                httpsPort: companionSettings.tailscaleHTTPSPort
            )
            await refreshCompanionNetworkStatus()
            await companionServer?.broadcast(snapshot: makeCompanionSnapshot())
            flash("Tailscale Serve ready at \(url)")
        } catch TailscaleHelper.ServeError.needsTailnetEnable(let setupURL) {
            tailscaleServeSetupURL = setupURL
            companionError = "Enable Serve on your tailnet once to automate Tailscale HTTPS."
        } catch {
            companionError = error.localizedDescription
        }
    }

    func autoConfigureTailscaleServeIfNeeded() async {
        guard !demo, !readOnly,
              companionSettings.enabled,
              companionRunning,
              !tailscaleConfiguring,
              companionSettings.tailscaleURLOverride == nil,
              tailscaleStatus.installed,
              tailscaleStatus.online,
              !tailscaleStatus.serveConfigured,
              !tailscaleAutoAttempted else { return }

        tailscaleAutoAttempted = true
        tailscaleConfiguring = true
        defer { tailscaleConfiguring = false }
        do {
            let localPort = companionPort ?? companionSettings.port
            let url = try await TailscaleHelper.configureServe(
                localPort: localPort,
                httpsPort: companionSettings.tailscaleHTTPSPort
            )
            tailscaleServeSetupURL = nil
            companionError = nil
            await refreshCompanionNetworkStatus()
            await companionServer?.broadcast(snapshot: makeCompanionSnapshot())
            flash("Tailscale Serve ready at \(url)")
        } catch TailscaleHelper.ServeError.needsTailnetEnable(let setupURL) {
            tailscaleServeSetupURL = setupURL
            companionError = "Enable Serve on your tailnet once to automate Tailscale HTTPS."
        } catch {
            companionError = error.localizedDescription
        }
    }

    func importAPNsKey(from url: URL, teamID: String, keyID: String, bundleID: String) throws {
        if refusedInDemo() { return }
        let pem = try String(contentsOf: url, encoding: .utf8)
        let config = APNsConfig(
            teamID: teamID.trimmingCharacters(in: .whitespacesAndNewlines),
            keyID: keyID.trimmingCharacters(in: .whitespacesAndNewlines),
            bundleID: bundleID.trimmingCharacters(in: .whitespacesAndNewlines),
            privateKeyPEM: pem
        )
        guard config.isValid else {
            throw NSError(
                domain: "RunoutBar.APNs",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Invalid Team ID, Key ID, or EC P-256 .p8 private key."]
            )
        }
        try APNsConfigStore.save(config)
        apnsConfig = config
        flash("Saved APNs push key (\(config.keyID))")
    }

    func clearAPNsConfig() {
        if refusedInDemo() { return }
        try? APNsConfigStore.clear()
        apnsConfig = nil
        flash("Cleared APNs configuration")
    }

    func removeCompanionDevice(_ id: String) {
        if refusedInDemo() { return }
        companionDevices.removeAll { $0.id == id }
        saveCompanionDevices()
    }

    func sendTestPushToDevice(_ id: String) async -> ActionResponse {
        if refusedInDemo() { return ActionResponse(ok: false, message: "Demo mode is active") }
        guard let device = companionDevices.first(where: { $0.id == id }) else {
            return ActionResponse(ok: false, message: "Device not registered")
        }
        guard let apns = apnsConfig, apns.isValid else {
            return ActionResponse(ok: false, message: "Configure an Apple APNs .p8 key on Mac first")
        }
        let widgetSnap = WidgetSnapshot.from(makeCompanionSnapshot(), history: history, now: now)
        let outcome = await apnsCoordinator.sendTestPush(device: device, widgetSnapshot: widgetSnap, config: apns)
        switch outcome {
        case .sent:
            flash("Test push sent to \(device.name)")
            return ActionResponse(ok: true, message: "Test push sent to \(device.name)")
        case .invalidToken:
            if let idx = companionDevices.firstIndex(where: { $0.id == id }) {
                companionDevices[idx].apnsToken = nil
                saveCompanionDevices()
            }
            return ActionResponse(ok: false, message: "APNs rejected device token as invalid")
        case .failed(let status, let reason):
            let code = status.map { " (\($0))" } ?? ""
            return ActionResponse(ok: false, message: "APNs\(code): \(reason)")
        }
    }

    func upsertSubscription(_ record: SubscriptionRecord) {
        if refusedInDemo() { return }
        subscriptions[record.id] = record
        saveSubscriptions()
        let notices = evaluateAlerts()
        onChange?()
        Task { await syncCompanionAfterRefresh(notices: notices) }
    }

    func deleteSubscription(accountID: String) {
        if refusedInDemo() { return }
        subscriptions.removeValue(forKey: accountID)
        saveSubscriptions()
        onChange?()
        let snap = makeCompanionSnapshot()
        Task { await companionServer?.broadcast(snapshot: snap) }
    }

    func syncCompanionAfterRefresh(notices: [Notice]) async {
        guard !demo, !readOnly else { return }
        if companionSettings.enabled && !tailscaleStatus.serveConfigured {
            let wasOnline = tailscaleStatus.online
            if !wasOnline || !tailscaleAutoAttempted {
                await refreshCompanionNetworkStatus()
                if !wasOnline && tailscaleStatus.online {
                    tailscaleAutoAttempted = false
                }
                await autoConfigureTailscaleServeIfNeeded()
            }
        }
        let snap = makeCompanionSnapshot()
        if let server = companionServer {
            await server.broadcast(snapshot: snap)
        }
        guard let apns = apnsConfig, apns.isValid, !companionDevices.isEmpty else { return }
        let widgetSnap = WidgetSnapshot.from(snap, history: history, now: now)
        let alertResult = await apnsCoordinator.sendAlerts(
            notices,
            widgetSnapshot: widgetSnap,
            devices: companionDevices,
            config: apns,
            now: now
        )
        let silentResult = await apnsCoordinator.sendSilentWidgetUpdateIfNeeded(
            widgetSnapshot: widgetSnap,
            devices: companionDevices,
            config: apns,
            now: now
        )
        let liveResult = await apnsCoordinator.syncLiveActivities(
            snapshot: snap,
            history: history,
            devices: companionDevices,
            config: apns,
            now: now
        )

        let badTokens = alertResult.invalidatedDeviceTokens
            .union(silentResult.invalidatedDeviceTokens)
            .union(liveResult.invalidatedDeviceTokens)
        let clearedLive = liveResult.clearedLiveActivityDevices
        var changed = false
        for i in companionDevices.indices {
            if let t = companionDevices[i].apnsToken, badTokens.contains(t) {
                companionDevices[i].apnsToken = nil
                changed = true
            }
            if let t = companionDevices[i].liveActivityUpdateToken,
               badTokens.contains(t) || clearedLive.contains(companionDevices[i].id) {
                companionDevices[i].liveActivityUpdateToken = nil
                changed = true
            }
            if let t = companionDevices[i].liveActivityStartToken, badTokens.contains(t) {
                companionDevices[i].liveActivityStartToken = nil
                changed = true
            }
        }
        if changed { saveCompanionDevices() }
    }

    // MARK: - Private Helpers

    private func startOrRestartCompanionServer(token: String) async throws {
        await companionServer?.stop()
        let bridge = CompanionBridge(model: self)
        let server = CompanionServer(token: token, delegate: bridge)
        let bound = try await server.start(
            port: companionSettings.port,
            allowLocalNetwork: companionSettings.allowLocalNetwork,
            hostName: TailscaleHelper.currentHostName()
        )
        companionServer = server
        companionPort = bound
        companionRunning = true
        companionError = nil
        await server.broadcast(snapshot: makeCompanionSnapshot())
    }

    private func saveCompanionSettings() {
        guard !demo, !readOnly else { return }
        try? CompanionSettingsStore.save(companionSettings, to: Self.companionSettingsURL)
    }

    func saveCompanionDevices() {
        guard !demo, !readOnly else { return }
        try? DeviceStore.save(companionDevices, to: Self.companionDevicesURL)
    }

    private func saveSubscriptions() {
        guard !demo, !readOnly else { return }
        try? SubscriptionStore.save(subscriptions, to: Self.subscriptionsURL)
    }
}

private final class CompanionBridge: CompanionServerDelegate, @unchecked Sendable {
    weak let model: AppModel?

    init(model: AppModel) {
        self.model = model
    }

    func snapshot() async -> CompanionSnapshot {
        await MainActor.run {
            guard let model else { return DemoSnapshot.make().snapshot }
            return model.makeCompanionSnapshot()
        }
    }

    func history(since: Date?) async -> HistoryDeltaResponse {
        await MainActor.run {
            guard let model else { return HistoryDeltaResponse(samples: [:]) }
            return HistoryDeltaResponse(samples: model.history.delta(since: since), serverTime: Date())
        }
    }

    func forceRefresh() async -> CompanionSnapshot {
        guard let model else { return DemoSnapshot.make().snapshot }
        await model.refresh(force: true)
        return await MainActor.run { model.makeCompanionSnapshot() }
    }

    func switchClaudeAccount(_ accountID: String) async -> ActionResponse {
        guard let model else { return ActionResponse(ok: false, message: "Runout Bar is shutting down") }
        return await model.performRoute(to: accountID)
    }

    func updateExtraUsage(_ request: ExtraUsageRequest) async -> ActionResponse {
        guard let model else { return ActionResponse(ok: false, message: "Runout Bar is shutting down") }
        let ok = await model.updateExtraUsage(account: request.account, allow: request.allow, maxSpend: request.maxSpend)
        return await MainActor.run {
            let err = model.extraUsageError[request.account]
            let msg = ok
                ? (request.allow ? "Extra usage enabled" : "Extra usage disabled")
                : (err ?? "Could not update extra usage")
            return ActionResponse(ok: ok, message: msg, snapshot: model.makeCompanionSnapshot())
        }
    }

    func restartProxy() async -> ActionResponse {
        guard let model else { return ActionResponse(ok: false, message: "Runout Bar is shutting down") }
        return await model.performRestartProxy()
    }

    func cachedClaudeResets(_ accountID: String) async -> ClaudeResetStatus? {
        await MainActor.run { model?.claudeResets[accountID] }
    }

    func readClaudeResets(_ accountID: String) async -> Result<ClaudeResetStatus, CompanionFailure> {
        guard let model else { return .failure(CompanionFailure("Runout Bar is shutting down")) }
        return await model.fetchClaudeResetsRemote(accountID)
    }

    func spendReset(_ request: SpendResetRequest) async -> ActionResponse {
        guard let model else { return ActionResponse(ok: false, message: "Runout Bar is shutting down") }
        guard let account = await model.account(request.account) else {
            return ActionResponse(ok: false, message: "Account is no longer available. Refresh and try again.")
        }
        if account.isDirectCodex {
            return await model.performCodexReset(creditID: request.grantID, idempotencyKey: request.idempotencyKey)
        }
        if account.ambiguousRoute {
            return ActionResponse(ok: false, message: "TeamClaude needs a unique account name to spend this reset.")
        }
        guard account.canManageProxyResets, let grantID = request.grantID, !grantID.isEmpty else {
            return ActionResponse(ok: false, message: "Missing reset grant ID")
        }
        return await model.performClaudeReset(account: request.account, grantID: grantID)
    }

    func upsertSubscription(_ record: SubscriptionRecord) async -> CompanionSnapshot {
        await MainActor.run {
            guard let model else { return DemoSnapshot.make().snapshot }
            model.upsertSubscription(record)
            return model.makeCompanionSnapshot()
        }
    }

    func deleteSubscription(accountID: String) async -> CompanionSnapshot {
        await MainActor.run {
            guard let model else { return DemoSnapshot.make().snapshot }
            model.deleteSubscription(accountID: accountID)
            return model.makeCompanionSnapshot()
        }
    }

    func upsertDevice(_ registration: DeviceRegistration) async -> DeviceRegistration {
        await MainActor.run {
            guard let model else { return registration }
            var saved = registration
            saved.updatedAt = Date()
            model.companionDevices = DeviceStore.upsert(saved, into: model.companionDevices)
            model.saveCompanionDevices()
            return saved
        }
    }

    func deleteDevice(id: String) async {
        await MainActor.run {
            model?.removeCompanionDevice(id)
        }
    }

    func sendTestPush(deviceID: String) async -> ActionResponse {
        guard let model else { return ActionResponse(ok: false, message: "Runout Bar is shutting down") }
        return await model.sendTestPushToDevice(deviceID)
    }
}
