#if canImport(ActivityKit)
import ActivityKit
#endif
import BackgroundTasks
import Foundation
import LocalAuthentication
import Observation
import RunoutDomain
import SwiftUI
import UIKit
import UserNotifications
import WidgetKit

public enum RootTab: Int, CaseIterable, Hashable {
    case usage = 0
    case activity = 1
    case sources = 2
    case alerts = 3
}

public enum ConnectionStatus: Equatable {
    case demo
    case connectedTailscale
    case connectedLocal
    case connecting
    case reconnecting
    case offline

    public var label: String {
        switch self {
        case .demo: return "Demo"
        case .connectedTailscale: return "Tailscale"
        case .connectedLocal: return "Local Wi-Fi"
        case .connecting: return "Connecting"
        case .reconnecting: return "Reconnecting"
        case .offline: return "Offline"
        }
    }
}

@MainActor @Observable
public final class CompanionStore {
    public var snapshot: CompanionSnapshot
    public var history: History
    public var endpointConfig: CompanionEndpointConfig
    public var alertPreferences: AlertPreferences

    public var connectionStatus: ConnectionStatus
    public var activeTransportLabel: String?
    public var lastSyncDate: Date?
    public var isRefreshing = false
    public var lastError: String?
    public var actionBanner: ActionBanner?

    public var showingPairingSheet = false
    public var numberModeRemaining = true
    public var selectedTab: RootTab = .usage
    public var deepLinkAccountID: String?

    public var apnsToken: String?
    public var apnsEnvironment: APNsEnvironment
    public var liveActivityStartToken: String?
    public var liveActivityUpdateToken: String?
    public var notificationAuthStatus: UNAuthorizationStatus = .notDetermined
    public var scheduledLocalRemindersCount = 0

    public var claudeResetsLoading: Set<String> = []
    public var claudeResetsErrors: [String: String] = [:]
    public var actionInFlight = false

    public struct ActionBanner: Equatable, Identifiable {
        public let id = UUID()
        public var message: String
        public var isError: Bool
    }

    private var client: CompanionAPIClient?
    private var sseTask: Task<Void, Never>?
    private var tokenObserverTask: Task<Void, Never>?
    private var bannerClearTask: Task<Void, Never>?
    private var resetIdempotencyKeys: [String: String] = [:]
    private var currentETag: String?

    public static let bgRefreshTaskID = "com.robinvivant.runout-bar.refresh"

    public init() {
        let loadedEndpoint = AppGroupStore.loadEndpointConfig() ?? CompanionEndpointConfig()
        let loadedPrefs = AppGroupStore.loadAlertPreferences()
        let loadedHistory = AppGroupStore.loadHistory()
        let demo = DemoSnapshot.make()

        self.endpointConfig = loadedEndpoint
        self.alertPreferences = loadedPrefs
        self.apnsEnvironment = Self.detectAPNsEnvironment()
        self.lastSyncDate = AppGroupStore.loadLastSyncDate()
        self.activeTransportLabel = AppGroupStore.loadLastEndpointUsed()
        self.currentETag = AppGroupStore.loadETag()

        if loadedEndpoint.isDemoMode {
            self.snapshot = demo.snapshot
            self.history = demo.history
            self.connectionStatus = .demo
        } else if let cached = AppGroupStore.loadSnapshot() {
            self.snapshot = cached
            self.history = loadedHistory
            self.connectionStatus = loadedEndpoint.hasRemoteURL ? .connecting : .offline
        } else {
            self.snapshot = demo.snapshot
            self.history = demo.history
            self.connectionStatus = loadedEndpoint.hasRemoteURL ? .connecting : .offline
            if !loadedEndpoint.hasRemoteURL {
                self.showingPairingSheet = true
            }
        }

        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        if env["RUNOUT_DEMO"] == "1" {
            self.endpointConfig.isDemoMode = true
            self.endpointConfig.hostName = "Studio Mac"
            self.snapshot = demo.snapshot
            self.history = demo.history
            self.connectionStatus = .demo
            self.lastSyncDate = Date().addingTimeInterval(-12)
            self.showingPairingSheet = false
            switch env["RUNOUT_TAB"] {
            case "activity": self.selectedTab = .activity
            case "sources": self.selectedTab = .sources
            case "alerts": self.selectedTab = .alerts
            default: self.selectedTab = .usage
            }
            if let account = env["RUNOUT_ACCOUNT"], !account.isEmpty {
                self.deepLinkAccountID = account
            }
        }
        #endif
    }

