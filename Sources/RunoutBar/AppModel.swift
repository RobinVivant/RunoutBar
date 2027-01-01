import AppKit
import Foundation
import os
import Observation
import RunoutCore

enum MenuBarStyle: String, CaseIterable, Identifiable {
    case bars, barsAndPercent, letters
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bars: return "Level bars"
        case .barsAndPercent: return "Level bars and percent"
        case .letters: return "Letters and numbers"
        }
    }
}

enum NumberMode: String, CaseIterable, Identifiable {
    case used, left
    var id: String { rawValue }
    var title: String { self == .used ? "Used" : "Remaining" }
}

enum MenuBarGrouping: String, CaseIterable, Identifiable {
    case accounts, lanes
    var id: String { rawValue }
    var title: String {
        switch self {
        case .accounts: return "Per account (grouped)"
        case .lanes: return "Per lane (compact)"
        }
    }
}

enum MenuBarRunOutMode: String, CaseIterable, Identifiable {
    case earliest, claudeOnly, off
    var id: String { rawValue }
    var title: String {
        switch self {
        case .earliest: return "Earliest active lane"
        case .claudeOnly: return "Claude pool only"
        case .off: return "Off"
        }
    }
}

enum Tab: String, CaseIterable, Identifiable {
    case usage = "Usage", activity = "Activity", sources = "Sources"
    var id: String { rawValue }
}

struct ProviderSection: Identifiable {
    var id: Provider { provider }
    var provider: Provider
    var accounts: [AccountSnapshot]
    var pooled: Bool { accounts.first?.usesTeamClaude == true }
    var title: String {
        switch provider {
        case .claude: return "ANTHROPIC · TEAMCLAUDE POOL"
        case .codex: return pooled ? "CODEX · TEAMCLAUDE POOL" : "OPENAI · CODEX"
        case .google: return "GOOGLE AI · ANTIGRAVITY"
        }
    }
}

enum UpdatePhase: Equatable {
    case idle, checking, installing, restarting
    case failed(String)
    case done(String)

    var busy: Bool { self == .checking || self == .installing || self == .restarting }
}

/// What a reset confirmation is about: the account and, for Claude, the reset it names.
struct ResetTarget: Hashable {
    var account: String
    var grant: String?
}

/// Spending a banked reset from the popover.
enum ResetPhase: Equatable {
    case idle, applying
    /// A reset was spent.
    case done(String)
    /// The source answered and nothing was spent.
    case declined(String)
    /// No answer arrived, so the reset may or may not be spent.
    case uncertain(String)
}

/// Putting TeamClaude on this Mac.
enum SetupPhase: Equatable {
    case idle
    /// The install is running; the text names its current step.
    case installing(String)
    case failed(String)

    var busy: Bool { if case .installing = self { return true } else { return false } }
}

/// Renewing a sign-in from the popover.
enum ReconnectPhase: Equatable {
    case idle
    /// The login command runs and waits for the sign-in in the browser.
    case waiting
    case done(String)
    case failed(String)
}

@MainActor @Observable
final class AppModel {
    private(set) var config: AppConfig
    private(set) var configError: String?
    private(set) var accounts: [AccountSnapshot] = []
    private(set) var proxy = ProxySnapshot.down(nil)
    private(set) var history = History()
    private(set) var lastRefresh: Date?
    private(set) var refreshing = false
    private(set) var now = Date()

    private(set) var installedTeamClaude: String?
    /// The version in the proxy's npm prefix, read on refresh rather than on every view update.
    private(set) var teamClaudeOnDisk: String?
    private(set) var latestTeamClaude: String?
    private(set) var updateCheckedAt: Date?
    private(set) var updateError: String?
    private(set) var updatePhase: UpdatePhase = .idle
    var updateArmed = false

    private(set) var resetPhase: ResetPhase = .idle
    /// The account `resetPhase` is about.
    private(set) var resetSubject: String?
    /// The reset that is one click from being spent.
    var resetArmed: ResetTarget?
    /// Claude resets as Anthropic lists them, read on request. They hold the handles a spend names,
    /// so they stay in memory.
    private(set) var claudeResets: [String: ClaudeResetStatus] = [:]
    private(set) var claudeResetsLoading: Set<String> = []
    private(set) var claudeResetsError: [String: ClaudeResets.Failure] = [:]
    /// The calls to Anthropic that are waiting or on their way, and the rate limits in force.
    private(set) var apiQueue = APIQueue.Snapshot()
    /// The calls to Codex reset endpoints that are waiting or on their way.
    private(set) var codexQueue = APIQueue.Snapshot()

    /// Whether TeamClaude's CLI is on this Mac.
    private(set) var teamClaude: TeamClaudeInstall.Finding = .found("")
    private(set) var setupPhase: SetupPhase = .idle
    /// Why TeamClaude cannot be installed from here yet, such as a missing Node.
    private(set) var setupBlocker: String?
    /// TeamClaude's LaunchAgent is in place, so the proxy starts at login and can be restarted.
    private(set) var proxyServiceInstalled = true
    /// LaunchAgent label of the proxy on disk (`com.karpeleslab.teamrouter` or `com.karpeleslab.teamclaude`).
    private(set) var proxyServiceLabel: String?
    /// npm package name reported by the installed copy (`teamrouter` or `@karpeleslab/teamclaude`).
    private(set) var teamClaudePackage: String = TeamClaudeUpdates.legacyPackage
    /// TeamClaude's account count while the proxy is down (0 when no config file exists yet, nil otherwise).
    private(set) var storedAccounts: Int?
    /// A proxy answers although its CLI was not found, so it runs from somewhere this app does not look.
    private(set) var proxyElsewhere = false
    /// Proxy API key saved in `~/.config/runout-bar/proxy-key`.
    private(set) var savedProxyApiKey: String?
    /// True when the running proxy returned HTTP 401 on control routes (`/resets*`).
    private(set) var proxyAuthRequired = false
    /// Non-nil when saving or clearing `proxy-key` failed.
    private(set) var proxyKeyError: String?
    /// Claude account id whose extra-usage settings are currently being saved and reloaded.
    private(set) var extraUsageSaving: String?
    /// Per-account error message from the last extra-usage update or reload attempt.
    private(set) var extraUsageError: [String: String] = [:]
    /// Account waiting for a proxy API key so `POST /teamclaude/reload` can complete.
    private(set) var extraUsageAuthAccount: String?

    private(set) var reconnectPhase: ReconnectPhase = .idle
    /// The id of the sign-in `reconnectPhase` is about.
    private(set) var reconnectSubject: String?
    private(set) var automaticCodexPooling: Bool
    private(set) var codexRouting: CodexRouting.State = .direct
    private(set) var codexReloadPending = false

    var tab: Tab = .usage
    var selectedAccount: String?
    private(set) var actionMessage: String?

    var menuBarStyle: MenuBarStyle {
        didSet { defaults.set(menuBarStyle.rawValue, forKey: "menuBarStyle"); onChange?() }
    }
    var menuBarGrouping: MenuBarGrouping {
        didSet { defaults.set(menuBarGrouping.rawValue, forKey: "menuBarGrouping"); onChange?() }
    }
    var numberMode: NumberMode {
        didSet { defaults.set(numberMode.rawValue, forKey: "numberMode"); onChange?() }
    }
    var notificationsOn: Bool {
        didSet { defaults.set(notificationsOn, forKey: "notifications") }
    }
    /// What work-week run-out projection appears beside the menu bar glyph.
    var menuBarRunOutMode: MenuBarRunOutMode {
        didSet {
            defaults.set(menuBarRunOutMode.rawValue, forKey: "menuBarRunOutMode")
            defaults.set(menuBarRunOutMode != .off, forKey: "showRunOut")
            onChange?()
        }
    }

    /// Live and recent Antigravity sessions shared across Google AI quota groups.
    private(set) var googleSessionActivity: GoogleAI.SessionActivity?

    // Companion server, Tailscale, APNs & manual subscriptions
    var companionSettings = CompanionSettings()
    var companionToken: String?
    var apnsConfig: APNsConfig?
    var companionDevices: [DeviceRegistration] = []
    var subscriptions: [String: SubscriptionRecord] = [:]
    var tailscaleStatus = TailscaleStatus()
    var companionPort: UInt16?
    var companionRunning = false
    var companionError: String?
    var localLANIP: String?
    var tailscaleConfiguring = false
    var tailscaleServeSetupURL: String?
    @ObservationIgnored var tailscaleAutoAttempted = false
    @ObservationIgnored var companionServer: CompanionServer?
    @ObservationIgnored let apnsCoordinator = APNsCoordinator()

    /// Called whenever the menu bar item should redraw.
    @ObservationIgnored var onChange: (() -> Void)?

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private let notifier = Notifier()
    @ObservationIgnored private var alertState: AlertState?
    @ObservationIgnored private var codexFetchedAt: Date?
    @ObservationIgnored private var googleFetchedAt: Date?
    @ObservationIgnored private var nextUpdateCheck = Date.distantPast
    /// True while this app restarts the proxy, so the outage it causes does not notify.
    @ObservationIgnored private var proxyRestarting = false
    /// The redeem request still waiting for a verdict: a retry repeats it under the same key.
    @ObservationIgnored private var resetAttempt: (credit: String?, key: String)?
    /// The login command in flight, so it can be stopped.
    @ObservationIgnored private var reconnectHandle: ProcessHandle?
    /// The folders of the Node that runs TeamClaude, which go first on its PATH.
    @ObservationIgnored private var nodeFolders: [String] = []
    /// Every call this app makes to Anthropic goes through this one queue.
    @ObservationIgnored private let anthropicQueue = APIQueue()
    /// Pooled Codex reset reads/spends use a separate queue so Anthropic holds never block Codex.
    @ObservationIgnored private let codexResetQueue = APIQueue()
    /// The running call per queue lane, so it can be cancelled.
    @ObservationIgnored private var claudeCalls: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var lastHistorySave = Date.distantPast
    /// Snapshot rendering reads live data but must not write state or notify.
    @ObservationIgnored private(set) var readOnly = false

    static let supportDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("RunoutBar")
    static let historyURL = supportDir.appendingPathComponent("history.json")
    static let alertsURL = supportDir.appendingPathComponent("alerts.json")
    static let companionSettingsURL = supportDir.appendingPathComponent("companion-settings.json")
    static let companionDevicesURL = supportDir.appendingPathComponent("companion-devices.json")
    static let subscriptionsURL = supportDir.appendingPathComponent("subscriptions.json")

    /// `--demo`: made-up accounts and usage instead of TeamClaude, Codex and Google AI. Nothing is read
    /// from or written to the real setup, and actions change nothing.
    let demo: Bool

