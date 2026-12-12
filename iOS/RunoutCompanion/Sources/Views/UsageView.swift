import RunoutDomain
import SwiftUI

struct UsageView: View {
    @Environment(CompanionStore.self) private var store
    @State private var navPath: [String] = []

    var body: some View {
        @Bindable var bindableStore = store
        NavigationStack(path: $navPath) {
            ScrollView {
                VStack(spacing: 16) {
                    runwayHeroCard
                    urgentBannersSection
                    ForEach(store.providerSections, id: \.provider) { section in
                        providerSection(provider: section.provider, accounts: section.accounts)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .scrollIndicators(.hidden)
            .refreshable {
                await store.refreshNow(forceMacRefresh: true)
            }
            .navigationTitle(store.snapshot.hostName)
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: String.self) { accountID in
                AccountDetailView(accountID: accountID)
            }
            .onAppear {
                if let accountID = store.deepLinkAccountID {
                    navPath = [accountID]
                    store.deepLinkAccountID = nil
                }
            }
            .onChange(of: store.deepLinkAccountID) { _, accountID in
                if let accountID {
                    navPath = [accountID]
                    store.deepLinkAccountID = nil
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    ConnectionStatusPill(status: store.connectionStatus)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        bindableStore.numberModeRemaining.toggle()
                    } label: {
                        Text(store.numberModeRemaining ? "Left" : "Used")
                            .font(.caption.weight(.semibold))
                    }

                    Button {
                        bindableStore.showingPairingSheet = true
                    } label: {
                        Image(systemName: "qrcode")
                    }
                    .accessibilityLabel("Pair Mac")

                    if store.isRefreshing || store.actionInFlight {
                        ProgressView().controlSize(.small)
                    } else {
                        Button {
                            Task { await store.refreshNow(forceMacRefresh: true) }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .accessibilityLabel("Refresh now")
                    }
                }
            }
        }
    }

    private var runwayHeroCard: some View {
        let global = store.globalRunOut
        let accent = RunoutPalette.runOutState(global.state)
        let title = heroTitle(global: global)
        let subtitle = heroSubtitle(global: global)
        let sessionsText = "\(store.snapshot.activeSessions) active · \(store.snapshot.knownSessions) known"

        return GlassCard(cornerRadius: 24, padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let bottle = global.bottleneck, let left = bottle.weeklyLeft {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(Format.percent(left))
                                .font(.title2.weight(.bold).monospacedDigit())
                                .foregroundStyle(accent)
                            Text("\(bottle.lane.title) left")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                HStack(spacing: 8) {
                    GlassPill(
                        text: sessionsText,
                        color: store.snapshot.activeSessions > 0 ? RunoutPalette.ok : .secondary,
                        symbol: "bolt.horizontal.fill"
                    )
                    if let sync = store.lastSyncDate {
                        let age = max(0, Date().timeIntervalSince(sync))
                        let label = age < 15 ? "just now" : "\(Format.duration(age)) ago"
                        GlassPill(
                            text: "Synced \(label)",
                            color: .secondary,
                            symbol: "clock"
                        )
                    }
                    Spacer()
                }
            }
        }
    }

    @ViewBuilder
    private var urgentBannersSection: some View {
        if let err = store.lastError, !store.isDemoMode {
            GlassCard(cornerRadius: 18, padding: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "wifi.exclamationmark")
                        .foregroundStyle(RunoutPalette.amber)
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }

        if !store.snapshot.teamClaudeDisabled && !store.snapshot.proxy.up {
            GlassCard(cornerRadius: 18, padding: 14) {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.octagon.fill")
                        .font(.title3)
                        .foregroundStyle(RunoutPalette.red)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("TeamClaude Proxy Down")
                            .font(.subheadline.weight(.semibold))
                        Text("Account rotation and live proxy checks are offline.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Restart") {
                        Task { await store.restartProxy() }
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.small)
                    .disabled(store.isDemoMode || store.actionInFlight)
                }
            }
        }

        if let signIn = store.urgentSignIns.first {
            let label = Alerts.signInTitle(signIn, accounts: store.snapshot.accounts) { store.snapshot.identity(for: $0).label }
            GlassCard(cornerRadius: 18, padding: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "person.badge.key.fill")
                        .foregroundStyle(signIn.stage(at: Date()) >= .urgent ? RunoutPalette.red : RunoutPalette.amber)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(label): \(signIn.headline(now: Date()))")
                            .font(.subheadline.weight(.semibold))
                        Text("Renew the browser sign-in in Runout Bar on your Mac.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
        }
    }

    private func providerSection(provider: Provider, accounts: [AccountSnapshot]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: ProviderMetadata.symbol(for: provider))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(ProviderMetadata.title(for: provider).uppercased())
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                Spacer()
                if accounts.contains(where: \.usesTeamClaude) && !store.snapshot.teamClaudeDisabled {
                    Text(store.snapshot.proxy.up ? "Proxy Up" : "Proxy Down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(store.snapshot.proxy.up ? RunoutPalette.ok : RunoutPalette.red)
                }
            }
            .padding(.horizontal, 4)

            ForEach(accounts) { account in
                accountRow(account)
            }
        }
    }