    // MARK: - Derived Helpers

    public var lanes: [CapacityLane] {
        CapacityLane.build(accounts: snapshot.accounts, proxyThreshold: snapshot.proxy.threshold) {
            snapshot.identity(for: $0.id).label
        }
    }

    public var globalRunOut: GlobalRunOut {
        GlobalRunOut.make(lanes: lanes, history: history, now: Date(), week: snapshot.workWeek)
    }

    public var poolSummary: PoolSummary {
        PoolSummary.make(accounts: snapshot.accounts, history: history, now: Date(), threshold: snapshot.proxy.threshold)
    }

    public var providerSections: [(provider: Provider, accounts: [AccountSnapshot])] {
        var order: [Provider] = []
        var grouped: [Provider: [AccountSnapshot]] = [:]
        for acct in snapshot.accounts {
            if grouped[acct.provider] == nil { order.append(acct.provider) }
            grouped[acct.provider, default: []].append(acct)
        }
        return order.compactMap { p in grouped[p].map { (provider: p, accounts: $0) } }
    }

    public var urgentSignIns: [SignIn] {
        snapshot.signIns
            .filter { $0.stage(at: Date()) > .ok }
            .sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
    }

    public var isDemoMode: Bool { endpointConfig.isDemoMode }

    // MARK: - Lifecycle

    public func bootstrap() async {
        rebuildClientIfConfigured()
        await refreshNotificationStatus()
        startObservingLiveActivities()

        if !endpointConfig.isDemoMode && client != nil {
            await refreshNow(forceMacRefresh: false)
            startSSE()
        } else {
            persistWidgetCache()
        }
    }

