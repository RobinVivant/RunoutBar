import RunoutDomain
import SwiftUI

struct SourcesView: View {
    @Environment(CompanionStore.self) private var store
    @State private var confirmRestartProxy = false
    @State private var confirmUnpair = false

    var body: some View {
        @Bindable var bindableStore = store

        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    proxyCard
                    signInsCard
                    macHostCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .scrollIndicators(.hidden)
            .refreshable {
                await store.refreshNow(forceMacRefresh: true)
            }
            .navigationTitle("Sources")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    ConnectionStatusPill(status: store.connectionStatus)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        bindableStore.showingPairingSheet = true
                    } label: {
                        Image(systemName: "qrcode.viewfinder")
                    }
                    .accessibilityLabel("Pair Mac")
                }
            }
            .confirmationDialog("Restart TeamClaude Proxy?", isPresented: $confirmRestartProxy, titleVisibility: .visible) {
                Button("Restart Proxy") {
                    Task { await store.restartProxy() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Briefly interrupts active requests while LaunchAgent kickstarts TeamClaude on your Mac.")
            }
            .confirmationDialog("Unpair this Mac?", isPresented: $confirmUnpair, titleVisibility: .visible) {
                Button("Unpair", role: .destructive) {
                    Task { await store.unpair() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Removes the saved Tailscale/LAN endpoint and Bearer token from Keychain.")
            }
        }
    }

    private var proxyCard: some View {
        let proxy = store.snapshot.proxy
        return GlassCard(cornerRadius: 22, padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "server.rack")
                        .foregroundStyle(.secondary)
                    Text("TeamClaude Proxy")
                        .font(.headline.weight(.semibold))
                    Spacer()
                    if store.snapshot.teamClaudeDisabled {
                        GlassPill(text: "Disabled", color: .secondary)
                    } else {
                        GlassPill(
                            text: proxy.up ? "Up" : "Down",
                            color: proxy.up ? RunoutPalette.ok : RunoutPalette.red
                        )
                    }
                }

                if !store.snapshot.teamClaudeDisabled {
                    HStack {
                        detailPair(title: "Version", value: store.snapshot.installedTeamClaude ?? proxy.version ?? "—")
                        Spacer()
                        detailPair(title: "Switch At", value: "\(Int(proxy.threshold))%")
                        Spacer()
                        detailPair(title: "Port", value: proxy.port.map(String.init) ?? "—")
                    }

                    if let installed = store.snapshot.installedTeamClaude,
                       let latest = store.snapshot.latestTeamClaude,
                       SemVer.isNewer(latest, than: installed) {
                        Text("Update \(latest) available — install from the Mac menu.")
                            .font(.caption)
                            .foregroundStyle(RunoutPalette.amber)
                    }

                    if store.snapshot.proxyServiceInstalled {
                        Button {
                            confirmRestartProxy = true
                        } label: {
                            Label("Restart Proxy on Mac", systemImage: "arrow.triangle.2.circlepath")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                        .disabled(store.isDemoMode || store.actionInFlight)
                    }
                }
            }
        }
    }

    private var signInsCard: some View {
        let now = Date()
        let signIns = store.snapshot.signIns
        return GlassCard(cornerRadius: 22, padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "person.badge.key")
                        .foregroundStyle(.secondary)
                    Text("CLI & OAuth Sign-Ins")
                        .font(.headline.weight(.semibold))
                }

                if signIns.isEmpty {
                    Text("No sign-in expiry records reported.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(signIns) { signIn in
                        let stage = signIn.stage(at: now)
                        let color: Color = stage >= .urgent ? RunoutPalette.red
                            : (stage > .ok ? RunoutPalette.amber : RunoutPalette.ok)
                        let title = Alerts.signInTitle(signIn, accounts: store.snapshot.accounts) {
                            store.snapshot.identity(for: $0).label
                        }

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(title)
                                    .font(.subheadline.weight(.medium))
                                if let exp = signIn.expiresAt {
                                    Text(exp > now ? "Expires \(Format.until(exp, now: now))" : "Expired \(Format.day(exp))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            GlassPill(text: stageLabel(stage), color: color)
                        }
                    }
                }
            }
        }
    }

    private var macHostCard: some View {
        GlassCard(cornerRadius: 22, padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: "laptopcomputer")
                        .foregroundStyle(.secondary)
                    Text("Mac Companion Tunnel")
                        .font(.headline.weight(.semibold))
                    Spacer()
                    if let active = store.activeTransportLabel {
                        GlassPill(text: active, color: RunoutPalette.cyan)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Host: \(store.endpointConfig.hostName)")
                        .font(.subheadline.weight(.medium))
                    if let ts = store.endpointConfig.tailscaleURL {
                        Text("Tailscale: \(ts)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    if let lan = store.endpointConfig.localURL {
                        Text("Local Wi-Fi: \(lan)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }

                Picker("Transport Mode", selection: Binding(
                    get: { store.endpointConfig.preferredMode },
                    set: { mode in Task { await store.setTransportMode(mode) } }
                )) {
                    ForEach(TransportMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.menu)

                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        Button {
                            Task { await store.refreshNow(forceMacRefresh: true) }
                        } label: {
                            Label("Force Sync", systemImage: "arrow.clockwise")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)
                        .disabled(store.isDemoMode || store.isRefreshing)

                        Button {
                            store.showingPairingSheet = true
                        } label: {
                            Label("Re-pair", systemImage: "qrcode")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                    }
                }

                HStack {
                    Button {
                        if store.isDemoMode {
                            store.showingPairingSheet = true
                        } else {
                            store.enableDemoMode()
                        }
                    } label: {
                        Text(store.isDemoMode ? "Exit Demo Mode" : "Switch to Demo Mode")
                            .font(.subheadline)
                    }
                    Spacer()
                    if store.endpointConfig.hasRemoteURL {
                        Button("Unpair", role: .destructive) {
                            confirmUnpair = true
                        }
                        .font(.subheadline)
                    }
                }
            }
        }
    }

    private func detailPair(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.subheadline.weight(.semibold).monospacedDigit())
        }
    }

    private func stageLabel(_ stage: SignIn.Stage) -> String {
        switch stage {
        case .ok: return "OK"
        case .soon: return "Soon"
        case .urgent: return "Urgent"
        case .lapsed: return "Expired"
        }
    }
}