    init(demo: Bool = CommandLine.arguments.contains("--demo")) {
        self.demo = demo
        automaticCodexPooling = demo || (UserDefaults.standard.object(forKey: "automaticCodexPooling") as? Bool ?? true)
        let (config, error) = demo ? (DemoData.config, nil) : AppConfig.load()
        self.config = config
        self.configError = error
        self.savedProxyApiKey = demo ? nil : ProxyKeyStore.load()
        menuBarStyle = MenuBarStyle(rawValue: UserDefaults.standard.string(forKey: "menuBarStyle") ?? "") ?? .bars
        menuBarGrouping = MenuBarGrouping(rawValue: UserDefaults.standard.string(forKey: "menuBarGrouping") ?? "")
            ?? .accounts
        numberMode = NumberMode(rawValue: UserDefaults.standard.string(forKey: "numberMode") ?? "") ?? .used
        notificationsOn = UserDefaults.standard.object(forKey: "notifications") as? Bool ?? true
        if let rawRunOut = UserDefaults.standard.string(forKey: "menuBarRunOutMode"),
           let parsedRunOut = MenuBarRunOutMode(rawValue: rawRunOut) {
            menuBarRunOutMode = parsedRunOut
        } else if UserDefaults.standard.object(forKey: "showRunOut") as? Bool == false {
            menuBarRunOutMode = .off
        } else {
            menuBarRunOutMode = .earliest
        }
        if demo {
            readOnly = true
            history = DemoData.history(now: now)
        } else {
            readTeamClaude()
            readInstalledVersion()
            installedTeamClaude = teamClaudeOnDisk
        }
        Task { [weak self, updates = anthropicQueue.updates] in
            for await snapshot in updates { self?.apiQueue = snapshot }
        }
        Task { [weak self, updates = codexResetQueue.updates] in
            for await snapshot in updates { self?.codexQueue = snapshot }
        }
    }

    /// Reads and spends have their own limit at Anthropic, per account.
    enum ClaudeCall: String { case read, spend }

    static func lane(_ account: String, _ call: ClaudeCall) -> String { "\(call.rawValue) \(account)" }

    // MARK: - Lifecycle

    func start() {
        loadPersisted()
        if !demo {
            Task { [weak self] in
                await self?.startCompanionIfEnabled()
            }
        }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.checkTeamClaude()
                await self?.refresh()
                await self?.readPool()
                await self?.checkForUpdates(force: false)
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    func startForSnapshot() {
        readOnly = true
        loadPersisted()
    }

    func popoverWillShow() {
        now = Date()
        updateArmed = false
        clearResetPrompt()
        if lastRefresh.map({ Date().timeIntervalSince($0) > 20 }) ?? true {
            Task { await refresh() }
        }
    }

    /// In demo mode an action only says so.
    func refusedInDemo() -> Bool {
        if demo { flash("Demo data: nothing was changed") }
        return demo
    }

    private func loadPersisted() {
        guard !demo else { return }
        if let saved = History.load(from: Self.historyURL) {
            history = saved
        }
        if let data = try? Data(contentsOf: Self.alertsURL) {
            alertState = try? JSONDecoder().decode(AlertState.self, from: data)
        }
        companionSettings = CompanionSettingsStore.load(from: Self.companionSettingsURL)
        companionToken = CompanionTokenStore.load()
        apnsConfig = APNsConfigStore.load()
        companionDevices = DeviceStore.load(from: Self.companionDevicesURL)
        subscriptions = SubscriptionStore.load(from: Self.subscriptionsURL)
        localLANIP = TailscaleHelper.localLANAddress()
    }

    func reloadConfig() {
        if refusedInDemo() { return }
        let (config, error) = AppConfig.load()
        self.config = config
        configError = error
        savedProxyApiKey = ProxyKeyStore.load()
        proxyKeyError = nil
        proxyAuthRequired = false
        if config.codexDisabled || Codex.locate(configured: config.codex) == nil {
            accounts.removeAll { $0.isDirectCodex || (config.codexDisabled && $0.isPooledCodex) }
        }
        if GoogleAI.locate(configured: config.agy) == nil {
            accounts.removeAll { $0.provider == .google }
        }
        accounts = config.ordered(accounts)
        codexFetchedAt = nil
        googleFetchedAt = nil
        readInstalledVersion()
        readTeamClaude()
        onChange?()
        Task {
            while refreshing { try? await Task.sleep(for: .milliseconds(100)) }
            await refresh(force: true)
        }
    }

    // MARK: - Refresh

    func refresh(force: Bool = false) async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        if demo {
            let stamp = Date()
            accounts = DemoData.accounts(now: stamp)
            proxy = DemoData.proxy(now: stamp)
            codexRouting = accounts.contains(where: \.isPooledCodex) ? .pooled : .direct
            googleSessionActivity = GoogleAI.SessionActivity(active: 2, known: 5,
                                                             lastUsed: stamp.addingTimeInterval(-45))
            installedTeamClaude = proxy.version
            now = stamp
            lastRefresh = stamp
            onChange?()
            return
        }
        let config = self.config
        let env = toolEnvironment
        let wantGoogle = force || googleFetchedAt.map { Date().timeIntervalSince($0) > GoogleAI.interval - 10 } ?? true

        async let google = wantGoogle ? Self.fetchGoogle(config: config, env: env) : nil
        async let googleSessions = Self.fetchGoogleSessions(config: config, now: Date())
        let automatic = automaticCodexPooling
        var pool = config.teamClaudeDisabled ? nil : await Self.fetchPool(cli: teamclaudePath, config: config, env: env)
        // A terminal login may have changed the pool since the proxy started. Ask it to reload
        // once and base routing on the new live list. A failed reload has an explicit retry.
        if automatic, !readOnly, configError == nil, case .success(let status) = pool {
            let pending = CodexRouting.needsAccountReload(config: config, proxy: status.proxy, environment: env)
            if pending, !codexReloadPending || force {
                let reload = await reloadCodexLogin(on: status.proxy)
                codexReloadPending = reload != .ok
                if reload == .ok {
                    pool = await Self.fetchPool(cli: teamclaudePath, config: config, env: env)
                    if case .success(let updated) = pool {
                        codexReloadPending = CodexRouting.needsAccountReload(config: config, proxy: updated.proxy,
                                                                            environment: env)
                    }
                } else {
                    proxyAuthRequired = reload == .authRequired
                }
            } else if !pending, codexReloadPending,
                      reconnectSubject == nil || status.proxy.codexSignIns != proxy.codexSignIns {
                // A restart or a reload outside the app may already have picked up the change.
                codexReloadPending = false
                if reconnectSubject == Self.newCodexAccount.id { clearReconnect() }
            }
        }
        if automatic, !readOnly, configError == nil, case .success(let status) = pool,
           CodexRouting.hasCodexNameCollision(accounts: status.accounts, proxy: status.proxy) {
            if await CodexRouting.disambiguateAccountNames(config: config, proxy: status.proxy,
                                                           accounts: status.accounts, automatic: automatic,
                                                           environment: env) {
                pool = await Self.fetchPool(cli: teamclaudePath, config: config, env: env)
            }
        }
        var merged: [AccountSnapshot] = []
        var newProxy: ProxySnapshot
        switch pool {
        case .success(let result):
            merged = result.accounts
            newProxy = result.proxy
        case .failure(let error):
            // Keep the last values on screen, marked stale, while the proxy is down.
            newProxy = .down(error.localizedDescription)
            newProxy.codexSignIns = proxy.codexSignIns
            let previous = accounts.filter(\.usesTeamClaude)
            merged = previous.isEmpty
                ? config.accounts.keys.sorted().filter { $0 != AppConfig.codexKey && !GoogleAI.isKey($0) }
                    .map { AccountSnapshot.unavailable($0, provider: $0.hasPrefix(AccountDefaults.codexPoolPrefix)
                        ? .codex : .claude, error: "Proxy not responding") }
                : previous.map { var row = $0; row.error = "Proxy not responding"; row.routing = false; return row }
        case nil:
            newProxy = ProxySnapshot()
        }

        if !automatic || config.codexDisabled { merged.removeAll(where: \.isPooledCodex) }
        let pooled = merged.contains(where: \.isPooledCodex)
        if !readOnly && configError == nil {
            if automatic, codexReloadPending, newProxy.up, !config.codexDisabled {
                codexRouting = .attention("TeamClaude has not picked up the saved Codex sign-ins. Retry the reload.")
            } else {
                codexRouting = await CodexRouting.synchronize(config: config, proxy: newProxy, automatic: automatic,
                                                             environment: env, supportDir: Self.supportDir)
            }
        }
        if pooled || config.codexDisabled {
            codexFetchedAt = nil
        } else if force || codexFetchedAt.map({ Date().timeIntervalSince($0) > 110 }) ?? true {
            codexFetchedAt = Date()
            if var codex = await Self.fetchCodex(config: config, env: env) {
                if codex.error != nil, codex.windows.isEmpty, let last = accounts.first(where: \.isDirectCodex) {
                    // Keep the last values, with the new error and what it says about the login.
                    let (message, signIn) = (codex.error, codex.signIn)
                    codex = last
                    codex.error = message
                    if let signIn { codex.signIn = signIn }
                }
                merged.append(codex)
            }
        } else if let last = accounts.first(where: \.isDirectCodex) {
            merged.append(last)
        }

        let (googleResult, sessionActivity) = await (google, googleSessions)
        let stamp = Date()
        proxy = newProxy
        let lastGoogle = accounts.filter { $0.provider == .google }
        var googleRows: [AccountSnapshot]
        if wantGoogle {
            googleFetchedAt = stamp
            googleRows = googleResult.map { GoogleAI.merge($0, last: lastGoogle) } ?? []
        } else {
            googleRows = lastGoogle
        }
        googleSessionActivity = googleRows.isEmpty ? nil : sessionActivity
        if let sessionActivity {
            googleRows = GoogleAI.apply(sessionActivity, to: googleRows)
        }
        merged += googleRows

        accounts = config.ordered(merged)
        if let selectedAccount, account(selectedAccount) == nil { self.selectedAccount = nil }
        readInstalledVersion()
        if let running = proxy.version { installedTeamClaude = teamClaudeOnDisk ?? running }
        now = stamp
        lastRefresh = stamp
        history.record(accounts, now: stamp)
        saveHistoryIfDue()
        // A setup step that failed and was put right since, by hand or by a later start.
        if case .failed = setupPhase, teamClaudeFound, proxy.up { setupPhase = .idle }
        let notices = evaluateAlerts()
        onChange?()
        await syncCompanionAfterRefresh(notices: notices)
    }

    private func readInstalledVersion() {
        let pkg = TeamClaudeUpdates.installedPackage(cli: teamClaudeFound ? teamclaudePath : nil,
                                                   installDir: config.teamclaudeInstallDir)
        if let pkg {
            if pkg.name != teamClaudePackage { teamClaudePackage = pkg.name }
            let disk = pkg.inInstallDir ? pkg.version : nil
            if disk != teamClaudeOnDisk { teamClaudeOnDisk = disk }
        } else if teamClaudeOnDisk != nil {
            teamClaudeOnDisk = nil
        }
    }