    public func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            Task {
                await refreshNotificationStatus()
                if let cachedWidget = AppGroupStore.loadWidgetSnapshot() {
                    let _ = cachedWidget // Ensures defaults stays warm across wakeups.
                }
                if !endpointConfig.isDemoMode && client != nil {
                    await refreshNow(forceMacRefresh: false)
                    if sseTask == nil || sseTask?.isCancelled == true {
                        startSSE()
                    }
                }
            }
        case .background:
            scheduleBackgroundRefresh()
        default:
            break
        }
    }

    public func handleDeepLink(_ url: URL) {
        if let payload = PairingPayload(url: url) {
            Task { await pair(with: payload) }
            return
        }
        guard url.scheme?.lowercased() == "runoutbar" else { return }
        switch url.host?.lowercased() {
        case "account":
            let accountID = url.pathComponents.dropFirst().joined(separator: "/")
            if !accountID.isEmpty {
                selectedTab = .usage
                deepLinkAccountID = accountID
            }
        case "activity":
            selectedTab = .activity
        case "sources":
            selectedTab = .sources
        case "alerts":
            selectedTab = .alerts
        default:
            selectedTab = .usage
        }
    }

    // MARK: - Pairing & Endpoint Management

    public func pair(with payload: PairingPayload) async {
        SharedKeychain.saveToken(payload.token)
        var nextConfig = endpointConfig
        nextConfig.tailscaleURL = payload.tailscaleURL
        nextConfig.localURL = payload.localURL
        nextConfig.hostName = payload.hostName
        nextConfig.isDemoMode = false
        endpointConfig = nextConfig
        AppGroupStore.saveEndpointConfig(nextConfig)

        currentETag = nil
        AppGroupStore.saveETag(nil)
        showingPairingSheet = false
        lastError = nil

        rebuildClientIfConfigured()
        await refreshNow(forceMacRefresh: false)
        startSSE()
        await registerDeviceWithMac()
        showBanner("Paired with \(payload.hostName)")
    }

    public func enableDemoMode() {
        stopSSE()
        var nextConfig = endpointConfig
        nextConfig.isDemoMode = true
        endpointConfig = nextConfig
        AppGroupStore.saveEndpointConfig(nextConfig)

        let demo = DemoSnapshot.make()
        snapshot = demo.snapshot
        history = demo.history
        connectionStatus = .demo
        activeTransportLabel = nil
        lastError = nil
        showingPairingSheet = false

        persistWidgetCache()
        Task { await syncLocalExpiries() }
    }

    public func unpair() async {
        if let client {
            try? await client.deleteDevice(id: endpointConfig.deviceID)
        }
        stopSSE()
        client = nil
        SharedKeychain.clearToken()
        AppGroupStore.clearEndpointConfig()
        AppGroupStore.clearSnapshot()

        endpointConfig = CompanionEndpointConfig()
        currentETag = nil
        activeTransportLabel = nil
        connectionStatus = .offline
        lastSyncDate = nil
        lastError = nil

        let demo = DemoSnapshot.make()
        snapshot = demo.snapshot
        history = demo.history
        WidgetCenter.shared.reloadAllTimelines()
        showingPairingSheet = true
    }

    public func setTransportMode(_ mode: TransportMode) async {
        endpointConfig.preferredMode = mode
        AppGroupStore.saveEndpointConfig(endpointConfig)
        rebuildClientIfConfigured()
        if !endpointConfig.isDemoMode {
            currentETag = nil
            await refreshNow(forceMacRefresh: false)
            startSSE()
        }
    }

    public func updateLocalURL(_ localURL: String?) async {
        endpointConfig.localURL = localURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        AppGroupStore.saveEndpointConfig(endpointConfig)
        rebuildClientIfConfigured()
        if !endpointConfig.isDemoMode {
            await refreshNow(forceMacRefresh: false)
            startSSE()
        }
    }

    // MARK: - Sync & SSE

    public func refreshNow(forceMacRefresh: Bool = false) async {
        guard !endpointConfig.isDemoMode else {
            let demo = DemoSnapshot.make()
            snapshot = demo.snapshot
            history = demo.history
            connectionStatus = .demo
            persistWidgetCache()
            return
        }
        guard let client else {
            connectionStatus = .offline
            return
        }
        if isRefreshing { return }
        isRefreshing = true
        defer { isRefreshing = false }

        do {
            if forceMacRefresh {
                let (newSnap, label) = try await client.forceRefresh()
                applySnapshot(newSnap, transport: label, etag: nil)
            } else {
                let result = try await client.fetchSnapshot(etag: currentETag)
                if !result.notModified, let newSnap = result.snapshot {
                    applySnapshot(newSnap, transport: result.transport, etag: result.etag)
                } else {
                    connectionStatus = result.transport == "Tailscale" ? .connectedTailscale : .connectedLocal
                    activeTransportLabel = result.transport
                    lastSyncDate = Date()
                    AppGroupStore.saveLastSyncDate(Date())
                    AppGroupStore.saveLastEndpointUsed(result.transport)
                }
            }

            let since = history.latestSampleTime ?? Date().addingTimeInterval(-7 * 86_400)
            if let delta = try? await client.fetchHistory(since: since), !delta.samples.isEmpty {
                history.merge(History(accounts: delta.samples))
                AppGroupStore.saveHistory(history)
                persistWidgetCache()
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
            connectionStatus = .offline
        }
    }

    public func startSSE() {
        stopSSE()
        guard !endpointConfig.isDemoMode, let client else { return }

        sseTask = Task { [weak self] in
            var attempt = 0
            while !Task.isCancelled {
                do {
                    for try await (snap, label) in client.eventsStream() {
                        if Task.isCancelled { break }
                        attempt = 0
                        await MainActor.run {
                            self?.applySnapshot(snap, transport: label, etag: nil)
                            self?.lastError = nil
                        }
                    }
                    // Clean EOF: treat as brief disconnect and retry.
                    attempt += 1
                } catch {
                    attempt += 1
                    await MainActor.run {
                        self?.lastError = error.localizedDescription
                        self?.connectionStatus = .reconnecting
                    }
                }
                let delay = min(30.0, pow(2.0, Double(min(attempt, 4))))
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    public func stopSSE() {
        sseTask?.cancel()
        sseTask = nil
    }

    // MARK: - Remote Actions

    public func switchAccount(_ accountID: String) async {
        guard !endpointConfig.isDemoMode, let client else {
            showBanner("Disabled in demo mode", isError: true)
            return
        }
        actionInFlight = true
        defer { actionInFlight = false }
        do {
            let resp = try await client.switchAccount(accountID)
            if let updated = resp.snapshot {
                applySnapshot(updated, transport: activeTransportLabel ?? "Mac", etag: nil)
            } else {
                await refreshNow(forceMacRefresh: false)
            }
            showBanner(resp.message, isError: !resp.ok)
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    public func updateExtraUsage(accountID: String, allow: Bool, maxSpend: Double?) async {
        guard !endpointConfig.isDemoMode, let client else {
            showBanner("Disabled in demo mode", isError: true)
            return
        }
        actionInFlight = true
        defer { actionInFlight = false }
        do {
            let resp = try await client.updateExtraUsage(
                ExtraUsageRequest(account: accountID, allow: allow, maxSpend: maxSpend)
            )
            if let updated = resp.snapshot {
                applySnapshot(updated, transport: activeTransportLabel ?? "Mac", etag: nil)
            } else {
                await refreshNow(forceMacRefresh: false)
            }
            showBanner(resp.message, isError: !resp.ok)
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    public func restartProxy() async {
        guard !endpointConfig.isDemoMode, let client else {
            showBanner("Disabled in demo mode", isError: true)
            return
        }
        actionInFlight = true
        defer { actionInFlight = false }
        do {
            let resp = try await client.restartProxy()
            if let updated = resp.snapshot {
                applySnapshot(updated, transport: activeTransportLabel ?? "Mac", etag: nil)
            } else {
                await refreshNow(forceMacRefresh: true)
            }
            showBanner(resp.message, isError: !resp.ok)
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    public func readClaudeResets(_ accountID: String) async {
        guard !endpointConfig.isDemoMode, let client else { return }
        claudeResetsLoading.insert(accountID)
        claudeResetsErrors[accountID] = nil
        defer { claudeResetsLoading.remove(accountID) }
        do {
            let status = try await client.readClaudeResets(accountID)
            snapshot.claudeResets[accountID] = status
            AppGroupStore.saveSnapshot(snapshot)
            persistWidgetCache()
        } catch {
            claudeResetsErrors[accountID] = error.localizedDescription
        }
    }

    public func spendReset(accountID: String, grantID: String?) async {
        guard !endpointConfig.isDemoMode, let client else {
            showBanner("Disabled in demo mode", isError: true)
            return
        }

        let authed = await authenticateBiometrics(reason: "Confirm spending one banked quota reset.")
        guard authed else {
            showBanner("Authentication cancelled. Nothing was spent.", isError: true)
            return
        }

        let key = resetIdempotencyKeys[accountID] ?? UUID().uuidString
        resetIdempotencyKeys[accountID] = key

        actionInFlight = true
        defer { actionInFlight = false }
        do {
            let resp = try await client.spendReset(
                SpendResetRequest(account: accountID, grantID: grantID, idempotencyKey: key)
            )
            if resp.outcome != "uncertain" {
                resetIdempotencyKeys.removeValue(forKey: accountID)
            }
            if let updated = resp.snapshot {
                applySnapshot(updated, transport: activeTransportLabel ?? "Mac", etag: nil)
            } else {
                await refreshNow(forceMacRefresh: true)
            }
            showBanner(resp.message, isError: !resp.ok)
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    public func upsertSubscription(_ record: SubscriptionRecord) async {
        if endpointConfig.isDemoMode {
            snapshot.subscriptions[record.id] = record
            await syncLocalExpiries()
            showBanner("Saved locally (demo mode)")
            return
        }
        guard let client else { return }
        do {
            let updated = try await client.upsertSubscription(record)
            applySnapshot(updated, transport: activeTransportLabel ?? "Mac", etag: nil)
            showBanner("Saved subscription dates")
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    public func deleteSubscription(accountID: String) async {
        if endpointConfig.isDemoMode {
            snapshot.subscriptions.removeValue(forKey: accountID)
            await syncLocalExpiries()
            return
        }
        guard let client else { return }
        do {
            let updated = try await client.deleteSubscription(accountID: accountID)
            applySnapshot(updated, transport: activeTransportLabel ?? "Mac", etag: nil)
            showBanner("Removed subscription dates")
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    public func sendTestPush() async {
        guard !endpointConfig.isDemoMode, let client else {
            showBanner("Pair with a Mac first", isError: true)
            return
        }
        await registerDeviceWithMac()
        do {
            let resp = try await client.sendTestPush(deviceID: endpointConfig.deviceID)
            showBanner(resp.message, isError: !resp.ok)
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    // MARK: - Notifications & Live Activities

    public func requestNotificationPermissions() async {
        let center = UNUserNotificationCenter.current()
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            await refreshNotificationStatus()
            if granted {
                UIApplication.shared.registerForRemoteNotifications()
                await syncLocalExpiries()
                showBanner("Notifications enabled")
            } else {
                showBanner("Notifications denied in iOS Settings", isError: true)
            }
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    public func handleAPNsRegistration(deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        apnsToken = hex
        apnsEnvironment = Self.detectAPNsEnvironment()
        Task { await registerDeviceWithMac() }
    }

    public func handleAPNsRegistrationError(_ error: Error) {
        lastError = "APNs registration failed: \(error.localizedDescription)"
    }

    public func updateAlertPreferences(_ prefs: AlertPreferences) async {
        alertPreferences = prefs
        AppGroupStore.saveAlertPreferences(prefs)
        await syncLocalExpiries()
        await syncLocalLiveActivity()
        await registerDeviceWithMac()
    }

    public func registerDeviceWithMac() async {
        guard !endpointConfig.isDemoMode, let client else { return }
        let reg = DeviceRegistration(
            id: endpointConfig.deviceID,
            name: UIDevice.current.name,
            apnsToken: apnsToken,
            apnsEnvironment: apnsEnvironment,
            liveActivityStartToken: liveActivityStartToken,
            liveActivityUpdateToken: liveActivityUpdateToken,
            alertPreferences: alertPreferences,
            updatedAt: Date()
        )
        _ = try? await client.upsertDevice(reg)
    }

    // MARK: - Internal Helpers

    private func rebuildClientIfConfigured() {
        guard !endpointConfig.isDemoMode,
              endpointConfig.hasRemoteURL,
              let token = SharedKeychain.loadToken(),
              !token.isEmpty else {
            client = nil
            return
        }
        client = CompanionAPIClient(config: endpointConfig, token: token)
    }

    private func applySnapshot(_ newSnap: CompanionSnapshot, transport: String, etag: String?) {
        snapshot = newSnap
        activeTransportLabel = transport
        connectionStatus = transport == "Tailscale" ? .connectedTailscale : .connectedLocal
        let now = Date()
        lastSyncDate = now
        if !endpointConfig.isDemoMode,
           let remoteTS = newSnap.tailscaleURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           !remoteTS.isEmpty,
           remoteTS != endpointConfig.tailscaleURL {
            endpointConfig.tailscaleURL = remoteTS
            AppGroupStore.saveEndpointConfig(endpointConfig)
            let updatedConfig = endpointConfig
            let token = SharedKeychain.loadToken() ?? ""
            Task { await client?.updateCredentials(config: updatedConfig, token: token) }
        }
        if let etag {
            currentETag = etag
            AppGroupStore.saveETag(etag)
        }
        history.record(newSnap.accounts, now: newSnap.generatedAt)
        AppGroupStore.saveSnapshot(newSnap)
        AppGroupStore.saveHistory(history)
        AppGroupStore.saveLastSyncDate(now)
        AppGroupStore.saveLastEndpointUsed(transport)
        persistWidgetCache()

        Task {
            await syncLocalExpiries()
            await syncLocalLiveActivity()
        }
    }

    private func persistWidgetCache() {
        let widgetSnap = WidgetSnapshot.from(snapshot, history: history, now: Date())
        AppGroupStore.saveWidgetSnapshot(widgetSnap)
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func refreshNotificationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationAuthStatus = settings.authorizationStatus
        if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
            UIApplication.shared.registerForRemoteNotifications()
        }
    }

    private func syncLocalExpiries() async {
        scheduledLocalRemindersCount = await LocalExpiryScheduler.syncSchedules(
            snapshot: snapshot,
            preferences: alertPreferences
        )
    }

    private func startObservingLiveActivities() {
        #if canImport(ActivityKit)
        tokenObserverTask?.cancel()
        tokenObserverTask = Task.detached { [weak self] in
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    for await startToken in Activity<RunoutActivityAttributes>.pushToStartTokenUpdates {
                        let hex = startToken.map { String(format: "%02x", $0) }.joined()
                        await MainActor.run {
                            self?.liveActivityStartToken = hex
                        }
                        await self?.registerDeviceWithMac()
                    }
                }
                group.addTask {
                    for await activity in Activity<RunoutActivityAttributes>.activityUpdates {
                        for await pushToken in activity.pushTokenUpdates {
                            let hex = pushToken.map { String(format: "%02x", $0) }.joined()
                            await MainActor.run {
                                self?.liveActivityUpdateToken = hex
                            }
                            await self?.registerDeviceWithMac()
                        }
                    }
                }
            }
        }
        #endif
    }

    private func syncLocalLiveActivity() async {
        #if canImport(ActivityKit)
        let desired = LiveActivityContent.derive(
            from: snapshot,
            history: history,
            preferences: alertPreferences,
            now: Date()
        )
        let hostName = snapshot.hostName
        let ended = await Self.applyLocalLiveActivity(desired: desired, hostName: hostName)
        if ended {
            liveActivityUpdateToken = nil
        }
        #endif
    }

    #if canImport(ActivityKit)
    private nonisolated static func applyLocalLiveActivity(
        desired: LiveActivityContent?,
        hostName: String
    ) async -> Bool {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return false }
        if let desired {
            let content = ActivityContent(state: desired, staleDate: Date().addingTimeInterval(30 * 60))
            if let existing = Activity<RunoutActivityAttributes>.activities.first {
                await existing.update(content)
            } else {
                _ = try? Activity.request(
                    attributes: RunoutActivityAttributes(hostName: hostName),
                    content: content,
                    pushType: .token
                )
            }
            return false
        } else if let existing = Activity<RunoutActivityAttributes>.activities.first {
            await existing.end(nil, dismissalPolicy: .immediate)
            return true
        }
        return false
    }
    #endif

    private func authenticateBiometrics(reason: String) async -> Bool {
        let context = LAContext()
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
            return true
        }
        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, _ in
                continuation.resume(returning: success)
            }
        }
    }

    private func scheduleBackgroundRefresh() {
        let req = BGAppRefreshTaskRequest(identifier: Self.bgRefreshTaskID)
        req.earliestBeginDate = Date().addingTimeInterval(15 * 60)
        try? BGTaskScheduler.shared.submit(req)
    }

    private func showBanner(_ message: String, isError: Bool = false) {
        actionBanner = ActionBanner(message: message, isError: isError)
        bannerClearTask?.cancel()
        bannerClearTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled {
                actionBanner = nil
            }
        }
    }

    private static func detectAPNsEnvironment() -> APNsEnvironment {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let raw = String(data: data, encoding: .isoLatin1) else {
            return .sandbox
        }
        if raw.range(of: #"<key>aps-environment</key>\s*<string>production</string>"#, options: .regularExpression) != nil {
            return .production
        }
        return .sandbox
    }
}
