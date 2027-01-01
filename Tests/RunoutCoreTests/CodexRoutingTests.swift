import Foundation
import SQLite3
import Testing
@testable import RunoutCore

@Suite struct CodexRoutingTests {
    struct Home {
        let url: URL
        let proxyFile: URL
        let codexHome: URL
        var config: AppConfig
        var environment: [String: String] {
            ["HOME": url.path, "CODEX_HOME": codexHome.path, "TEAMROUTER_CONFIG": proxyFile.path,
             "PATH": "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin"]
        }

        init(port: Int = 3456, cli: String = "/unused") throws {
            url = FileManager.default.temporaryDirectory.appendingPathComponent("codex-pool-\(UUID())")
            proxyFile = url.appendingPathComponent("teamrouter.json")
            codexHome = url.appendingPathComponent(".codex")
            try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true)
            let data = Data("""
            {"proxy":{"port":\(port),"apiKey":"test-operator","trustLoopback":false,
                      "clientKeys":[{"name":"other","key":"synthetic"}]},
             "accounts":[{"provider":"codex","type":"oauth","name":"one","other":"preserve"},
                         {"provider":"codex","type":"oauth","name":"two"}],"future":true}
            """.utf8)
            try data.write(to: proxyFile)
            config = AppConfig()
            config.codex = cli
        }

        func remove() { try? FileManager.default.removeItem(at: url) }
        func proxyData() throws -> JSONValue { try JSONValue.parse(Data(contentsOf: proxyFile)) }
        var codexFile: URL { codexHome.appendingPathComponent("config.toml") }
        var receipt: URL { url.appendingPathComponent("codex-routing.json") }