    nonisolated static func fetchPool(cli: String, config: AppConfig, env: [String: String]) async
        -> Result<(accounts: [AccountSnapshot], proxy: ProxySnapshot), Error> {
        do {
            let result = try await Shell.run(cli, ["status", "--json"],
                                             environment: env, timeout: 15)
            guard result.status == 0 else {
                let name = (cli as NSString).lastPathComponent
                throw RefreshError(message: result.timedOut ? "\(name) status timed out" : result.tail(2))
            }
            return .success(try TeamClaudeStatus.parse(result.stdout, config: config))
        } catch {
            return .failure(error)
        }
    }

    nonisolated static func fetchCodex(config: AppConfig, env: [String: String]) async -> AccountSnapshot? {
        guard let path = Codex.locate(configured: config.codex) else { return nil }
        do {
            var snapshot = try Codex.parse(try await Codex.fetchRateLimits(codex: path, environment: env))
            snapshot.signIn = SignIn(holder: .codex, account: AppConfig.codexKey)
            return snapshot
        } catch {
            var snapshot = AccountSnapshot.unavailable(AppConfig.codexKey, provider: .codex,
                                                       error: error.localizedDescription)
            // Codex states no end date for its login, so a lapse shows only as a refused read.
            if let failure = Codex.signInFailure(error) {
                snapshot.signIn = SignIn(holder: .codex, account: AppConfig.codexKey, failure: failure)
            }
            return snapshot
        }
    }

    /// The Google AI quota groups, or nil when the Antigravity CLI is not installed or is hidden.
    nonisolated static func fetchGoogle(config: AppConfig, env: [String: String]) async
        -> Result<[AccountSnapshot], Error>? {
        guard let path = GoogleAI.locate(configured: config.agy) else { return nil }
        do {
            return .success(try GoogleAI.parse(try await GoogleAI.fetchUsage(agy: path, environment: env)))
        } catch {
            return .failure(error)
        }
    }

    /// Active and recent Antigravity sessions, or nil when the Antigravity CLI is hidden or absent.
    nonisolated static func fetchGoogleSessions(config: AppConfig, now: Date) async -> GoogleAI.SessionActivity? {
        guard GoogleAI.locate(configured: config.agy) != nil else { return nil }
        return GoogleAI.readSessions(now: now)
    }

    struct RefreshError: LocalizedError {
        var message: String
        var errorDescription: String? { message.isEmpty ? "Command failed" : message }
    }

    private func saveHistoryIfDue() {
        guard !readOnly, Date().timeIntervalSince(lastHistorySave) > 120 else { return }
        lastHistorySave = Date()
        try? history.save(to: Self.historyURL)
    }

    func saveNow() {
        guard !readOnly else { return }
        try? history.save(to: Self.historyURL)
    }

    @discardableResult
    func evaluateAlerts() -> [Notice] {
        guard !readOnly else { return [] }
        let (state, notices) = Alerts.evaluate(
            accounts: accounts, signIns: signIns, proxyUp: proxy.up,
            // A proxy that is disabled, not installed, or waits for its first account is no outage.
            proxyRestarting: proxyRestarting || config.teamClaudeDisabled || !teamClaudeFound || needsAccount,
            latestTeamClaude: latestTeamClaude,
            installedTeamClaude: installedTeamClaude, previous: alertState, now: now,
            label: { [unowned self] in identity($0).label }, threshold: proxy.threshold,
            globalRunOut: globalRunOut,
            subscriptions: subscriptions,
            preferences: effectiveAlertPreferences)
        if state != alertState {
            alertState = state
            if let data = try? JSONEncoder().encode(state) {
                try? FileManager.default.createDirectory(at: Self.supportDir, withIntermediateDirectories: true)
                try? data.write(to: Self.alertsURL, options: .atomic)
            }
        }
        if notificationsOn { notifier.post(notices) }
        return notices
    }

    func sendTestNotification() {
        notifier.post([Notice(title: "Runout Bar", body: "Notifications from the usage menu work.")])
    }

    // MARK: - Derived

    func identity(_ id: String) -> AccountIdentity {
        let index = accounts.firstIndex { $0.id == id } ?? accounts.count
        let account = accounts.first { $0.id == id }
        let known: Provider = id == AppConfig.codexKey || id.hasPrefix(AccountDefaults.codexPoolPrefix)
            ? .codex : GoogleAI.isKey(id) ? .google : .claude
        return config.identity(for: id, provider: account?.provider ?? known, index: index, title: account?.title)
    }

    func account(_ id: String?) -> AccountSnapshot? { accounts.first { $0.id == id } }

    var teamClaudeDisabled: Bool { config.teamClaudeDisabled }

    var codexConfiguredDisabled: Bool { config.codexDisabled }
    var codexPool: [AccountSnapshot] { accounts.filter(\.isPooledCodex) }
    var codexRoutingError: String? {
        if case .attention(let message) = codexRouting { return message }
        return nil
    }

    func setAutomaticCodexPooling(_ enabled: Bool) async {
        guard !refusedInDemo(), !readOnly, !refreshing else { return }
        automaticCodexPooling = enabled
        defaults.set(enabled, forKey: "automaticCodexPooling")
        await refresh(force: true)
    }

    var googleConfiguredDisabled: Bool { config.agy?.trimmingCharacters(in: .whitespaces).isEmpty == true }

    var codexAvailable: Bool {
        demo ? accounts.contains { $0.provider == .codex } : Codex.locate(configured: config.codex) != nil
    }

    var googleAvailable: Bool {
        demo ? accounts.contains { $0.provider == .google } : GoogleAI.locate(configured: config.agy) != nil
    }

    var lanes: [CapacityLane] {
        CapacityLane.build(accounts: accounts, proxyThreshold: proxy.threshold) { identity($0.id).label }
    }

    var globalRunOut: GlobalRunOut {
        GlobalRunOut.make(lanes: lanes, history: history, now: now, week: config.workWeek)
    }

    /// Accounts grouped by provider in first-seen order.
    var providerSections: [ProviderSection] {
        var order: [Provider] = []
        var grouped: [Provider: [AccountSnapshot]] = [:]
        for account in accounts {
            if grouped[account.provider] == nil { order.append(account.provider) }
            grouped[account.provider, default: []].append(account)
        }
        return order.compactMap { provider in grouped[provider].map { ProviderSection(provider: provider, accounts: $0) } }
    }

    func lane(for accountID: String) -> CapacityLane? {
        lanes.first { lane in lane.accounts.contains { $0.id == accountID } }
    }

    func laneRunOut(for accountID: String) -> LaneRunOut? {
        globalRunOut.lanes.first { entry in entry.lane.accounts.contains { $0.id == accountID } }
    }

    /// Short tag used in the menu bar when prefixing an earliest-short lane.
    func shortTag(for lane: CapacityLane) -> String {
        if lane.provider == .claude { return "Cl" }
        if lane.provider == .codex && lane.kind.isPooled { return "Cx" }
        return lane.accounts.first.map { identity($0.id).letter } ?? String(lane.title.prefix(1)).uppercased()
    }

    var summary: PoolSummary {
        PoolSummary.make(accounts: accounts, history: history, now: now, threshold: proxy.threshold)
    }

    /// When the Claude pool runs out against the end of the work week; nil without fresh readings for every
    /// Claude account or enough history.
    var runOut: PoolRunOut? {
        lanes.first { $0.provider == .claude }.flatMap {
            PoolRunOut.make(lane: $0, history: history, now: now, week: config.workWeek)
        }
    }

    var proxyActiveSessions: Int { proxy.activeSessions }

    var googleActiveSessions: Int {
        googleSessionActivity?.active
            ?? accounts.filter { $0.provider == .google }.reduce(0) { $0 + $1.sessions }
    }

    var googleKnownSessions: Int {
        googleSessionActivity?.known
            ?? accounts.filter { $0.provider == .google }.reduce(0) { $0 + $1.knownSessions }
    }

    /// Active sessions across TeamClaude and Google AI.
    var activeSessions: Int { proxyActiveSessions + googleActiveSessions }

    /// Recent sessions across TeamClaude and Google AI.
    var knownSessions: Int { proxy.knownSessions + googleKnownSessions }

    var sourcesNeedAttention: Bool {
        (!teamClaudeDisabled && (updateAvailable || (teamClaudeFound && !proxy.up && lastRefresh != nil)))
            || !signInsDue.isEmpty || codexRoutingError != nil
    }

    var hasMenuBarWarning: Bool {
        (!teamClaudeDisabled && !needsAccount && !proxy.up && lastRefresh != nil)
            || signIns.contains { $0.stage(at: now) == .lapsed } || codexRoutingError != nil
    }

    func pace(_ account: AccountSnapshot, _ window: LimitWindow) -> Pace? {
        guard !account.isStale(at: now) else { return nil }
        return PaceModel.pace(for: window, samples: history.samples(account.id), now: now,
                              observedAt: account.fetchedAt,
                              threshold: account.effectiveThreshold(for: window.id, proxyThreshold: proxy.threshold))
    }

    /// Proxy-backed accounts need both fresh data and a reachable proxy.
    func isLive(_ account: AccountSnapshot) -> Bool {
        !account.isStale(at: now) && (!account.usesTeamClaude || proxy.up)
    }

    /// Whether `account` is confirmed to be actively billing paid extra usage right now.
    func isLiveBilling(_ account: AccountSnapshot) -> Bool {
        isLive(account) && account.isBillingExtraUsage
    }

    /// Whether `account` is currently confirmed to have hit its extra-usage spend cap.
    func isLiveSpendCapped(_ account: AccountSnapshot) -> Bool {
        isLive(account) && account.isSpendCapped
    }

    /// Whether `account` is currently confirmed out of extra-usage credits or paused on a billing error.
    func isLiveOutOfCredits(_ account: AccountSnapshot) -> Bool {
        isLive(account) && account.isOutOfCredits
    }

    /// Whether `account` is currently confirmed ready to serve paid extra-usage fallback.
    func isLivePaidFallback(_ account: AccountSnapshot) -> Bool {
        isLive(account) && account.hasPaidFallback
    }

    /// What keeps the Claude pool going past its limits, if anything.
    var reserve: (kind: CapacityLane.Reserve, accounts: [AccountSnapshot])? {
        guard proxy.up else { return nil }
        return lanes.first { $0.provider == .claude }?.reserve(at: now)
    }

    /// The one account whose paid credits carry the Claude pool, now or from the next request on.
    var creditsAccount: AccountSnapshot? {
        guard proxy.up else { return nil }
        return lanes.first { $0.provider == .claude }?.creditsAccount(at: now)
    }

    /// Whether paid credits keep this account serving, so that it is neither empty nor blocked.
    func isOnCredits(_ account: AccountSnapshot) -> Bool {
        guard let reserve, reserve.kind == .billing || reserve.kind == .credits else { return false }
        return reserve.accounts.contains { $0.id == account.id && $0.extraUsageInfo?.state != .unread }
    }

    /// Why no credits carry a spent Claude pool although an account may have some.
    var creditsObstacle: (account: AccountSnapshot, text: String)? {
        guard proxy.up else { return nil }
        return lanes.first { $0.provider == .claude }?.creditsObstacle(at: now) { identity($0.id).label }
    }

