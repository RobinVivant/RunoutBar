import RunoutDomain
import SwiftUI

struct RootTabView: View {
    @Environment(CompanionStore.self) private var store

    var body: some View {
        @Bindable var bindableStore = store
        let isBilling = store.snapshot.proxy.up
            && store.snapshot.accounts.contains { $0.provider == .claude && $0.isBillingExtraUsage }
        let mood = RunoutTheme.mood(
            globalState: store.globalRunOut.state,
            proxyUp: store.snapshot.proxy.up,
            proxyDisabled: store.snapshot.teamClaudeDisabled,
            isBilling: isBilling
        )

        ZStack {
            AmbientBackgroundView(mood: mood)

            TabView(selection: $bindableStore.selectedTab) {
                Tab("Usage", systemImage: "gauge.with.dots.needle.33percent", value: RootTab.usage) {
                    UsageView()
                }

                Tab("Activity", systemImage: "chart.xyaxis.line", value: RootTab.activity) {
                    ActivityView()
                }

                Tab("Sources", systemImage: "server.rack", value: RootTab.sources) {
                    SourcesView()
                }

                Tab("Alerts", systemImage: "bell.badge", value: RootTab.alerts) {
                    AlertsSettingsView()
                }
            }
            .tint(RunoutTheme.accent(for: mood))

            if let banner = store.actionBanner {
                VStack {
                    Spacer()
                    HStack(spacing: 8) {
                        Image(systemName: banner.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(banner.isError ? RunoutPalette.red : RunoutPalette.ok)
                        Text(banner.message)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(2)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassEffect(
                        .regular.tint((banner.isError ? RunoutPalette.red : RunoutPalette.ok).opacity(0.22)),
                        in: Capsule()
                    )
                    .padding(.horizontal, 20)
                    .padding(.bottom, 64)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                .animation(.spring(duration: 0.35), value: store.actionBanner?.id)
                .allowsHitTesting(false)
            }
        }
        .sheet(isPresented: $bindableStore.showingPairingSheet) {
            PairingView()
        }
    }
}