        func changePort(to port: UInt16) throws {
            var config = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: proxyFile)) as? [String: Any])
            var proxy = try #require(config["proxy"] as? [String: Any])
            proxy["port"] = Int(port)
            config["proxy"] = proxy
            try JSONSerialization.data(withJSONObject: config).write(to: proxyFile)
        }

        func proxy(_ count: Int) -> ProxySnapshot {
            var result = ProxySnapshot()
            result.up = true
            result.port = (try? proxyData())?["proxy"]?["port"]?.int
            result.version = "1.1.34"
            result.codexSignIns = (0..<count).map { SignIn(holder: .teamclaudeCodex, account: "test-\($0)") }
            return result
        }

        func sync(_ snapshot: ProxySnapshot, enabled: Bool = true) async -> CodexRouting.State {
            await CodexRouting.synchronize(config: config, proxy: snapshot, automatic: enabled,
                                           environment: environment, supportDir: url)
        }

        /// A stand-in for the two Codex config methods. All files, including its user layer, live under this home.
        mutating func installCLI() throws {
            let file = url.appendingPathComponent("codex")
            try Data("""
            #!/usr/bin/env python3
            import json, os, sys
            from pathlib import Path
            path = Path(os.environ["CODEX_HOME"]) / "config.toml"
            for line in sys.stdin:
                msg = json.loads(line)
                if "id" not in msg: continue
                result = {}
                if msg["method"] == "config/read":
                    cfg = json.loads(path.read_text()) if path.exists() else {}
                    layer = {"name":{"type":"user","file":str(path)},"version":"test:1","config":cfg}
                    result = {"config":cfg,"layers":[layer]}
                if msg["method"] == "config/batchWrite":
                    assert msg["params"]["expectedVersion"] == "test:1"
                    if (path.parent / "reject-write").exists():
                        print(json.dumps({"id":msg["id"],"error":{"message":"version conflict"}}),flush=True)
                        continue
                    cfg = json.loads(path.read_text()) if path.exists() else {}
                    for edit in msg["params"]["edits"]:
                        obj = cfg
                        keys = edit["keyPath"].split(".")
                        for k in keys[:-1]: obj = obj.setdefault(k,{})
                        if edit["value"] is None: obj.pop(keys[-1],None)
                        else: obj[keys[-1]] = edit["value"]
                    path.touch(mode=0o600)
                    path.write_text(json.dumps(cfg))
                    result = {"status":"ok","filePath":str(path)}
                print(json.dumps({"id":msg["id"],"result":result}),flush=True)
            """.utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            config.codex = file.path
        }
    }

    @Test func clientKeyIsPrivateScopedAndReversible() throws {
        let home = try Home()
        defer { home.remove() }
        let original = try home.proxyData()
        let file = TeamClaudeClientKey(file: home.proxyFile, port: 3456)
        try file.install("synthetic-inference")
        try file.install("synthetic-inference")
        let edited = try home.proxyData()
        #expect(edited["accounts"] == original["accounts"])
        #expect(edited["future"]?.bool == true)
        #expect(edited["proxy"]?["trustLoopback"]?.bool == false)
        let clients = try #require(edited["proxy"]?["clientKeys"]?.array)
        #expect(clients.count == 2)
        #expect(clients.last?["scope"]?.string == "inference")
        #expect(clients.last?["key"]?.string == "synthetic-inference")
        let attrs = try FileManager.default.attributesOfItem(atPath: home.proxyFile.path)
        #expect(attrs[.posixPermissions] as? Int == 0o600)
        #expect(throws: Error.self) { try file.install("collision") }
        #expect(throws: Error.self) { try file.remove(fingerprint: "wrong") }
        #expect(try home.proxyData() == edited)
        try file.remove(fingerprint: TeamClaudeClientKey.fingerprint("synthetic-inference"))
        #expect(try home.proxyData() == original)
    }

    @Test func neverEditsABusyOrDifferentProxy() throws {
        let home = try Home()
        defer { home.remove() }
        let original = try Data(contentsOf: home.proxyFile)
        let wrong = TeamClaudeClientKey(file: home.proxyFile, port: 6789)
        #expect(throws: Error.self) { try wrong.install("synthetic") }
        let lock = home.proxyFile.appendingPathExtension("lock")
        try Data("busy".utf8).write(to: lock)
        let file = TeamClaudeClientKey(file: home.proxyFile, port: 3456)
        #expect(throws: Error.self) { try file.install("synthetic") }
        #expect(try Data(contentsOf: lock) == Data("busy".utf8))
        #expect(try Data(contentsOf: home.proxyFile) == original)
    }

    @Test func onlyChangeTheBaseUserProviderAndCheckItsVersion() throws {
        let config = try CodexProviderSettings(data: Data("""
        {"config":{"model_provider":"openai"},
         "layers":[{"name":{"type":"user","file":"/home/config.toml","profile":null},
                    "version":"sha256:example","config":{"model_provider":"openai","model":"test"}},
                   {"name":{"type":"system"},"version":"other","config":{}}]}
        """.utf8))
        #expect(config.canInstall)
        #expect(config.hadExplicitProvider)
        let endpoint = "http://127.0.0.1:4333/backend-api/codex"
        let params = config.installParams(endpoint: endpoint, key: "synthetic-inference")
        #expect(params["expectedVersion"] as? String == "sha256:example")
        let edits = try #require(params["edits"] as? [[String: Any]])
        #expect(edits.compactMap { $0["keyPath"] as? String } == ["model_provider", "model_providers.runout_teamclaude"])
        let provider = try #require(edits.last?["value"] as? [String: Any])
        #expect(provider["base_url"] as? String == endpoint)
        #expect(provider["wire_api"] as? String == "responses")
        #expect(provider["http_headers"] as? [String: String] == ["x-api-key":"synthetic-inference"])
        #expect(provider["requires_openai_auth"] as? Bool != true)
        let removed = try #require(config.restoreParams(explicit: false)["edits"] as? [[String: Any]])
        #expect(removed.allSatisfy { $0["value"] is NSNull })
    }

    @Test func customAndManagedProvidersAreNotReplaced() throws {
        for value in [#"{"model_provider":"custom"}"#,
                      #"{"model_providers":{"runout_teamclaude":{"name":"existing"}}}"#,
                      #"{"openai_base_url":"http://127.0.0.1:1234"}"#,
                      #"{"chatgpt_base_url":"https://example.com"}"#] {
            let config = try CodexProviderSettings(data: Data("""
            {"config":\(value),"layers":[{"name":{"type":"user","file":"/home/config.toml"},
             "config":\(value),"version":"version"}]}
            """.utf8))
            #expect(!config.canInstall)
        }
        #expect(throws: Error.self) {
            try CodexProviderSettings(data: Data(#"{"config":{},"layers":[]}"#.utf8))
        }
    }

    @Test func secondSubscriptionActivatesAndRemovingItRestoresDirect() async throws {
        let server = try await Self.protectedProxy()
        defer { server.stop() }
        var home = try Home(port: Int(server.port))
        defer { home.remove() }
        try home.installCLI()
        let before = try home.proxyData()
        let codex = home.codexHome.appendingPathComponent("config.toml")
        #expect(await home.sync(home.proxy(1)) == .direct)
        #expect(!FileManager.default.fileExists(atPath: codex.path))
        #expect(await home.sync(home.proxy(2)) == .pooled)
        let first = try Data(contentsOf: codex)
        let config = try JSONValue.parse(first)
        let client = try #require(try home.proxyData()["proxy"]?["clientKeys"]?.array?.last)
        #expect(config["model_provider"]?.string == "runout_teamclaude")
        let provider = try #require(config["model_providers"]?["runout_teamclaude"])
        #expect(provider["base_url"]?.string == "http://127.0.0.1:\(server.port)/backend-api/codex")
        #expect(provider["http_headers"]?["x-api-key"] == client["key"])
        #expect(!String(decoding: first, as: UTF8.self).contains("test-operator"))
        let receipt = try String(contentsOf: home.receipt, encoding: .utf8)
        let key = try #require(client["key"]?.string)
        #expect(!receipt.contains(key) && !receipt.contains("test-operator"))
        #expect(await home.sync(home.proxy(3)) == .pooled)
        #expect(await home.sync(.down("test outage")) == .offline)
        #expect(try Data(contentsOf: codex) == first)
        #expect(await home.sync(home.proxy(1)) == .direct)
        #expect(try home.proxyData() == before)
        let restored = try JSONValue.parse(Data(contentsOf: codex))
        #expect(restored["model_provider"] == nil)
        #expect(restored["model_providers"]?["runout_teamclaude"] == nil)
    }

    @Test func rejectedWriteRevokesTheUnusedKeyAndCanRetry() async throws {
        let server = try await Self.protectedProxy()
        defer { server.stop() }
        var home = try Home(port: Int(server.port))
        defer { home.remove() }
        try home.installCLI()
        let before = try home.proxyData()
        let flag = home.codexHome.appendingPathComponent("reject-write")
        try Data().write(to: flag)
        guard case .attention = await home.sync(home.proxy(2)) else {
            Issue.record("The rejected write should be reported")
            return
        }
        #expect(try home.proxyData() == before)
        #expect(!FileManager.default.fileExists(atPath: home.receipt.path))
        try FileManager.default.removeItem(at: flag)
        #expect(await home.sync(home.proxy(2)) == .pooled)
    }

    @Test func movingTheProxyUsesTheNewPortAndLeavesOneKey() async throws {
        let first = try await Self.protectedProxy()
        let second = try await Self.protectedProxy()
        defer { first.stop(); second.stop() }
        var home = try Home(port: Int(first.port))
        defer { home.remove() }
        try home.installCLI()
        try #require(await home.sync(home.proxy(2)) == .pooled)
        try home.changePort(to: second.port)
        #expect(await home.sync(home.proxy(2)) == .pooled)
        let config = try JSONValue.parse(Data(contentsOf: home.codexFile))
        let endpoint = config["model_providers"]?["runout_teamclaude"]?["base_url"]?.string
        #expect(endpoint == "http://127.0.0.1:\(second.port)/backend-api/codex")
        #expect(try home.proxyData()["proxy"]?["clientKeys"]?.array?.count == 2)
    }

    @Test func customSelectionAlwaysWinsAndOptOutOnlyCleansOwnedSettings() async throws {
        let server = try await Self.protectedProxy()
        defer { server.stop() }
        var home = try Home(port: Int(server.port))
        defer { home.remove() }
        try home.installCLI()
        let before = try home.proxyData()
        let personal = Data(#"{"model_provider":"custom","model":"user-choice"}"#.utf8)
        try personal.write(to: home.codexFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: home.codexFile.path)
        guard case .attention = await home.sync(home.proxy(2)) else {
            Issue.record("A custom default needs a clear notice")
            return
        }
        #expect(try Data(contentsOf: home.codexFile) == personal)
        #expect(try home.proxyData() == before)
        try Data(#"{"model":"user-choice"}"#.utf8).write(to: home.codexFile)
        try #require(await home.sync(home.proxy(2)) == .pooled)
        var settings = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: home.codexFile)) as? [String: Any])
        settings["model_provider"] = "custom"
        let edited = try JSONSerialization.data(withJSONObject: settings)
        try edited.write(to: home.codexFile)
        guard case .attention = await home.sync(home.proxy(2)) else {
            Issue.record("A user override should stop automatic edits")
            return
        }
        #expect(try Data(contentsOf: home.codexFile) == edited)
        #expect(await home.sync(home.proxy(2), enabled: false) == .direct)
        let restored = try JSONValue.parse(Data(contentsOf: home.codexFile))
        #expect(restored["model_provider"]?.string == "custom")
        #expect(restored["model"]?.string == "user-choice")
        #expect(restored["model_providers"]?["runout_teamclaude"] == nil)
        #expect(try home.proxyData() == before)
    }

    @Test func remoteAndUnsupportedProxiesNeverGetAKey() async throws {
        let server = try await Self.protectedProxy()
        defer { server.stop() }
        var home = try Home(port: Int(server.port))
        defer { home.remove() }
        try home.installCLI()
        let before = try Data(contentsOf: home.proxyFile)
        var proxy = home.proxy(2)
        proxy.version = "1.1.30"
        guard case .attention = await home.sync(proxy) else { Issue.record("Version gate missing"); return }
        home.config.dashboard = "https://example.com:\(server.port)/teamclaude/dashboard"
        guard case .attention = await home.sync(home.proxy(2)) else { Issue.record("Local check missing"); return }
        #expect(!FileManager.default.fileExists(atPath: home.codexFile.path))
        #expect(!FileManager.default.fileExists(atPath: home.receipt.path))
        #expect(try Data(contentsOf: home.proxyFile) == before)
    }

    @Test func externalLoginReloadsOnlyTheMatchingLocalProxy() async throws {
        let server = try await Self.protectedProxy()
        defer { server.stop() }
        let home = try Home(port: Int(server.port))
        defer { home.remove() }
        let original = try Data(contentsOf: home.proxyFile)
        func needsReload(_ snapshot: ProxySnapshot) -> Bool {
            CodexRouting.needsAccountReload(config: home.config, proxy: snapshot, environment: home.environment)
        }
        #expect(needsReload(home.proxy(1)))
        #expect(!needsReload(home.proxy(2)))
        #expect(!needsReload(.down("Offline")))
        var wrongPort = home.proxy(1)
        wrongPort.port = 1
        #expect(!needsReload(wrongPort))
        let result = await CodexRouting.reloadAfterLogin(config: home.config, proxy: home.proxy(1),
            automatic: true, apiKey: nil, environment: home.environment)
        #expect(result == .ok)
        #expect(try Data(contentsOf: home.proxyFile) == original)
        #expect(!FileManager.default.fileExists(atPath: home.codexFile.path))
        let disabled = Data("""
        {"proxy":{"port":\(server.port)},"accounts":[
          {"type":"oauth","provider":"codex","name":"one"},
          {"type":"oauth","provider":"codex","name":"two","disabled":true},
          {"type":"apikey","provider":"codex","name":"api"},
          {"type":"oauth","provider":"anthropic","name":"three"}]}
        """.utf8)
        try disabled.write(to: home.proxyFile)
        #expect(needsReload(home.proxy(2)))
        #expect(!needsReload(home.proxy(1)))
    }

    @Test func loopbackExemptionDoesNotRequireOrCreateAKey() async throws {
        let server = try await TeamClaudePoolTests.StubServer { req in
            let port = req.headers["host"]?.split(separator: ":").last.flatMap { Int($0) } ?? 0
            guard req.path == "/teamrouter/status", req.headers["x-api-key"] == nil else { return (400, "{}") }
            return (200, #"{"server":{"port":\#(port)},"accounts":[]}"#)
        }
        defer { server.stop() }
        var home = try Home(port: Int(server.port))
        defer { home.remove() }
        try home.installCLI()
        home.config.dashboard = "http://127.0.0.1:\(server.port)/teamrouter/dashboard"
        let before = try Data(contentsOf: home.proxyFile)
        #expect(await home.sync(home.proxy(2)) == .pooled)
        let config = try JSONValue.parse(Data(contentsOf: home.codexFile))
        #expect(config["model_providers"]?["runout_teamclaude"]?["http_headers"] == nil)
        #expect(await home.sync(home.proxy(2)) == .pooled)
        #expect(await home.sync(home.proxy(0)) == .direct)
        #expect(try Data(contentsOf: home.proxyFile) == before)
    }

    @Test func genericDenialDoesNotConfirmInferenceScope() async throws {
        let server = try await TeamClaudePoolTests.StubServer { req in
            if req.path == "/teamclaude/reload" { return (200, #"{"ok":true}"#) }
            if req.headers["x-api-key"] != nil { return (403, #"{"error":"forbidden"}"#) }
            return (401, #"{"error":{"type":"authentication_error"}}"#)
        }
        defer { server.stop() }
        var home = try Home(port: Int(server.port))
        defer { home.remove() }
        try home.installCLI()
        let before = try home.proxyData()
        guard case .attention = await home.sync(home.proxy(2)) else {
            Issue.record("A generic 403 must not activate Codex routing")
            return
        }
        #expect(try home.proxyData() == before)
        #expect(!FileManager.default.fileExists(atPath: home.codexFile.path))
    }

    @Test func sharedDotfilesDoNotGetAnInferenceKey() async throws {
        let server = try await Self.protectedProxy()
        defer { server.stop() }
        var home = try Home(port: Int(server.port))
        defer { home.remove() }
        try home.installCLI()
        let original = try home.proxyData()
        let dotfile = home.url.appendingPathComponent("shared.toml")
        try Data("{}".utf8).write(to: dotfile)
        try FileManager.default.createSymbolicLink(at: home.codexFile, withDestinationURL: dotfile)
        guard case .attention = await home.sync(home.proxy(2)) else { Issue.record("Expected a warning"); return }
        #expect(try Data(contentsOf: dotfile) == Data("{}".utf8))
        #expect(try home.proxyData() == original)
        #expect(!FileManager.default.fileExists(atPath: home.receipt.path))
    }

    /// Opt in with an absolute CLI path. The app server and inference process share only this
    /// temporary Codex home. No login, network provider or model credits are needed.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNOUT_TEST_CODEX"] != nil))
    func realCodexReadsTheProviderAndSendsOnlyItsInferenceKey() async throws {
        let cli = try #require(ProcessInfo.processInfo.environment["RUNOUT_TEST_CODEX"])
        let server = try await Self.protectedProxy()
        defer { server.stop() }
        let home = try Home(port: Int(server.port), cli: cli)
        defer { home.remove() }
        let config = home.codexHome.appendingPathComponent("config.toml")
        try Data("# Personal settings\nmodel_provider = \"openai\"\nmodel = \"gpt-5.4\"\n".utf8).write(to: config)
        let before = try home.proxyData()
        try #require(await home.sync(home.proxy(2)) == .pooled)
        let attrs = try FileManager.default.attributesOfItem(atPath: config.path)
        #expect(attrs[.posixPermissions] as? Int == 0o600)
        let provider = try await CodexProviderSettings.read(cli: cli, environment: home.environment)
        let key = try #require(try home.proxyData()["proxy"]?["clientKeys"]?.array?.last?["key"]?.string)
        try #require(provider.isSelected && provider.matches(
            endpoint: "http://127.0.0.1:\(server.port)/backend-api/codex",
            fingerprint: TeamClaudeClientKey.fingerprint(key)))
        let result = try await Shell.run(cli, ["--no-daemon", "exec", "--ephemeral", "--skip-git-repo-check",
            "--cd", home.url.path, "--sandbox", "read-only", "Local routing test."], environment: home.environment)
        try #require(result.status == 0 && result.output.contains("Routing verified."))
        while let request = await server.nextRequest() {
            if request.path == "/backend-api/codex/responses" {
                #expect(request.headers["x-api-key"] == key)
                #expect(request.headers["authorization"] == nil)
                break
            }
        }
        #expect(await home.sync(home.proxy(2), enabled: false) == .direct)
        #expect(try home.proxyData() == before)
        let restored = try String(contentsOf: config, encoding: .utf8)
        #expect(restored.contains("# Personal settings"))
        #expect(restored.contains("model_provider = \"openai\""))
        #expect(restored.contains("model = \"gpt-5.4\""))
        #expect(!restored.contains(key) && !restored.contains("runout_teamclaude"))
    }

    @Test func disambiguateCodexNamesRenamesOnlyCollidingCodexEntriesAndReloadsProxy() async throws {
        let server = try await Self.protectedProxy()
        defer { server.stop() }
        let home = try Home(port: Int(server.port))
        defer { home.remove() }
        let raw = """
        {
          "proxy": {"port": \(server.port), "apiKey": "test-operator", "trustLoopback": false},
          "accounts": [
            {"provider":"anthropic","type":"oauth","name":"ada@example.com","accessToken":"claude-tok"},
            {"provider":"anthropic","type":"oauth","name":"ada@example.com (Codex)","accessToken":"taken-tok"},
            {"provider":"anthropic","type":"oauth","name":"bob@example.com","accessToken":"bob-claude"},
            {"provider":"codex","type":"oauth","name":"ada@example.com","accountId":"acc-1","accessToken":"codex-1"},
            {"provider":"codex","type":"oauth","name":"ada@example.com","accountId":"acc-2","accessToken":"codex-2"},
            {"provider":"codex","type":"oauth","name":"bob@example.com","accountId":"acc-3","accessToken":"codex-3"},
            {"provider":"codex","type":"oauth","name":"unique@example.com","accountId":"acc-4","accessToken":"codex-4"}
          ],
          "routes": [
            {"name":"claude-route","accounts":["ada@example.com"]},
            {"name":"codex-route","provider":"codex","accounts":["bob@example.com","unique@example.com"]}
          ]
        }
        """
        try Data(raw.utf8).write(to: home.proxyFile)

        let file = TeamClaudeClientKey(file: home.proxyFile, port: Int(server.port))
        #expect(try file.disambiguateCodexNames() == true)
        #expect(try file.disambiguateCodexNames() == false)

        let updated = try home.proxyData()
        let accounts = try #require(updated["accounts"]?.array)
        #expect(accounts[0]["name"]?.string == "ada@example.com")
        #expect(accounts[0]["accessToken"]?.string == "claude-tok")
        #expect(accounts[1]["name"]?.string == "ada@example.com (Codex)")
        #expect(accounts[2]["name"]?.string == "bob@example.com")
        #expect(accounts[3]["name"]?.string == "ada@example.com (Codex 2)")
        #expect(accounts[3]["accessToken"]?.string == "codex-1")
        #expect(accounts[4]["name"]?.string == "ada@example.com (Codex 3)")
        #expect(accounts[4]["accessToken"]?.string == "codex-2")
        #expect(accounts[5]["name"]?.string == "bob@example.com (Codex)")
        #expect(accounts[5]["accessToken"]?.string == "codex-3")
        #expect(accounts[6]["name"]?.string == "unique@example.com")
        let routes = try #require(updated["routes"]?.array)
        #expect(routes[0]["accounts"]?.array?.compactMap(\.string) == ["ada@example.com"])
        #expect(routes[1]["accounts"]?.array?.compactMap(\.string) == ["bob@example.com (Codex)", "unique@example.com"])
        let attrs = try FileManager.default.attributesOfItem(atPath: home.proxyFile.path)
        #expect(attrs[.posixPermissions] as? Int == 0o600)

        // End-to-end disambiguateAccountNames also recovers an already-renamed config by reloading the proxy.
        var liveClaude = AccountSnapshot(id: "ada@example.com", provider: .claude)
        liveClaude.ambiguousRoute = true
        var liveCodex = AccountSnapshot(id: "codex:ada@example.com", provider: .codex)
        liveCodex.ambiguousRoute = true
        liveCodex.signIn = SignIn(holder: .teamclaudeCodex, account: "ada@example.com")
        var proxy = home.proxy(2)
        proxy.codexSignIns = [
            SignIn(holder: .teamclaudeCodex, account: "ada@example.com"),
            SignIn(holder: .teamclaudeCodex, account: "unique@example.com"),
        ]
        #expect(CodexRouting.hasCodexNameCollision(accounts: [liveClaude, liveCodex], proxy: proxy))
        let reloaded = await CodexRouting.disambiguateAccountNames(
            config: home.config, proxy: proxy, accounts: [liveClaude, liveCodex],
            automatic: true, environment: home.environment)
        #expect(reloaded == true)
        var sawReload = false
        while let req = await server.nextRequest() {
            if req.method == "POST", req.path == "/teamclaude/reload", req.headers["x-api-key"] == "test-operator" {
                sawReload = true
                break
            }
        }
        #expect(sawReload)
    }

    @Test func threadProviderSyncMigratesOnlyOpenAIAndRevertsCleanly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("codex-thread-sync-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let configPath = dir.appendingPathComponent("config.toml").path
        let stateDB = dir.appendingPathComponent("state_5.sqlite").path
        let logsDB = dir.appendingPathComponent("logs_2.sqlite").path
        let externalDB = dir.appendingPathComponent("external.sqlite").path
        let symlinkDB = dir.appendingPathComponent("state_9.sqlite").path

        func createDB(_ path: String, rows: [(String, String)]) throws {
            var db: OpaquePointer?
            try #require(sqlite3_open(path, &db) == SQLITE_OK)
            defer { sqlite3_close(db) }
            try #require(sqlite3_exec(db, "CREATE TABLE threads (id TEXT PRIMARY KEY, model_provider TEXT NOT NULL);", nil, nil, nil) == SQLITE_OK)
            for (id, provider) in rows {
                try #require(sqlite3_exec(db, "INSERT INTO threads (id, model_provider) VALUES ('\(id)', '\(provider)');", nil, nil, nil) == SQLITE_OK)
            }
        }

        func readProviders(_ path: String) throws -> [String: String] {
            var db: OpaquePointer?
            try #require(sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
            defer { sqlite3_close(db) }
            var stmt: OpaquePointer?
            try #require(sqlite3_prepare_v2(db, "SELECT id, model_provider FROM threads;", -1, &stmt, nil) == SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            var result: [String: String] = [:]
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let id = sqlite3_column_text(stmt, 0), let provider = sqlite3_column_text(stmt, 1) {
                    result[String(cString: id)] = String(cString: provider)
                }
            }
            return result
        }

        try createDB(stateDB, rows: [("t1", "openai"), ("t2", "openrouter"), ("t3", "runout_teamclaude")])
        try createDB(logsDB, rows: [("log1", "openai")])
        try createDB(externalDB, rows: [("ext1", "openai")])
        try FileManager.default.createSymbolicLink(atPath: symlinkDB, withDestinationPath: externalDB)

        // Enabling pooling migrates only openai -> runout_teamclaude in regular state_*.sqlite files.
        let enabled = CodexThreadProviderSync.migrate(
            codexConfigFile: configPath, from: "openai", to: CodexProviderSettings.providerID)
        #expect(enabled == 1)
        #expect(CodexThreadProviderSync.migrate(
            codexConfigFile: configPath, from: "openai", to: CodexProviderSettings.providerID) == 0)
        #expect(try readProviders(stateDB) == ["t1": "runout_teamclaude", "t2": "openrouter", "t3": "runout_teamclaude"])
        #expect(try readProviders(logsDB) == ["log1": "openai"])
        #expect(try readProviders(externalDB) == ["ext1": "openai"])

        // Disabling pooling reverts all runout_teamclaude threads back to openai, leaving custom providers intact.
        let reverted = CodexThreadProviderSync.migrate(
            codexConfigFile: configPath, from: CodexProviderSettings.providerID, to: "openai")
        #expect(reverted == 2)
        #expect(try readProviders(stateDB) == ["t1": "openai", "t2": "openrouter", "t3": "openai"])
        #expect(try readProviders(externalDB) == ["ext1": "openai"])
    }

    private static func protectedProxy() async throws -> TeamClaudePoolTests.StubServer {
        try await TeamClaudePoolTests.StubServer { req in
            let key = req.headers["x-api-key"]
            if req.method == "POST", req.path == "/backend-api/codex/responses", key != nil {
                return (200, """
                event: response.created
                data: {"type":"response.created","response":{"id":"resp_demo","status":"in_progress","output":[]}}

                event: response.output_item.done
                data: {"type":"response.output_item.done","item":{"type":"message","id":"msg_demo","role":"assistant","content":[{"type":"output_text","text":"Routing verified."}]}}

                event: response.completed
                data: {"type":"response.completed","response":{"id":"resp_demo","status":"completed","output":[]}}


                """)
            }
            if req.method == "POST", req.path == "/teamclaude/reload", key == "test-operator" {
                return (200, #"{"ok":true}"#)
            }
            if req.method == "GET", req.path == "/teamclaude/status" {
                if key == nil { return (401, #"{"error":{"type":"authentication_error","message":"Invalid proxy API key"}}"#) }
                if key != "test-operator" {
                    return (403, #"{"ok":false,"error":"a client key scoped to inference cannot reach the control plane"}"#)
                }
            }
            return (400, "{}")
        }
    }
}