    /// An account's windows, one per line, for a tooltip.
    func windowsSummary(_ account: AccountSnapshot) -> String {
        let label = identity(account.id).label
        var lines: [String]
        switch account.provider {
        case .codex: lines = account.isPooledCodex ? ["\(label) · Codex pool"] : [label]
        case .google: lines = [account.covers.map { "\(label) · Google AI\n\($0)" } ?? "\(label) · Google AI"]
        case .claude: lines = [account.id == label ? label : "\(label) · \(account.id)"]
        }
        if let signIn = account.signIn, signIn.stage(at: now) > .ok {
            lines.append("\(signIn.headline(now: now)). \(signIn.explanation(now: now))")
        }
        if account.isStale(at: now), !account.isApiKey {
            lines.append(account.fetchedAt.map { "No fresh reading since \(Format.time($0))" } ?? "No reading")
        } else if account.isAged(at: now), !account.isApiKey, let fetched = account.fetchedAt {
            lines.append("Last reading \(Format.time(fetched))" + (account.warning.map { ". \($0)" } ?? ""))
        }
        if let credit = account.credit {
            var line = "Prepaid credit: \(credit.compactBalance) (\(credit.sourceLabel))"
            if let end = credit.cycleEnd { line += " · renews \(Format.day(end))" }
            lines.append(line)
        }
        for window in account.windows {
            guard let used = window.used else {
                lines.append("\(window.title): not reported")
                continue
            }
            var line = "\(window.title): \(Format.percent(used)) used"
            if let reset = window.resetsAt {
                line += " · resets \(Format.dayTime(reset)), in \(Format.until(reset, now: now))"
            }
            if window.isWeekly, let elapsed = window.elapsed(at: now) {
                line += " · even pace \(Format.percent(elapsed * 100))"
            }
            lines.append(line)
        }
        if let xu = account.extraUsageInfo {
            let spend = " · \(xu.spendText(at: now))"
            if isLive(account) {
                if xu.creditsUnconfirmed(at: now) {
                    lines.append("Credits: \(xu.creditsStatus(at: now) ?? "")\(spend)")
                    lines.append("Credits added since do not show here, and TeamClaude does not use them until a usage "
                                 + "check succeeds.")
                } else if let status = xu.creditsStatus(at: now) {
                    lines.append("Credits: \(status)\(spend)")
                } else if xu.hasSpend {
                    lines.append("Credits: off\(spend)")
                }
            } else if xu.allowed {
                let cap = xu.formattedCompactCap.map { " · cap \($0)" } ?? ""
                lines.append("Extra usage: enabled in TeamClaude\(cap) (live status unavailable)")
            } else if xu.enabled {
                lines.append("Extra usage: credits available upstream (not enabled in TeamClaude)")
            } else if xu.hasSpend {
                lines.append("Extra usage: off\(spend)")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Put text on the clipboard and say so in the footer.
    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        flash("Copied \(text)")
    }

    /// Banked resets across every account.
    var bankedResets: Int { accounts.reduce(0) { $0 + ($1.resets?.available ?? 0) } }

    var updateAvailable: Bool {
        guard teamClaudeFound else { return false }
        guard let latest = latestTeamClaude, let installed = installedTeamClaude else { return proxy.updateFlag }
        return SemVer.isNewer(latest, than: installed)
    }

    /// The running TeamClaude is the copy in this app's npm prefix, which is the one it can update.
    var updatesInPlace: Bool { demo || teamClaudeOnDisk != nil }

    /// Installed on disk but the proxy still runs the old version.
    var restartPending: Bool {
        guard let disk = teamClaudeOnDisk, let running = proxy.version, proxy.up else { return false }
        return SemVer.isNewer(disk, than: running)
    }

    // MARK: - Actions

    func flash(_ message: String) {
        actionMessage = message
        Task {
            try? await Task.sleep(for: .seconds(4))
            if actionMessage == message { actionMessage = nil }
        }
    }

    func route(to account: String) async {
        _ = await performRoute(to: account)
    }

    func performRoute(to account: String) async -> ActionResponse {
        if refusedInDemo() { return ActionResponse(ok: false, message: "Demo mode is active") }
        guard proxy.up, let target = self.account(account), let name = target.switchName else {
            let msg = "Choose a uniquely named account on the running proxy."
            flash(msg)
            return ActionResponse(ok: false, message: msg)
        }
        let result = try? await Shell.run(teamclaudePath, ["switch", name], environment: toolEnvironment, timeout: 15)
        let ok = result?.status == 0
        let warning = result?.errorOutput.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { $0.hasPrefix("Warning:") }
        let msg: String
        if ok {
            msg = warning ?? "Preferred account set to \(identity(account).label)"
        } else {
            msg = "Could not switch account"
        }
        flash(msg)
        await refresh()
        return ActionResponse(ok: ok, message: msg, snapshot: makeCompanionSnapshot())
    }

    func setProbe(_ seconds: Int) async {
        if refusedInDemo() { return }
        let argument = seconds == 0 ? "off" : String(seconds)
        let result = try? await Shell.run(teamclaudePath, ["probe", argument], environment: toolEnvironment, timeout: 15)
        if result?.status != 0 { flash("Could not change the usage check") }
        await refresh()
    }

    /// Drop the confirmation and any finished result; a request in flight keeps its state.
    func clearResetPrompt() {
        resetArmed = nil
        if resetPhase != .applying {
            resetPhase = .idle
            resetSubject = nil
        }
    }

    /// The spend state as one account's view should show it.
    func resetPhase(for account: String) -> ResetPhase { resetSubject == account ? resetPhase : .idle }

    /// Spend one banked Codex reset through the Codex app server. It cannot be undone, so the view
    /// asks first. Without a verdict the request is kept, until the app quits, and the next try repeats it.
    func applyCodexReset() async {
        resetArmed = nil
        if refusedInDemo() { return }
        guard resetPhase != .applying, let account = accounts.first(where: \.isDirectCodex),
              let resets = account.resets, Codex.locate(configured: config.codex) != nil else { return }
        // An attempt without a verdict is repeated as it was. Naming the next credit under a new key
        // could spend a second reset when the first request did go through.
        let (credit, key) = resetAttempt ?? (resets.nextGrant?.id, UUID().uuidString)
        _ = await performCodexReset(creditID: credit, idempotencyKey: key)
    }

    func performCodexReset(creditID: String?, idempotencyKey: String) async -> ActionResponse {
        resetArmed = nil
        if refusedInDemo() { return ActionResponse(ok: false, message: "Demo mode is active") }
        guard resetPhase != .applying else {
            return ActionResponse(ok: false, message: "A reset is already in progress")
        }
        guard let account = accounts.first(where: \.isDirectCodex),
              let resets = account.resets,
              let path = Codex.locate(configured: config.codex) else {
            return ActionResponse(ok: false, message: "Codex account or binary unavailable")
        }
        let credit = creditID ?? resets.nextGrant?.id
        resetAttempt = (credit, idempotencyKey)
        resetSubject = account.id
        resetPhase = .applying
        var ok = false
        var outcomeTag = "declined"
        var msg = ""
        do {
            let outcome = try await Codex.consumeResetCredit(codex: path, environment: toolEnvironment,
                                                             creditID: credit, idempotencyKey: idempotencyKey)
            resetAttempt = nil
            switch outcome {
            case .reset:
                ok = true
                outcomeTag = "spent"
                msg = "Codex limits were reset. One reset spent."
                resetPhase = .done(msg)
            case .alreadyRedeemed:
                ok = true
                outcomeTag = "alreadyRedeemed"
                msg = "That reset had already gone through."
                resetPhase = .done(msg)
            case .nothingToReset:
                msg = "Codex has no limit to reset right now. Nothing was spent."
                resetPhase = .declined(msg)
            case .noCredit:
                msg = "Codex reports no reset to spend. Nothing was spent."
                resetPhase = .declined(msg)
            }
        } catch {
            outcomeTag = "uncertain"
            msg = "No answer from Codex (\(error.localizedDescription)). The reset may or may not "
                + "have been spent. Trying again repeats the same request, so it cannot spend a second one."
            resetPhase = .uncertain(msg)
        }
        await refresh(force: true)
        return ActionResponse(ok: ok, message: msg, outcome: outcomeTag, snapshot: makeCompanionSnapshot())
    }

    var effectiveProxyApiKey: String? {
        for candidate in [savedProxyApiKey, config.proxyApiKey] {
            let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    var hasSavedProxyApiKey: Bool { savedProxyApiKey != nil }

    var canImportLocalProxyKey: Bool {
        !demo && ProxyKeyStore.isLocalDashboard(config.dashboard) && TeamClaudeInstall.hasConfigFile()
    }

    var canEditLocalTeamClaudeConfig: Bool {
        !demo && ProxyKeyStore.isLocalDashboard(config.dashboard) && TeamClaudeInstall.hasConfigFile()
    }

    /// Updates `allowExtraUsage` and `maxSpend` for one Anthropic OAuth account in the local
    /// TeamClaude config (`0600`) and asks the running proxy to reload.
    @discardableResult
    func updateExtraUsage(account: String, allow: Bool, maxSpend: Double?) async -> Bool {
        if refusedInDemo() { return false }
        guard extraUsageSaving == nil else { return false }
        extraUsageSaving = account
        extraUsageError[account] = nil
        defer { extraUsageSaving = nil }
        do {
            try TeamClaudeExtraUsageConfig.update(
                account: account,
                settings: .init(allowExtraUsage: allow, maxSpend: maxSpend),
                dashboard: config.dashboard
            )
        } catch {
            extraUsageError[account] = error.localizedDescription
            return false
        }
        return await reloadForExtraUsage(account: account, allow: allow, maxSpend: maxSpend)
    }

    private func reloadForExtraUsage(account: String, allow: Bool?, maxSpend: Double?) async -> Bool {
        let result = await TeamClaudePool.reloadStatus(
            dashboard: config.dashboard, port: proxy.port, apiKey: effectiveProxyApiKey)
        switch result {
        case .ok:
            proxyAuthRequired = false
            extraUsageAuthAccount = nil
            extraUsageError[account] = nil
            await refresh(force: true)
            let name = identity(account).label
            if let allow {
                if allow {
                    let info = accounts.first { $0.id == account }?.extraUsageInfo
                    let cap = maxSpend.map {
                        " (cap \(Format.money($0, currency: info?.currency ?? "USD", exponent: info?.exponent ?? 2, compact: true)))"
                    } ?? ""
                    flash("Extra usage enabled on \(name)\(cap)")
                } else {
                    flash("Extra usage disabled on \(name)")
                }
            } else {
                flash("Reloaded TeamClaude for \(name)")
            }
            return true
        case .authRequired:
            proxyAuthRequired = true
            extraUsageAuthAccount = account
            extraUsageError[account] = "Saved to TeamClaude config, but reload needs the proxy API key (401)."
            return false
        case .failed(let message):
            extraUsageAuthAccount = nil
            extraUsageError[account] = "Saved to TeamClaude config, but reload failed: \(message)"
            return false
        }
    }

    func importLocalProxyApiKey(retryAccount: String? = nil) {
        if refusedInDemo() { return }
        do {
            let key = try ProxyKeyStore.readLocalTeamClaudeProxyKey(dashboard: config.dashboard)
            saveProxyApiKey(key, retryAccount: retryAccount)
        } catch {
            proxyKeyError = error.localizedDescription
        }
    }

    func saveProxyApiKey(_ rawKey: String, retryAccount: String? = nil) {
        if refusedInDemo() { return }
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try ProxyKeyStore.save(trimmed)
            savedProxyApiKey = trimmed
            proxyKeyError = nil
            proxyAuthRequired = false
            claudeResetsError = claudeResetsError.filter { !$0.value.authRequired }
            if let pendingExtra = extraUsageAuthAccount, extraUsageSaving == nil {
                Task {
                    extraUsageSaving = pendingExtra
                    extraUsageError[pendingExtra] = nil
                    defer { extraUsageSaving = nil }
                    _ = await reloadForExtraUsage(account: pendingExtra, allow: nil, maxSpend: nil)
                }
            }
            if let retryAccount {
                loadClaudeResets(retryAccount)
            } else {
                Task { await loadCachedClaudeResets() }
            }
            if codexReloadPending { Task { await retryCodexReload() } }
        } catch {
            proxyKeyError = "Could not save proxy key: \(error.localizedDescription)"
        }
    }

    func clearProxyApiKey() {
        if refusedInDemo() { return }
        do {
            try ProxyKeyStore.clear()
            savedProxyApiKey = nil
            proxyKeyError = nil
        } catch {
            proxyKeyError = "Could not remove proxy key: \(error.localizedDescription)"
        }
    }

    /// Pre-load any in-memory Claude reset listings held by the proxy (`GET /teamclaude/resets`).
    /// Sends no request upstream to Anthropic.
    func loadCachedClaudeResets() async {
        guard !demo, !readOnly, proxy.up else { return }
        do {
            let cached = try await ClaudeResets.fetchCached(
                dashboard: config.dashboard, port: proxy.port, apiKey: effectiveProxyApiKey)
            proxyAuthRequired = false
            for (account, status) in cached {
                if let existing = claudeResets[account], existing.readAt > status.readAt, !status.stale {
                    continue
                }
                claudeResets[account] = status
            }
        } catch let failure as ClaudeResets.Failure where failure.authRequired {
            proxyAuthRequired = true
        } catch {
            // Best-effort preload; explicit reads report failures on the account card.
        }
    }

    /// Read one pooled account's resets through the proxy's control route (`POST /teamclaude/resets/read`).
    /// Spends nothing. The call joins the provider's queue: when rate-limited, it waits there and
    /// goes out again once the limit clears. An earlier reading stays until a new one arrives.
    @discardableResult
    func loadClaudeResets(_ account: String) -> Task<Void, Never>? {
        guard let target = self.account(account), target.canManageProxyResets,
              let proxyName = target.switchName else { return nil }
        if demo {
            claudeResets[account] = DemoData.resets(now: Date(), provider: target.provider)
            return nil
        }
        let lane = Self.lane(account, .read)
        guard claudeCalls[lane] == nil else { return claudeCalls[lane] }
        claudeResetsLoading.insert(account)
        claudeResetsError[account] = nil
        let dashboard = config.dashboard
        let port = proxy.port
        let apiKey = effectiveProxyApiKey
        let provider = target.provider
        let queue = provider == .codex ? codexResetQueue : anthropicQueue
        // A snapshot run does not wait out a rate limit; it falls back to a sample listing.
        let maxWait: TimeInterval? = readOnly ? 0 : nil
        let task = Task {
            do {
                let status = try await queue.run(lane: lane, label: "Read resets: \(identity(account).label)",
                                                 maxWait: maxWait) {
                    try await ClaudeResets.list(dashboard: dashboard, port: port, apiKey: apiKey,
                                                account: proxyName, provider: provider)
                }
                proxyAuthRequired = false
                claudeResets[account] = status
            } catch is CancellationError {
                // The user stopped waiting.
            } catch let failure as ClaudeResets.Failure {
                if failure.authRequired { proxyAuthRequired = true }
                claudeResetsError[account] = failure
            } catch {
                claudeResetsError[account] = ClaudeResets.Failure(message: error.localizedDescription)
            }
            claudeResetsLoading.remove(account)
            claudeCalls[lane] = nil
        }
        claudeCalls[lane] = task
        return task
    }

    /// Take a queued or held call out of the queue. A call already on its way finishes.
    func cancelClaudeCall(_ account: String, _ call: ClaudeCall) {
        claudeCalls[Self.lane(account, call)]?.cancel()
    }

    private func queueSnapshot(for account: String) -> APIQueue.Snapshot {
        self.account(account)?.provider == .codex ? codexQueue : apiQueue
    }

    /// Where an account's call stands in the queue, or nil when it has none there.
    func queueState(_ account: String, _ call: ClaudeCall) -> APIQueue.State? {
        queueSnapshot(for: account).entry(lane: Self.lane(account, call))?.state
    }

    /// When upstream's rate limit on this kind of call clears for the account, if one is known.
    func rateLimitedUntil(_ account: String, _ call: ClaudeCall) -> Date? {
        queueSnapshot(for: account).holds[Self.lane(account, call)]
    }

    /// A listing for snapshot rendering, when Anthropic rate-limits the live read.
    func showClaudeResetsForSnapshot(_ account: String, _ status: ClaudeResetStatus) {
        guard readOnly else { return }
        claudeResets[account] = status
        claudeResetsError[account] = nil
        proxyAuthRequired = false
    }

    /// A queue state for snapshot rendering.
    func showQueueForSnapshot(_ queue: APIQueue.Snapshot, loading: Set<String> = [], applying: String? = nil) {
        guard readOnly else { return }
        apiQueue = queue
        claudeResetsLoading = loading
        resetSubject = applying
        resetPhase = applying == nil ? .idle : .applying
    }

    /// Spend the armed Claude reset through the running proxy (`POST /teamclaude/resets/redeem`).
    /// It cannot be undone, so the view asks first.
    func applyClaudeReset() {
        if refusedInDemo() {
            resetArmed = nil
            return
        }
        guard resetPhase != .applying, let target = resetArmed, let grant = target.grant else { return }
        resetArmed = nil
        Task {
            _ = await performClaudeReset(account: target.account, grantID: grant)
        }
    }

    func performClaudeReset(account: String, grantID: String) async -> ActionResponse {
        if refusedInDemo() { return ActionResponse(ok: false, message: "Demo mode is active") }
        guard let target = self.account(account), target.canManageProxyResets,
              let proxyName = target.switchName else {
            return ActionResponse(ok: false, message: "Reading or spending resets needs a uniquely named TeamClaude subscription.")
        }
        guard resetPhase != .applying else {
            return ActionResponse(ok: false, message: "A reset is already in progress")
        }
        resetArmed = nil
        resetSubject = account
        resetPhase = .applying
        let lane = Self.lane(account, .spend)
        let dashboard = config.dashboard
        let port = proxy.port
        let apiKey = effectiveProxyApiKey
        let provider = target.provider
        let queue = provider == .codex ? codexResetQueue : anthropicQueue
        let sent = OSAllocatedUnfairLock(initialState: false)
        var outcomeHolder: ActionResponse?
        let task = Task {
            var spent = false
            var ok = false
            var outcomeTag = "declined"
            var msg = ""
            do {
                let verdict = try await queue.run(lane: lane, label: "Spend a reset: \(identity(account).label)") {
                    sent.withLock { $0 = true }
                    return try await ClaudeResets.claim(dashboard: dashboard, port: port, apiKey: apiKey,
                                                        account: proxyName, grantID: grantID, provider: provider)
                }
                proxyAuthRequired = false
                switch verdict {
                case .spent(let cleared, let left, let replay):
                    spent = true
                    ok = true
                    outcomeTag = replay ? "alreadyRedeemed" : "spent"
                    var text = replay ? "That request had already gone through: one reset was spent."
                        : "Reset spent" + (cleared.isEmpty ? "." : ": cleared \(ClaudeResets.limits(cleared)).")
                    if let left { text += " \(left) left on this grant." }
                    msg = text + " TeamClaude sees the new limits at its next usage check."
                    resetPhase = .done(msg)
                case .declined(let reason):
                    let detail = reason.hasSuffix(".") ? reason : "\(reason)."
                    msg = "Declined: \(detail) Nothing was spent."
                    resetPhase = .declined(msg)
                }
            } catch is CancellationError {
                if sent.withLock({ $0 }) {
                    outcomeTag = "uncertain"
                    msg = "Stopped waiting. The request may or may not have gone through; read again before retrying."
                    resetPhase = .uncertain(msg)
                } else {
                    msg = "Stopped before anything was sent. Nothing was spent."
                    resetPhase = .declined(msg)
                }
            } catch let failure as ClaudeResets.Failure where failure.authRequired {
                proxyAuthRequired = true
                msg = "The proxy requires an API key (401). Enter it above, then try again. Nothing was spent."
                resetPhase = .declined(msg)
            } catch let failure as ClaudeResets.Failure where failure.sent {
                outcomeTag = "uncertain"
                msg = "No verdict from the proxy (\(failure.message)). The reset may or may not have "
                    + "been spent; read again before retrying."
                resetPhase = .uncertain(msg)
            } catch {
                let raw = error.localizedDescription
                let detail = raw.hasSuffix(".") ? raw : "\(raw)."
                msg = "Nothing was sent: \(detail)"
                resetPhase = .declined(msg)
            }
            claudeCalls[lane] = nil
            // The listing no longer matches after a spend; an unanswered one keeps it.
            if spent { claudeResets[account] = nil }
            await refresh(force: true)
            outcomeHolder = ActionResponse(ok: ok, message: msg, outcome: outcomeTag, snapshot: makeCompanionSnapshot())
        }
        claudeCalls[lane] = task
        await task.value
        return outcomeHolder ?? ActionResponse(ok: false, message: "Reset stopped")
    }

    func fetchClaudeResetsRemote(_ account: String) async -> Result<ClaudeResetStatus, CompanionFailure> {
        guard let target = self.account(account), target.canManageProxyResets, target.switchName != nil else {
            return .failure(CompanionFailure("Reading resets needs a uniquely named TeamClaude subscription."))
        }
        if demo {
            guard let status = DemoData.resets(now: Date(), provider: target.provider) else {
                return .failure(CompanionFailure("No demo resets available"))
            }
            claudeResets[account] = status
            return .success(status)
        }
        if let hold = rateLimitedUntil(account, .read), hold > Date() {
            return .failure(CompanionFailure("Rate-limited until \(Format.time(hold))"))
        }
        let task = loadClaudeResets(account)
        if let task {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await task.value }
                group.addTask { try? await Task.sleep(for: .seconds(15)) }
                _ = await group.next()
                group.cancelAll()
            }
        }
        if let status = claudeResets[account], claudeResetsError[account] == nil {
            return .success(status)
        }
        if let err = claudeResetsError[account]?.message {
            return .failure(CompanionFailure(err))
        }
        if let status = claudeResets[account] {
            return .success(status)
        }
        let providerLabel = target.provider == .codex ? "Codex" : "Claude"
        return .failure(CompanionFailure("Reading \(providerLabel) resets timed out or was cancelled"))
    }

    // MARK: - Sign-ins

    /// Every sign-in the readings and the routing depend on. Multiple rows can share one login (such as
    /// Google AI's quota groups), so each sign-in is listed once.
    var signIns: [SignIn] {
        var seen: Set<String> = []
        return (accounts.compactMap(\.signIn) + proxy.codexSignIns).filter { seen.insert($0.id).inserted }
    }

    /// The sign-ins to act on, the most urgent first, with the one being renewed kept in view.
    var signInsDue: [SignIn] {
        signIns.filter { $0.stage(at: now) > .ok || $0.id == reconnectSubject }.sorted {
            let (a, b) = ($0.stage(at: now), $1.stage(at: now))
            return a != b ? a > b : ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture)
        }
    }