    private func accountRow(_ account: AccountSnapshot) -> some View {
        let identity = store.snapshot.identity(for: account.id)
        let now = Date()
        let stale = account.isStale(at: now)
        let sub = store.snapshot.subscriptions[account.id]

        return NavigationLink(value: account.id) {
            GlassCard(cornerRadius: 20, padding: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        AccountBadge(identity: identity, size: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(identity.label)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                if let plan = account.plan, !plan.isEmpty {
                                    Text(plan)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            if let covers = account.covers, !covers.isEmpty {
                                Text(covers)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()

                        HStack(spacing: 6) {
                            if account.isBillingExtraUsage && !stale {
                                GlassPill(
                                    text: account.extraUsageInfo?.formattedCompactUsed ?? "Billing",
                                    color: RunoutPalette.violet,
                                    symbol: "creditcard.fill"
                                )
                            } else if account.routing {
                                GlassPill(text: "Active", color: RunoutPalette.ok, symbol: "arrow.triangle.branch")
                            } else if account.switchName != nil && !account.isApiKey && !store.snapshot.teamClaudeDisabled {
                                Button("Use") {
                                    Task { await store.switchAccount(account.id) }
                                }
                                .buttonStyle(.glass)
                                .controlSize(.mini)
                                .disabled(!store.snapshot.proxy.up || store.isDemoMode || store.actionInFlight)
                            }
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }

                    if let err = account.error, account.windows.isEmpty && account.credit == nil {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(RunoutPalette.red)
                    }

                    if let credit = account.credit {
                        HStack {
                            Text("Prepaid credit")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(credit.compactBalance)
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(credit.isExceeded ? RunoutPalette.red : RunoutPalette.level(credit.usedPercent))
                        }
                        SegmentedLevelBar(
                            used: credit.usedPercent,
                            color: credit.isExceeded ? RunoutPalette.red : RunoutPalette.level(credit.usedPercent),
                            height: 7
                        )
                    } else {
                        ForEach(account.windows) { window in
                            windowRow(window: window, account: account, now: now, stale: stale)
                        }
                    }

                    if (account.resets?.available ?? 0) > 0 || sub != nil {
                        HStack(spacing: 8) {
                            if let resets = account.resets, resets.available > 0 {
                                GlassPill(
                                    text: "\(resets.available) reset\(resets.available == 1 ? "" : "s")",
                                    color: RunoutPalette.cyan,
                                    symbol: "arrow.counterclockwise"
                                )
                            }
                            if let sub, let eff = sub.effectiveDate {
                                let days = Int(ceil(sub.daysRemaining(at: now) ?? 0))
                                GlassPill(
                                    text: "\(sub.status == .active ? "Renews" : "Ends") \(Format.day(eff))",
                                    color: days <= 3 ? RunoutPalette.amber : .secondary,
                                    symbol: "calendar"
                                )
                            }
                        }
                    }
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func windowRow(window: LimitWindow, account: AccountSnapshot, now: Date, stale: Bool) -> some View {
        let full = account.effectiveThreshold(proxyThreshold: store.snapshot.proxy.threshold)
        let shownValue: Double? = window.used.map { store.numberModeRemaining ? max(0, 100 - $0) : $0 }
        let color: Color = stale ? .secondary
            : (store.numberModeRemaining ? RunoutPalette.remaining(shownValue, full: full) : RunoutPalette.level(shownValue, full: full))
        let pctText = stale ? "stale" : (shownValue.map { Format.percent($0) } ?? "—")
        let resetText = window.resetsAt.map { "resets \(Format.until($0, now: now))" } ?? ""

        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(window.title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                if !resetText.isEmpty {
                    Text("· \(resetText)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Text(pctText)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(color)
            }
            SegmentedLevelBar(
                used: stale ? nil : window.used,
                even: window.isWeekly ? window.elapsed(at: now).map { $0 * 100 } : nil,
                color: color,
                height: 7
            )
        }
    }

    private func heroTitle(global: GlobalRunOut) -> String {
        switch global.state {
        case .critical: return "Runway critical"
        case .short: return "Running short before reset"
        case .lasts: return "On track for the work week"
        case .idle: return "Waiting for active burn"
        }
    }

    private func heroSubtitle(global: GlobalRunOut) -> String {
        let now = Date()
        if let bottle = global.bottleneck, let at = bottle.runOut?.shownDate(now: now) {
            return "\(bottle.lane.title) hits limit around \(Format.dayTime(at))"
        }
        if let next = store.poolSummary.nextLimit {
            let label = store.snapshot.identity(for: next.account).label
            return "Next reset on \(label) at \(Format.dayTime(next.at))"
        }
        return "Across \(store.snapshot.accounts.count) configured accounts"
    }
}
