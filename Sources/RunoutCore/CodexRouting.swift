import Foundation

/// Reconcile the default for new Codex sessions with a confirmed TeamClaude account list.
/// A failed status read is not an empty pool. Running sessions keep their own provider.
public struct CodexRouting {
    public enum State: Equatable, Sendable {
        case direct, pooled, external, offline
        case attention(String)
    }

    /// Save before either config changes. The fingerprint identifies the key we can revoke
    /// without keeping another copy in the receipt, UI, history or companion snapshots.
    private struct Receipt: Codable {
        enum Phase: String, Codable { case preparing, installed, removing }

        let codexFile: String
        let explicitOpenAI: Bool
        let endpoint: String
        let proxyFile: String?
        let fingerprint: String?
        var phase: Phase
    }

    private let cli: String
    private let environment: [String: String]
    private let receiptURL: URL

    private static let changed = State.attention("The Codex provider was edited. Runout Bar left it unchanged.")
    private static let needLocal = State.attention("Automatic routing needs a local TeamClaude proxy.")

    public static func synchronize(config: AppConfig, proxy: ProxySnapshot, automatic: Bool,
                                   environment: [String: String], supportDir: URL) async -> State {
        let enabled = automatic && !config.codexDisabled && !config.teamClaudeDisabled
        if enabled && !proxy.up { return .offline }
        let wantsPool = enabled && proxy.codexSignIns.count > 1
        let url = supportDir.appendingPathComponent("codex-routing.json")
        let hasReceipt = FileManager.default.fileExists(atPath: url.path)
        guard wantsPool || hasReceipt else { return .direct }
        guard let cli = Codex.locate(configured: config.codexDisabled ? nil : config.codex) else {
            return .attention("Install the Codex CLI to manage automatic routing.")
        }
        let router = Self(cli: cli, environment: environment, receiptURL: url)
        do {
            let receipt = hasReceipt ? try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: url)) : nil
            let local = LocalTeamClaudeProxy(dashboard: config.dashboard, port: proxy.port, environment: environment)
            defer { local?.session.invalidateAndCancel() }
            if wantsPool && local == nil { return needLocal }
            var settings = try await router.read()
            if let receipt {
                guard receipt.codexFile == settings.file else { return changed }
                if settings.hasEntry && !settings.matches(endpoint: receipt.endpoint, fingerprint: receipt.fingerprint) {
                    return changed
                }
                if wantsPool, receipt.phase == .installed, !settings.isSelected || !settings.hasEntry { return changed }
                if wantsPool, let local, receipt.phase != .removing, settings.isSelected,
                   receipt.endpoint == local.endpoint {
                    // A previously open loopback proxy may now require a scoped key.
                    let needsKey = receipt.fingerprint == nil ? try await local.access() == .keyRequired : false
                    if !needsKey {
                        try await router.verify(settings, receipt: receipt, local: local)
                        if receipt.phase != .installed { try router.save(receipt, phase: .installed) }
                        CodexThreadProviderSync.migrate(codexConfigFile: settings.file,
                                                        from: CodexThreadProviderSync.openAIProvider,
                                                        to: CodexProviderSettings.providerID)
                        return .pooled
                    }
                }
                // A shrink, opt-out, port change or interrupted edit. Never reuse an old user-layer version.
                try await router.restore(settings, receipt: receipt, local: local)
                if wantsPool { settings = try await router.read() }
            }
            guard wantsPool, let local else { return .direct }
            return try await router.activate(settings, proxy: proxy, local: local)
        } catch is TeamClaudeClientKey.Failure {
            return .attention("Check the local TeamClaude config and its runout-bar-codex client key.")
        } catch LocalTeamClaudeProxy.Failure.reload {
            return .attention("TeamClaude could not reload its client keys. Refresh to retry.")
        } catch is LocalTeamClaudeProxy.Failure {
            return .attention("Could not verify the local TeamClaude proxy. Check its port and refresh.")
        } catch let failure as Problem {
            return .attention(failure.message)
        } catch {
            // CLI errors may contain settings or request data. Never present or persist them.
            return .attention("Could not verify Codex settings. Check the CLI and refresh to retry.")
        }
    }

    /// A disk count is a reason to reload, never authority to activate or tear down a route.
    public static func needsAccountReload(config: AppConfig, proxy: ProxySnapshot, environment: [String: String]) -> Bool {
        guard proxy.up, !config.teamClaudeDisabled, !config.codexDisabled,
              let local = LocalTeamClaudeProxy(dashboard: config.dashboard, port: proxy.port, environment: environment)
        else { return false }
        defer { local.session.invalidateAndCancel() }
        guard let saved = try? local.clientFile().subscriptionCount() else { return false }
        let live = proxy.codexSignIns.count
        return max(saved, live) > 1 && saved != live
    }

    /// TeamClaude's Codex login writes its config without refreshing the running proxy.
    /// Automatic setup can reload the same local proxy without saving an admin key in Runout Bar.
    public static func reloadAfterLogin(config: AppConfig, proxy: ProxySnapshot, automatic: Bool,
                                        apiKey: String?, environment: [String: String]) async -> TeamClaudePool.ReloadResult {
        guard automatic, proxy.up, apiKey == nil,
              let local = LocalTeamClaudeProxy(dashboard: config.dashboard, port: proxy.port, environment: environment)
        else { return await TeamClaudePool.reloadStatus(dashboard: config.dashboard, port: proxy.port, apiKey: apiKey) }
        defer { local.session.invalidateAndCancel() }
        do {
            let file = try await local.access() == .keyRequired ? try local.clientFile() : nil
            try await local.reload(file: file)
            return .ok
        } catch is ProxyKeyStore.ImportError {
            return .authRequired
        } catch is TeamClaudeClientKey.Failure {
            return .authRequired
        } catch {
            return .failed("Could not reload TeamClaude.")
        }
    }

    /// True when the running proxy reports a name collision involving a Codex account.
    public static func hasCodexNameCollision(accounts: [AccountSnapshot], proxy: ProxySnapshot) -> Bool {
        guard !proxy.codexSignIns.isEmpty, accounts.contains(where: \.ambiguousRoute) else { return false }
        func normalized(_ name: String) -> String {
            name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        var codexNames: Set<String> = []
        for signIn in proxy.codexSignIns {
            let key = normalized(signIn.account)
            guard !key.isEmpty else { continue }
            if !codexNames.insert(key).inserted { return true }
        }
        return accounts.contains { $0.provider == .claude && codexNames.contains(normalized($0.id)) }
            || accounts.contains { $0.isPooledCodex && $0.ambiguousRoute }
    }

    /// Rename colliding local Codex entries (`<name> (Codex)`) and reload the local proxy so
    /// manual switching and banked resets work unambiguously for both Claude and Codex accounts.
    public static func disambiguateAccountNames(config: AppConfig, proxy: ProxySnapshot,
                                                accounts: [AccountSnapshot], automatic: Bool,
                                                environment: [String: String]) async -> Bool {
        guard automatic, proxy.up, !config.teamClaudeDisabled, !config.codexDisabled,
              hasCodexNameCollision(accounts: accounts, proxy: proxy),
              let local = LocalTeamClaudeProxy(dashboard: config.dashboard, port: proxy.port, environment: environment)
        else { return false }
        defer { local.session.invalidateAndCancel() }
        do {
            let file = try local.clientFile()
            _ = try file.disambiguateCodexNames()
            let needsKey = try await local.access() == .keyRequired
            try await local.reload(file: needsKey ? file : nil)
            return true
        } catch {
            return false
        }
    }

    private func read() async throws -> CodexProviderSettings {
        try await CodexProviderSettings.read(cli: cli, environment: environment)
    }

    private func activate(_ settings: CodexProviderSettings, proxy: ProxySnapshot,
                          local: LocalTeamClaudeProxy) async throws -> State {
        if settings.alreadyRoutes(to: local.endpoint) { return .external }
        guard settings.canInstall else {
            return .attention("Codex already has a custom provider or endpoint. Its settings were left unchanged.")
        }
        guard !settings.linkedFile else {
            return .attention("Codex config.toml is a symbolic link. Automatic routing left it unchanged.")
        }
        var file: TeamClaudeClientKey?
        var key: String?
        if try await local.access() == .keyRequired {
            guard let version = proxy.version, !SemVer.isNewer("1.1.34", than: version) else {
                return .attention("Update TeamClaude to 1.1.34 or later for inference-only client keys.")
            }
            file = try local.clientFile()
            key = TeamClaudeClientKey.generate()
        }
        let receipt = Receipt(codexFile: settings.file, explicitOpenAI: settings.hadExplicitProvider,
                              endpoint: local.endpoint, proxyFile: file?.file.path,
                              fingerprint: key.map(TeamClaudeClientKey.fingerprint), phase: .preparing)
        try save(receipt, phase: .preparing)
        if let file, let key {
            do {
                try file.install(key)
            } catch {
                try SecureFileStore.remove(at: receiptURL)
                throw error
            }
            do {
                try await local.reload(file: file)
                guard try await local.access(key: key) == .inferenceOnly else { throw Problem.scope }
            } catch {
                try await restore(settings, receipt: receipt, local: local)
                throw error
            }
        }
        do {
            try await CodexProviderSettings.write(settings.installParams(endpoint: local.endpoint, key: key),
                                                   cli: cli, environment: environment)
            let updated = try await read()
            try await verify(updated, receipt: receipt, local: local)
        } catch {
            // A rejected version means the user's config may have changed. Re-read before undoing
            // anything. If it cannot be read, the pending receipt makes the next refresh retry safely.
            if let fresh = try? await read(), fresh.file == receipt.codexFile {
                try await restore(fresh, receipt: receipt, local: local)
            }
            throw error
        }
        try save(receipt, phase: .installed)
        CodexThreadProviderSync.migrate(codexConfigFile: settings.file,
                                        from: CodexThreadProviderSync.openAIProvider,
                                        to: CodexProviderSettings.providerID)
        return .pooled
    }

    private func verify(_ settings: CodexProviderSettings, receipt: Receipt,
                        local: LocalTeamClaudeProxy) async throws {
        guard settings.usesInstalledRoute(to: receipt.endpoint), settings.file == receipt.codexFile,
              settings.matches(endpoint: receipt.endpoint, fingerprint: receipt.fingerprint) else {
            throw Problem("Codex did not select the Runout Bar provider. Check your Codex settings.")
        }
        if receipt.fingerprint != nil {
            let attributes = try FileManager.default.attributesOfItem(atPath: settings.file)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let permissions = attributes[.posixPermissions] as? Int, permissions & 0o077 == 0 else {
                throw Problem("Codex settings must be private. Restrict config.toml to your user and refresh.")
            }
            guard try await local.access(key: settings.clientKey) == .inferenceOnly else { throw Problem.scope }
        }
    }

    private func save(_ receipt: Receipt, phase: Receipt.Phase) throws {
        var next = receipt
        next.phase = phase
        try SecureFileStore.writeAtomic(JSONEncoder().encode(next), to: receiptURL)
    }

    private func restore(_ settings: CodexProviderSettings, receipt: Receipt,
                         local: LocalTeamClaudeProxy?) async throws {
        if settings.hasEntry && !settings.matches(endpoint: receipt.endpoint, fingerprint: receipt.fingerprint) {
            throw Problem("The Runout Bar provider was edited. Restore it before turning off pooling.")
        }
        try save(receipt, phase: .removing)
        if settings.hasEntry || settings.selected == CodexProviderSettings.providerID {
            guard !settings.linkedFile else { throw Problem("Restore the original Codex config.toml to finish cleanup.") }
            try await CodexProviderSettings.write(settings.restoreParams(explicit: receipt.explicitOpenAI),
                                                   cli: cli, environment: environment)
        }
        CodexThreadProviderSync.migrate(codexConfigFile: receipt.codexFile,
                                        from: CodexProviderSettings.providerID,
                                        to: CodexThreadProviderSync.openAIProvider)
        if let fingerprint = receipt.fingerprint {
            // On opt-out the status command may already be disabled. Only use the recorded local
            // endpoint for cleanup, and only with the same file and a matching current port.
            let fallback = local == nil ? LocalTeamClaudeProxy(dashboard: receipt.endpoint,
                port: URL(string: receipt.endpoint)?.port, environment: environment) : nil
            defer { fallback?.session.invalidateAndCancel() }
            guard let control = local ?? fallback else { throw LocalTeamClaudeProxy.Failure.unexpectedResponse }
            let file = try control.clientFile()
            guard file.file.path == receipt.proxyFile else { throw TeamClaudeClientKey.Failure.wrongProxy }
            try file.remove(fingerprint: fingerprint)
            do {
                let keyNeeded = try await control.access() == .keyRequired
                try await control.reload(file: keyNeeded ? file : nil)
            } catch let error as URLError where error.code == .cannotConnectToHost {
                // A stopped proxy will read the cleaned config on startup.
            }
        }
        try SecureFileStore.remove(at: receiptURL)
    }

    private struct Problem: Error {
        let message: String
        init(_ message: String) { self.message = message }
        static let scope = Self("TeamClaude did not confirm an inference-only key. Check the proxy and refresh.")
    }
}