    func signInLabel(_ signIn: SignIn) -> String {
        Alerts.signInTitle(signIn, accounts: accounts) { [unowned self] in identity($0).label }
    }

    /// The site a sign-in happens on.
    func signInSite(_ signIn: SignIn) -> String {
        switch signIn.holder {
        case .teamclaude: return "claude.ai"
        case .teamclaudeCodex, .codex: return "chatgpt.com"
        case .google: return "accounts.google.com"
        }
    }

    /// The account to sign in as, where its name says so. The Codex and Antigravity CLI logins go by no name here.
    func signInIdentity(_ signIn: SignIn) -> String? {
        signIn.holder == .codex || signIn.holder == .google || signIn.account.isEmpty ? nil : signIn.account
    }

    /// Stands for the account a first sign-in adds, which has no name yet.
    static let newAccount = SignIn(holder: .teamclaude, account: "")
    static let newCodexAccount = SignIn(holder: .teamclaudeCodex, account: "")

    private func reloadCodexLogin(on snapshot: ProxySnapshot) async -> TeamClaudePool.ReloadResult {
        await CodexRouting.reloadAfterLogin(config: config, proxy: snapshot,
                                            automatic: automaticCodexPooling && configError == nil,
                                            apiKey: effectiveProxyApiKey, environment: toolEnvironment)
    }

    func retryCodexReload() async {
        guard !refusedInDemo(), codexReloadPending, proxy.up else { return }
        let result = await reloadCodexLogin(on: proxy)
        proxyAuthRequired = result == .authRequired
        guard result == .ok else { flash("TeamClaude could not reload the Codex sign-in."); return }
        codexReloadPending = false
        clearReconnect()
        while refreshing { try? await Task.sleep(for: .milliseconds(100)) }
        await refresh(force: true)
        flash("Reloaded TeamClaude sign-ins")
    }

    /// TeamClaude is installed and has no account to route to.
    var needsAccount: Bool {
        guard !teamClaudeDisabled, teamClaudeFound, !setupPhase.busy else { return false }
        // A proxy with an empty pool exits as it starts, so while it is down its config answers.
        return proxy.up ? proxy.accountCount == 0 : storedAccounts == 0
    }

    func reconnectPhase(for signIn: SignIn) -> ReconnectPhase { reconnectSubject == signIn.id ? reconnectPhase : .idle }

    /// Open the popover's view of a sign-in: its account, or the Sources tab for an account only the proxy has.
    func show(signIn id: String) {
        guard let signIn = signIns.first(where: { $0.id == id }) else { return }
        if let target = accounts.first(where: { $0.signIn?.id == signIn.id }) {
            tab = .usage
            selectedAccount = target.id
        } else {
            selectedAccount = nil
            tab = .sources
        }
    }

    /// Drop a finished result; a login in flight keeps its state.
    func clearReconnect() {
        guard reconnectPhase != .waiting else { return }
        reconnectPhase = .idle
        reconnectSubject = nil
    }

    func cancelReconnect() { reconnectHandle?.cancel() }

    /// Run a sign-in's login command, which opens the browser and waits for the sign-in to come back.
    /// Nil when the wait was cancelled; the inner value is nil when the command could not start.
    private func runLogin(_ signIn: SignIn, executable: String) async -> ProcessResult?? {
        let handle = ProcessHandle()
        reconnectHandle = handle
        reconnectSubject = signIn.id
        reconnectPhase = .waiting
        var environment = toolEnvironment
        // This app runs beside the browser, whatever the environment it was started from says.
        environment["TEAMROUTER_REMOTE"] = "0"
        environment["TEAMCLAUDE_REMOTE"] = "0"
        let result = try? await Shell.run(executable, signIn.loginArguments, environment: environment,
                                          timeout: Self.loginTimeout, handle: handle)
        reconnectHandle = nil
        if result?.cancelled == true {
            reconnectPhase = .idle
            reconnectSubject = nil
            flash("Sign-in cancelled")
            return nil
        }
        return .some(result)
    }

    /// Why a login that changed nothing ended as it did.
    private func loginFailure(_ result: ProcessResult?, unchanged: String) -> String {
        let output = (result?.errorOutput ?? "") + "\n" + (result?.output ?? "")
        return Reconnect.failureReason(output)
            ?? (result?.timedOut == true ? "no sign-in arrived in time"
                : result?.status == 0 ? unchanged
                : result == nil ? "the login command could not be started" : "the login command failed")
    }

    /// The browser took the focus and the popover closed, so a login's result also goes out as a notification.
    private func announce(_ title: String, _ body: String, signIn: String? = nil) {
        guard notificationsOn, !readOnly, !body.isEmpty else { return }
        notifier.post([Notice(title: title, body: body, signIn: signIn)])
    }

    /// Sign in again by running the holder's own login command. TeamClaude takes the new tokens with a reload,
    /// not a restart. The login renews the account the browser is signed in to, so the result is read from
    /// what changed, not from what was asked.
    func reconnect(_ signIn: SignIn) async {
        if refusedInDemo() { return }
        guard reconnectPhase != .waiting, !setupPhase.busy, !signIn.manual else { return }
        if signIn.holder == .google {
            await reconnectGoogle(signIn)
            return
        }
        let adding = signIn == Self.newAccount || signIn == Self.newCodexAccount
        let providerName = signIn.holder == .teamclaudeCodex ? "Codex" : "Claude"
        // A proxy that is down for want of an account has nothing to compare: its config says what was added.
        if adding, !proxy.up {
            await addFirstAccount(signIn, providerName: providerName)
            return
        }
        let label = adding ? "\(providerName) account" : signInLabel(signIn)
        guard let executable = signIn.holder == .codex ? Codex.locate(configured: config.codex) : teamclaudePath else {
            reconnectSubject = signIn.id
            reconnectPhase = .failed("The Codex CLI was not found. Set \"codex\" in the config.")
            return
        }
        let before = signIns
        guard let result = await runLogin(signIn, executable: executable) else { return }
        let succeeded = result?.status == 0
        // TeamClaude's Codex login saves the sign-in without telling the running proxy, so this app does.
        if succeeded, signIn.holder == .teamclaudeCodex, proxy.up {
            let result = await reloadCodexLogin(on: proxy)
            codexReloadPending = result != .ok
            if result != .ok {
                proxyAuthRequired = result == .authRequired
                let message = proxyAuthRequired
                    ? "Sign-in saved. Set the proxy key in Sources to reload TeamClaude."
                    : "Sign-in saved. TeamClaude could not reload. Retry the reload in Sources."
                reconnectPhase = .failed(message)
                announce(label, message)
                onChange?()
                return
            }
        }
        // A refresh already under way read the old state; wait for it, then read again.
        while refreshing { try? await Task.sleep(for: .milliseconds(100)) }
        await refresh(force: true)

        switch Reconnect.outcome(target: signIn, before: before, after: signIns, succeeded: succeeded) {
        case .renewed(let until):
            reconnectPhase = .done("Signed in again." + (until.map { " Good until \(Format.day($0))." } ?? ""))
        case .renewedOther(let names) where adding:
            reconnectPhase = .done("Added \(names.joined(separator: ", ")).")
        case .renewedOther(let names):
            let who = names.map { identity($0).label == $0 ? $0 : "\(identity($0).label) (\($0))" }.joined(separator: ", ")
            let wanted = signInIdentity(signIn).map { " as \($0)" } ?? ""
            reconnectPhase = .failed("The browser was signed in to another account, so the sign-in went to \(who). "
                + "Sign in to \(signInSite(signIn))\(wanted) and reconnect again.")
        case .unchanged:
            let unchanged = adding ? "the login finished, but no account appeared"
                : "the login finished, but this sign-in did not change"
            reconnectPhase = .failed("Not \(adding ? "added" : "renewed"): \(loginFailure(result, unchanged: unchanged)).")
        }
        switch reconnectPhase {
        case .done(let text), .failed(let text): announce(label, text, signIn: signIn.id)
        default: break
        }
        // A first account shows as its own row, so its result needs no banner.
        if adding, case .done(let text) = reconnectPhase {
            reconnectPhase = .idle
            reconnectSubject = nil
            flash(text)
        }
        onChange?()
    }

    /// Sign in with Google through `agy acp --stdio`, which opens the default browser with a localhost
    /// callback so no authorization code has to be copied back.
    private func reconnectGoogle(_ signIn: SignIn) async {
        let label = signInLabel(signIn)
        guard let executable = GoogleAI.locate(configured: config.agy) else {
            reconnectSubject = signIn.id
            reconnectPhase = .failed("The Antigravity CLI was not found. Set \"agy\" in the config.")
            return
        }
        let before = signIns
        let handle = ProcessHandle()
        reconnectHandle = handle
        reconnectSubject = signIn.id
        reconnectPhase = .waiting
        let outcome = await GoogleAI.signIn(agy: executable, environment: toolEnvironment,
                                            timeout: Self.loginTimeout, handle: handle)
        reconnectHandle = nil
        if outcome == .cancelled {
            reconnectPhase = .idle
            reconnectSubject = nil
            flash("Sign-in cancelled")
            return
        }
        while refreshing { try? await Task.sleep(for: .milliseconds(100)) }
        await refresh(force: true)

        switch Reconnect.outcome(target: signIn, before: before, after: signIns, succeeded: outcome == .succeeded) {
        case .renewed:
            reconnectPhase = .done(signIn.failure?.code == "signed_out" ? "Signed in." : "Signed in again.")
        case .renewedOther(let names):
            reconnectPhase = .done("Signed in (\(names.joined(separator: ", "))).")
        case .unchanged:
            let reason: String
            if case .failed(let message) = outcome { reason = message }
            else { reason = "the sign-in finished, but the CLI still reports no login" }
            let verb = signIn.failure?.code == "signed_out" ? "signed in" : "renewed"
            reconnectPhase = .failed("Not \(verb): \(reason).")
        }
        switch reconnectPhase {
        case .done(let text), .failed(let text): announce(label, text, signIn: signIn.id)
        default: break
        }
        onChange?()
    }

    /// The first account of a TeamClaude whose proxy is not up: the login saves it to the config, and only
    /// then can the proxy start.
    private func addFirstAccount(_ signIn: SignIn, providerName: String) async {
        guard let result = await runLogin(signIn, executable: teamclaudePath) else { return }
        readTeamClaude()
        let count: Int? = TeamClaudeInstall.hasConfigFile() ? nil : 0
        storedAccounts = count
        // Where a config file exists, a login that ended well is taken at its word.
        guard count ?? (result?.status == 0 ? 1 : 0) > 0 else {
            let reason = loginFailure(result, unchanged: "the login finished, but no account was saved")
            reconnectPhase = .failed("Not added: \(reason).")
            announce("\(providerName) account", "Not added: \(reason).")
            onChange?()
            return
        }
        reconnectPhase = .idle
        reconnectSubject = nil
        do {
            try await startProxyService()
            setupPhase = .idle
            flash("Account added. TeamClaude is running.")
            announce("Runout Bar", "The \(providerName) account was added and TeamClaude is running. It starts at login.")
        } catch {
            setupPhase = .failed(error.localizedDescription)
            announce("Runout Bar", "The \(providerName) account was added. \(error.localizedDescription)")
        }
        onChange?()
    }

    /// TeamClaude's own login gives up after two minutes; Codex states no limit.
    static let loginTimeout: TimeInterval = 300

    /// A reconnect state for snapshot rendering.
    func showReconnectForSnapshot(_ subject: String?, _ phase: ReconnectPhase) {
        guard readOnly else { return }
        reconnectSubject = subject
        reconnectPhase = phase
    }

    // MARK: - TeamClaude install

    var teamClaudeFound: Bool { if case .found = teamClaude { return true } else { return false } }

    /// The CLI to run: where it was found, or where the config says it goes.
    var teamclaudePath: String {
        if case .found(let path) = teamClaude, !path.isEmpty { return path }
        return AppConfig.expand(config.teamclaude)
    }

    /// Command name to display in copyable hints (`teamrouter` or `teamclaude`).
    var cliCommandName: String {
        (teamclaudePath as NSString).lastPathComponent == "teamrouter" ? "teamrouter" : "teamclaude"
    }

    /// The environment TeamClaude and npm run in: their scripts start with `env node`.
    var toolEnvironment: [String: String] { Shell.environment(first: nodeFolders) }

    /// Set once TeamClaude was on this Mac, or this app started to install it. From then on a missing
    /// TeamClaude was removed by someone, and stays removed until they click Install.
    private static let seenKey = "teamClaudeSeen"

    /// What the disk says about TeamClaude: its CLI, its LaunchAgent and its Node.
    private func readTeamClaude() {
        let finding = TeamClaudeInstall.find(config: config)
        if finding != teamClaude { teamClaude = finding }
        let agent = TeamClaudeInstall.installedLaunchAgent(configured: config.proxyService)
        if agent?.label != proxyServiceLabel { proxyServiceLabel = agent?.label }
        let service = agent != nil
        if service != proxyServiceInstalled { proxyServiceInstalled = service }
        nodeFolders = TeamClaudeInstall.nodeFolders(config: config, cli: teamclaudePath)
    }

    /// Know whether TeamClaude has no config yet while its proxy is down: without one it has no
    /// account and exits as it starts, so the next step is adding an account, not a restart.
    func readPool() async {
        guard !readOnly, !teamClaudeDisabled, teamClaudeFound, !proxy.up, !setupPhase.busy else { return }
        let count: Int? = TeamClaudeInstall.hasConfigFile() ? nil : 0
        if count != storedAccounts {
            storedAccounts = count
            onChange?()
        }
    }

    /// Look for TeamClaude, and install it without asking on a Mac that shows no sign of it.
    func checkTeamClaude() async {
        guard !readOnly, !setupPhase.busy else { return }
        readTeamClaude()
        guard case .missing(let traces) = teamClaude else {
            if teamClaudeFound, !defaults.bool(forKey: Self.seenKey) { defaults.set(true, forKey: Self.seenKey) }
            if setupBlocker != nil { setupBlocker = nil }
            if proxyElsewhere { proxyElsewhere = false }
            return
        }
        // A proxy that answers, or a dashboard on another machine, runs from somewhere this app cannot see,
        // such as a container. Installing a second copy beside it is not this app's call.
        var elsewhere = TeamClaudeInstall.localEndpoint(dashboard: config.dashboard) == nil
        if !elsewhere { elsewhere = await TeamClaudeInstall.proxyAnswers(dashboard: config.dashboard) }
        if elsewhere != proxyElsewhere { proxyElsewhere = elsewhere }
        // Files of another copy, a failed attempt or a TeamClaude that was here before leave the choice to a click.
        guard !elsewhere, !traces, setupPhase == .idle, !defaults.bool(forKey: Self.seenKey) else { return }
        await installTeamClaude(automatic: true)
    }

    /// Install the latest release into its npm prefix and link the CLI. With accounts already in its config,
    /// TeamClaude then installs its own LaunchAgent, which starts the proxy now and at login; without one the
    /// proxy would exit as it starts, so that step waits for the first account.
    func installTeamClaude(automatic: Bool = false) async {
        if refusedInDemo() { return }
        guard !setupPhase.busy else { return }
        // Busy from here on, ahead of the first wait, so a second click or the minute's check starts no second run.
        setupPhase = .installing("Checking Node")
        let path = toolEnvironment["PATH"] ?? ""
        guard let npm = TeamClaudeInstall.locateTool("npm", configured: config.npm, path: path),
              let node = TeamClaudeInstall.locateTool("node", configured: config.node, path: path) else {
            setupPhase = .idle
            setupBlocker = "It needs Node.js \(TeamClaudeInstall.minimumNode) or later, and none was found. "
                + "Install Node, for example with: brew install node"
            onChange?()
            return
        }
        let version = (try? await Shell.run(node, ["--version"], timeout: 10))?.output ?? ""
        guard let major = TeamClaudeInstall.nodeMajor(version), major >= TeamClaudeInstall.minimumNode else {
            let found = version.trimmingCharacters(in: .whitespacesAndNewlines)
            setupPhase = .idle
            setupBlocker = "It needs Node.js \(TeamClaudeInstall.minimumNode) or later; \(node) is \(found.isEmpty ? "not answering" : found)."
            onChange?()
            return
        }
        setupBlocker = nil
        // npm runs with the Node that was just checked, wherever the two were found.
        let environment = Shell.environment(first: [node, npm].map { ($0 as NSString).deletingLastPathComponent })
        setupPhase = .installing("Reading the latest version")
        var installed: String?
        do {
            let pkg = TeamClaudeUpdates.legacyPackage
            let latest = try await TeamClaudeUpdates.latestVersion(package: pkg)
            let arguments = try TeamClaudeUpdates.installArguments(version: latest,
                                                                   installDir: config.teamclaudeInstallDir,
                                                                   package: pkg)
            // From here the Mac changes: an automatic install happens once.
            defaults.set(true, forKey: Self.seenKey)
            setupPhase = .installing("Installing TeamClaude \(latest) with npm")
            let result = try await Shell.run(npm, arguments, environment: environment, timeout: 300)
            guard result.status == 0 else { throw TeamClaudeInstall.InstallError.npmFailed(result.tail()) }
            try TeamClaudeInstall.link(cli: config.teamclaude, installDir: config.teamclaudeInstallDir)
            let routerTarget = TeamClaudeInstall.packagedCLI(installDir: config.teamclaudeInstallDir, prefer: "teamrouter")
            if config.teamclaude == "~/.local/bin/teamclaude",
               FileManager.default.isExecutableFile(atPath: routerTarget),
               (routerTarget as NSString).lastPathComponent == "teamrouter" {
                try? TeamClaudeInstall.link(cli: "~/.local/bin/teamrouter", installDir: config.teamclaudeInstallDir)
            }
            readTeamClaude()
            guard teamClaudeFound else {
                throw TeamClaudeInstall.InstallError.npmFailed("the CLI is not at \(config.teamclaude)")
            }
            readInstalledVersion()
            installedTeamClaude = teamClaudeOnDisk
            installed = latest
            let count: Int? = TeamClaudeInstall.hasConfigFile() ? nil : 0
            storedAccounts = count
            // An empty pool gets its account first: the Add Account step starts the proxy.
            if count != 0 { try await startProxyService() }
            setupPhase = .idle
            flash("TeamClaude \(latest) installed")
        } catch {
            setupPhase = .failed(error.localizedDescription)
        }
        // An automatic install runs with the popover closed, so its result goes out as a notification.
        if automatic {
            if case .failed(let reason) = setupPhase {
                announce("Runout Bar", installed == nil ? "TeamClaude was not installed: \(reason)"
                    : "TeamClaude \(installed ?? "") was installed. \(reason)")
            } else if let installed {
                announce("Runout Bar", needsAccount
                    ? "TeamClaude \(installed) was installed. Open Runout Bar to add a Claude account."
                    : "TeamClaude \(installed) was installed and starts at login.")
            }
        }
        onChange?()
    }

    /// Give an installed TeamClaude its LaunchAgent, for a copy that was only ever started by hand.
    func installProxyService() async {
        if refusedInDemo() { return }
        // `service install` reloads the LaunchAgent, which would restart a proxy that runs.
        guard !setupPhase.busy, teamClaudeFound, !proxy.up else { return }
        do {
            try await startProxyService()
            setupPhase = .idle
            flash("TeamClaude starts at login")
        } catch {
            setupPhase = .failed(error.localizedDescription)
        }
        onChange?()
    }

    /// Another try at a setup step that failed.
    func retrySetup() async {
        guard teamClaudeFound else {
            await installTeamClaude()
            return
        }
        guard !setupPhase.busy else { return }
        setupPhase = .idle
        if proxy.up || needsAccount { return }
        if proxyServiceInstalled { await restartProxy() } else { await installProxyService() }
        if !proxy.up, setupPhase == .idle { setupPhase = .failed(TeamClaudeInstall.InstallError.notStarted.localizedDescription) }
        onChange?()
    }

    /// Get a stopped proxy running: `teamclaude service install` writes and loads the LaunchAgent where there
    /// is none, and one that is in place starts the proxy again by itself. Then wait for the proxy to answer.
    private func startProxyService() async throws {
        // A proxy that runs already, started by hand or from elsewhere, is left as it is.
        while refreshing { try? await Task.sleep(for: .milliseconds(100)) }
        await refresh()
        if proxy.up { return }
        if !proxyServiceInstalled {
            setupPhase = .installing("Setting the proxy to start at login")
            let result = try await Shell.run(teamclaudePath, TeamClaudeInstall.serviceArguments,
                                             environment: toolEnvironment, timeout: 90)
            guard result.status == 0 else { throw TeamClaudeInstall.InstallError.serviceFailed(result.tail()) }
            proxyServiceInstalled = true
        }
        setupPhase = .installing("Starting the proxy")
        // The proxy was never up, so its first answer is no recovery to announce.
        proxyRestarting = true
        defer { proxyRestarting = false }
        let deadline = Date().addingTimeInterval(Self.proxyStartWait)
        repeat {
            await refresh()
            if proxy.up { return }
            try? await Task.sleep(for: .seconds(2))
        } while Date() < deadline
        throw TeamClaudeInstall.InstallError.notStarted
    }

    /// launchd starts a proxy that exited again after ten seconds, so this covers a few starts.
    static let proxyStartWait: TimeInterval = 45

    func addAccount() async { await reconnect(Self.newAccount) }

    /// An account right after a banked reset, for snapshot rendering: its weekly window is low again and
    /// its session window has filled since.
    func showResetSpentForSnapshot() {
        guard readOnly, let index = accounts.firstIndex(where: { $0.provider == .claude && $0.window("5h") != nil })
        else { return }
        for at in accounts[index].windows.indices {
            let window = accounts[index].windows[at]
            accounts[index].windows[at].used = window.id == "5h" ? proxy.threshold : window.isWeekly ? 17 : window.used
            if window.id == "5h" { accounts[index].windows[at].resetsAt = now.addingTimeInterval(3 * 3600 + 120) }
            accounts[index].windows[at].forecast = nil
        }
        accounts[index].unavailable = "quota"
        accounts[index].sessions = 0
    }

    /// A billing extra-usage state for snapshot rendering: every Claude account is full and one serves on credits.
    func showExtraUsageBillingForSnapshot() {
        guard readOnly else { return }
        var billedIndex: Int?
        for idx in accounts.indices where accounts[idx].provider == .claude && !accounts[idx].isApiKey {
            for w in accounts[idx].windows.indices where accounts[idx].windows[w].isWeekly {
                accounts[idx].windows[w].used = accounts[idx].extraUsageInfo?.allowed == true ? 104 : 98
            }
            accounts[idx].unavailable = "quota"
            accounts[idx].routing = false
            accounts[idx].sessions = 0
            if accounts[idx].extraUsageInfo?.allowed == true, billedIndex == nil {
                billedIndex = idx
            }
        }
        if let idx = billedIndex {
            accounts[idx].routing = true
            accounts[idx].sessions = 3
            accounts[idx].extraUsageInfo?.active = true
            accounts[idx].extraUsageInfo?.usedMinor = 1_840
            accounts[idx].extraUsageInfo?.fallbackTier = "paid"
            accounts[idx].spend = accounts[idx].extraUsageInfo?.spendSummary
        }
    }

    func showDirectCodexForSnapshot() {
        guard readOnly, demo else { return }
        accounts = DemoData.accounts(now: now, pooled: false)
        proxy = DemoData.proxy(now: now, pooled: false)
        codexRouting = .direct
    }

    /// A setup state for snapshot rendering. An empty proxy has no route yet.
    func showSetupForSnapshot(_ finding: TeamClaudeInstall.Finding, _ phase: SetupPhase, blocker: String? = nil,
                              noAccounts: Bool = false, elsewhere: Bool = false) {
        guard readOnly else { return }
        teamClaude = finding
        setupPhase = phase
        setupBlocker = blocker
        proxyElsewhere = elsewhere
        storedAccounts = noAccounts ? 0 : nil
        if noAccounts {
            accounts.removeAll(where: \.usesTeamClaude)
            // A proxy with an empty pool is not running.
            proxy = .down("No accounts configured.")
        }
        if case .missing = finding { proxy = .down("TeamClaude is not installed") }
    }

    /// A signed-out Google AI state for snapshot rendering.
    func showGoogleSignedOutForSnapshot() {
        guard readOnly else { return }
        accounts.removeAll { $0.provider == .google }
        accounts += GoogleAI.merge(
            .failure(GoogleAI.ReadError("The Antigravity CLI is not signed in", signedOut: true)), last: [])
        accounts = config.ordered(accounts)
    }

    private func kickstartProxy() async throws {
        let label = proxyServiceLabel ?? config.proxyService
        let target = "gui/\(getuid())/\(label)"
        let result = try await Shell.run("/bin/launchctl", ["kickstart", "-k", target], timeout: 20)
        guard result.status == 0 else { throw TeamClaudeUpdates.UpdateError.restartFailed(result.tail(2)) }
    }

    func restartProxy() async {
        _ = await performRestartProxy()
    }

    func performRestartProxy() async -> ActionResponse {
        if refusedInDemo() { return ActionResponse(ok: false, message: "Demo mode is active") }
        proxyRestarting = true
        defer { proxyRestarting = false }
        var kickstartError: String?
        do {
            try await kickstartProxy()
            flash("Proxy restarted")
        } catch {
            kickstartError = error.localizedDescription
            flash(error.localizedDescription)
        }
        // Let it bind before reading status; a few tries cover a slow start.
        for _ in 0..<5 {
            try? await Task.sleep(for: .seconds(2))
            await refresh(force: true)
            if proxy.up { break }
        }
        if let kickstartError {
            return ActionResponse(ok: false, message: kickstartError, snapshot: makeCompanionSnapshot())
        }
        return ActionResponse(
            ok: proxy.up,
            message: proxy.up ? "Proxy restarted" : "Restart requested; proxy still starting",
            snapshot: makeCompanionSnapshot()
        )
    }

    func checkForUpdates(force: Bool) async {
        guard !teamClaudeDisabled else { return }
        if demo {
            latestTeamClaude = "1.1.35"  // one release ahead, so the update card shows
            updateCheckedAt = Date()
            onChange?()
            return
        }
        if !force, Date() < nextUpdateCheck { return }
        if force { updatePhase = .checking }
        readTeamClaude()
        readInstalledVersion()
        do {
            latestTeamClaude = try await TeamClaudeUpdates.latestVersion(package: teamClaudePackage)
            updateError = nil
            nextUpdateCheck = Date().addingTimeInterval(6 * 3600)
        } catch {
            updateError = error.localizedDescription
            nextUpdateCheck = Date().addingTimeInterval(15 * 60)  // offline at login, registry hiccup
        }
        updateCheckedAt = Date()
        readInstalledVersion()
        installedTeamClaude = teamClaudeOnDisk ?? proxy.version
        if force { updatePhase = .idle }
        evaluateAlerts()
        onChange?()
    }

    /// Install the latest release into the proxy's npm prefix, restart the
    /// LaunchAgent, and wait for the proxy to report the new version.
    func updateTeamClaude() async {
        updateArmed = false
        if refusedInDemo() { return }
        guard let latest = latestTeamClaude else { return }
        updatePhase = .installing
        let targetPackage = teamClaudePackage
        do {
            let arguments = try TeamClaudeUpdates.installArguments(version: latest,
                                                                   installDir: config.teamclaudeInstallDir,
                                                                   package: targetPackage)
            let environment = toolEnvironment
            // npm is looked for as the first install does, so a Mac that could install can also update.
            guard let npm = TeamClaudeInstall.locateTool("npm", configured: config.npm, path: environment["PATH"] ?? "") else {
                throw TeamClaudeUpdates.UpdateError.installFailed("npm was not found. Set \"npm\" in the config.")
            }
            let result = try await Shell.run(npm, arguments, environment: environment, timeout: 300)
            guard result.status == 0 else { throw TeamClaudeUpdates.UpdateError.installFailed(result.tail()) }
            try? TeamClaudeInstall.link(cli: config.teamclaude, installDir: config.teamclaudeInstallDir)
            let routerTarget = TeamClaudeInstall.packagedCLI(installDir: config.teamclaudeInstallDir, prefer: "teamrouter")
            if config.teamclaude == "~/.local/bin/teamclaude",
               FileManager.default.isExecutableFile(atPath: routerTarget),
               (routerTarget as NSString).lastPathComponent == "teamrouter" {
                try? TeamClaudeInstall.link(cli: "~/.local/bin/teamrouter", installDir: config.teamclaudeInstallDir)
            }
            readTeamClaude()
            readInstalledVersion()
            guard let disk = teamClaudeOnDisk, disk == latest || SemVer.isNewer(disk, than: latest) else {
                throw TeamClaudeUpdates.UpdateError.installFailed("package.json still reports \(teamClaudeOnDisk ?? "nothing")")
            }
            installedTeamClaude = disk
            updatePhase = .restarting
            proxyRestarting = true
            defer { proxyRestarting = false }
            try await kickstartProxy()
            for _ in 0..<15 {
                try? await Task.sleep(for: .seconds(2))
                await refresh(force: true)
                if proxy.up, let running = proxy.version,
                   running == disk || SemVer.isNewer(running, than: latest) { break }
            }
            updatePhase = proxy.up && proxy.version.map({ $0 == disk || SemVer.isNewer($0, than: latest) }) == true
                ? .done(proxy.version ?? disk)
                : .failed("Installed \(disk), but the proxy reports \(proxy.up ? proxy.version ?? "no version" : "not running")")
        } catch {
            updatePhase = .failed(error.localizedDescription)
        }
        onChange?()
    }

    func openLog() {
        if refusedInDemo() { return }
        let console = URL(fileURLWithPath: "/System/Applications/Utilities/Console.app")
        NSWorkspace.shared.open([URL(fileURLWithPath: resolvedProxyLogPath())], withApplicationAt: console,
                                configuration: NSWorkspace.OpenConfiguration())
    }

    private func resolvedProxyLogPath() -> String {
        let fm = FileManager.default
        let configured = AppConfig.expand(config.proxyLog)
        if config.proxyLog != AppConfig().proxyLog || fm.fileExists(atPath: configured) {
            return configured
        }
        if let agent = TeamClaudeInstall.installedLaunchAgent(configured: config.proxyService),
           let data = try? Data(contentsOf: agent.url),
           let plistLog = TeamClaudeInstall.launchAgentLogPath(data),
           fm.fileExists(atPath: plistLog) {
            return plistLog
        }
        let routerLog = AppConfig.expand("~/Library/Logs/teamrouter.log")
        return fm.fileExists(atPath: routerLog) ? routerLog : configured
    }

    func openDashboard() {
        if refusedInDemo() { return }
        if let url = URL(string: config.dashboard) { NSWorkspace.shared.open(url) }
    }

    /// Open the config file, writing a starter one from the current accounts first.
    func openConfig() {
        if refusedInDemo() { return }
        let url = AppConfig.defaultURL
        if !FileManager.default.fileExists(atPath: url.path) {
            var starter: [String: Any] = [:]
            var styles: [String: Any] = [:]
            for account in accounts {
                let identity = identity(account.id)
                var style: [String: Any] = ["letter": identity.letter, "label": identity.label,
                                            "symbol": identity.symbol, "color": identity.color]
                if account.provider == .claude { style["noFiveHourLimit"] = account.sessionNote == .noLimit }
                styles[account.id] = style
            }
            starter["accounts"] = styles
            starter["order"] = accounts.map(\.id)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONSerialization.data(withJSONObject: starter, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: url)
            }
        }
        NSWorkspace.shared.open(url)
    }
}
