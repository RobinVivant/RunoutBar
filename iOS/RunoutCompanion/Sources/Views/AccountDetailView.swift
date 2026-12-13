import RunoutDomain
import SwiftUI

struct AccountDetailView: View {
    @Environment(CompanionStore.self) private var store
    var accountID: String

    @State private var showExtraUsageEditor = false
    @State private var capText = ""
    @State private var showSubEditor = false
    @State private var subPlan = ""
    @State private var subStatus: SubscriptionRecord.Status = .active
    @State private var subCycle: SubscriptionRecord.BillingCycle = .monthly
    @State private var subDate = Date().addingTimeInterval(30 * 86_400)
    @State private var subPriceText = ""
    @State private var confirmSpendCodex = false
    @State private var pendingClaudeGrant: ClaudeResetGrant?

    var body: some View {
        let now = Date()
        if let account = store.snapshot.accounts.first(where: { $0.id == accountID }) {
            let identity = store.snapshot.identity(for: account.id)
            ScrollView {
                VStack(spacing: 16) {
                    headerCard(account: account, identity: identity, now: now)
                    windowsCard(account: account, now: now)

                    if account.usesTeamClaude && !account.isApiKey && !store.snapshot.teamClaudeDisabled {
                        controlsCard(account: account, identity: identity)
                    }

                    if account.resets != nil || store.snapshot.claudeResets[account.id] != nil || account.provider == .claude {
                        if !account.isApiKey && (account.provider == .codex || account.provider == .claude) {
                            resetsCard(account: account, now: now)
                        }
                    }

                    subscriptionCard(account: account, now: now)
                    factsCard(account: account, now: now)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .scrollIndicators(.hidden)
            .navigationTitle(identity.label)
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showExtraUsageEditor) {
                extraUsageSheet(account: account, identity: identity)
            }
            .sheet(isPresented: $showSubEditor) {
                subscriptionSheet(account: account)
            }
            .confirmationDialog(
                "Spend 1 Codex Banked Reset?",
                isPresented: $confirmSpendCodex,
                titleVisibility: .visible
            ) {
                Button("Spend Reset (Face ID)", role: .destructive) {
                    let grantID = account.resets?.nextGrant?.id
                    Task { await store.spendReset(accountID: account.id, grantID: grantID) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Resets your current Codex usage limits on your Mac. This cannot be undone.")
            }
            .confirmationDialog(
                proxyResetDialogTitle(for: account),
                isPresented: Binding(
                    get: { pendingClaudeGrant != nil },
                    set: { if !$0 { pendingClaudeGrant = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Spend Reset (Face ID)", role: .destructive) {
                    if let grant = pendingClaudeGrant {
                        pendingClaudeGrant = nil
                        Task { await store.spendReset(accountID: account.id, grantID: grant.id) }
                    }
                }
                Button("Cancel", role: .cancel) {
                    pendingClaudeGrant = nil
                }
            } message: {
                Text(proxyResetDialogMessage(for: account))
            }
        } else {
            GlassCard {
                Text("Account \(accountID) is no longer present in the latest snapshot.")
                    .foregroundStyle(.secondary)
            }
            .padding()
        }
    }

    private func headerCard(account: AccountSnapshot, identity: AccountIdentity, now: Date) -> some View {
        let stale = account.isStale(at: now)
        return GlassCard(cornerRadius: 22, padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    AccountBadge(identity: identity, size: 42)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(identity.label)
                            .font(.title3.weight(.bold))
                        Text(subtitleText(account: account))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                HStack(spacing: 8) {
                    if account.routing {
                        GlassPill(text: "Routing", color: RunoutPalette.ok, symbol: "arrow.triangle.branch")
                    }
                    if account.isBillingExtraUsage && !stale {
                        GlassPill(
                            text: account.extraUsageInfo?.formattedCompactUsed ?? "Billing",
                            color: RunoutPalette.violet,
                            symbol: "creditcard.fill"
                        )
                    }
                    if stale {
                        GlassPill(text: "Stale reading", color: RunoutPalette.amber, symbol: "clock.badge.exclamationmark")
                    }
                    if account.sessions > 0 {
                        GlassPill(text: "\(account.sessions) live", color: RunoutPalette.ok, symbol: "bolt.fill")
                    }
                }
            }
        }
    }

    private func windowsCard(account: AccountSnapshot, now: Date) -> some View {
        let stale = account.isStale(at: now)
        let full = account.effectiveThreshold(proxyThreshold: store.snapshot.proxy.threshold)
        return GlassCard(cornerRadius: 22, padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                Text(account.isApiKey ? "Prepaid Monthly Credit" : "Rate-Limit Windows")
                    .font(.headline.weight(.semibold))

                if let credit = account.credit {
                    HStack {
                        Text(credit.compactBalance)
                            .font(.title3.weight(.bold).monospacedDigit())
                        Spacer()
                        if let end = credit.cycleEnd {
                            Text("Renews \(Format.day(end))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    SegmentedLevelBar(
                        used: credit.usedPercent,
                        color: credit.isExceeded ? RunoutPalette.red : RunoutPalette.level(credit.usedPercent),
                        height: 9
                    )
                    Text(credit.sourceLabel.capitalized)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(account.windows) { window in
                        let shown = window.used.map { store.numberModeRemaining ? max(0, 100 - $0) : $0 }
                        let color: Color = stale ? .secondary
                            : (store.numberModeRemaining ? RunoutPalette.remaining(shown, full: full) : RunoutPalette.level(shown, full: full))
                        let labelPct = stale ? "stale" : (shown.map { Format.percent($0) } ?? "—")
                        let modeWord = store.numberModeRemaining ? "left" : "used"

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(window.title)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text("\(labelPct) \(modeWord)")
                                    .font(.subheadline.weight(.bold).monospacedDigit())
                                    .foregroundStyle(color)
                            }
                            SegmentedLevelBar(
                                used: stale ? nil : window.used,
                                even: window.isWeekly ? window.elapsed(at: now).map { $0 * 100 } : nil,
                                color: color,
                                height: 9
                            )
                            HStack {
                                if let reset = window.resetsAt {
                                    Text("Resets \(Format.dayTime(reset)) (\(Format.until(reset, now: now)))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let rate = window.forecast?.ratePerHour, rate > 0 {
                                    Text("\(String(format: "%.1f", rate))%/hr")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func controlsCard(account: AccountSnapshot, identity: AccountIdentity) -> some View {
        GlassCard(cornerRadius: 22, padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Remote Controls")
                    .font(.headline.weight(.semibold))

                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        Button {
                            Task { await store.switchAccount(account.id) }
                        } label: {
                            Label(
                                account.routing ? "Active Route" : "Route Here",
                                systemImage: "arrow.triangle.branch"
                            )
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)
                        .disabled(account.routing || account.switchName == nil || !store.snapshot.proxy.up
                                  || store.isDemoMode || store.actionInFlight)

                        if let xu = account.extraUsageInfo {
                            Button {
                                if let cap = xu.maxSpend {
                                    capText = String(format: "%.0f", cap)
                                } else {
                                    capText = ""
                                }
                                showExtraUsageEditor = true
                            } label: {
                                Label(
                                    xu.allowed ? "Extra On" : "Extra Off",
                                    systemImage: "creditcard"
                                )
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glass)
                            .disabled(!store.snapshot.canEditExtraUsage || store.isDemoMode || store.actionInFlight)
                        }
                    }
                }

                if account.ambiguousRoute {
                    Text("TeamClaude needs a unique account name before routing can switch here.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let xu = account.extraUsageInfo, let summary = xu.spendSummary {
                    Text("Extra usage: \(summary)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func resetsCard(account: AccountSnapshot, now: Date) -> some View {
        let resets = account.resets
        let claudeStatus = store.snapshot.claudeResets[account.id]
        let isLoading = store.claudeResetsLoading.contains(account.id)

        return GlassCard(cornerRadius: 22, padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "arrow.counterclockwise.circle.fill")
                        .foregroundStyle(RunoutPalette.cyan)
                    Text("Banked Resets")
                        .font(.headline.weight(.semibold))
                    Spacer()
                    if let avail = resets?.available, avail > 0 {
                        GlassPill(text: "\(avail) available", color: RunoutPalette.cyan)
                    }
                }

                if let exp = resets?.nextExpiry {
                    Text("Next expiry: \(Format.day(exp)) (\(Format.until(exp, now: now)))")
                        .font(.caption)
                        .foregroundStyle(exp.timeIntervalSince(now) <= 7 * 86_400 ? RunoutPalette.amber : .secondary)
                }

                if account.isDirectCodex {
                    if (resets?.available ?? 0) > 0 {
                        Button("Spend 1 Codex Reset (Face ID)", role: .destructive) {
                            confirmSpendCodex = true
                        }
                        .buttonStyle(.glass)
                        .disabled(store.isDemoMode || store.actionInFlight)
                    }
                } else if account.ambiguousRoute {
                    Text("TeamClaude needs a unique account name to read or spend a reset here.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if account.canManageProxyResets {
                    Button {
                        Task { await store.readClaudeResets(account.id) }
                    } label: {
                        HStack {
                            if isLoading {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "magnifyingglass")
                            }
                            Text(claudeStatus == nil ? "Read Live Resets" : "Refresh Live Resets")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                    .disabled(store.isDemoMode || isLoading || store.actionInFlight)

                    if let err = store.claudeResetsErrors[account.id] {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(RunoutPalette.red)
                    }

                    if let claudeStatus {
                        let fresh = claudeStatus.isFresh(at: now)
                        if claudeStatus.grants.isEmpty {
                            Text("No reset credits currently listed for this account.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(claudeStatus.grants) { grant in
                            let blocked = claudeStatus.blocked(grant, now: now)
                            let warnings = claudeStatus.warnings(grant, now: now)
                            HStack(alignment: .top, spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(grantTitle(grant))
                                        .font(.subheadline.weight(.medium))
                                    if let ends = grant.endsAt {
                                        Text("Expires \(Format.day(ends))")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    if let blocked {
                                        Text(blocked)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    } else {
                                        ForEach(warnings, id: \.self) { warning in
                                            Text(warning)
                                                .font(.caption2)
                                                .foregroundStyle(RunoutPalette.amber)
                                        }
                                    }
                                }
                                Spacer()
                                Button("Spend") {
                                    pendingClaudeGrant = grant
                                }
                                .buttonStyle(.glassProminent)
                                .controlSize(.small)
                                .disabled(blocked != nil || !fresh || store.isDemoMode || store.actionInFlight)
                            }
                        }
                        if !fresh {
                            Text("Reading expired. Refresh live resets before spending.")
                                .font(.caption2)
                                .foregroundStyle(RunoutPalette.amber)
                        }
                    }
                }
            }
        }
    }

    private func subscriptionCard(account: AccountSnapshot, now: Date) -> some View {
        let sub = store.snapshot.subscriptions[account.id]
        return GlassCard(cornerRadius: 22, padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "calendar.badge.clock")
                        .foregroundStyle(.secondary)
                    Text("Subscription Dates")
                        .font(.headline.weight(.semibold))
                    Spacer()
                    Button(sub == nil ? "Add" : "Edit") {
                        loadSubForm(sub)
                        showSubEditor = true
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                }

                if let sub {
                    HStack {
                        Text(sub.planName?.isEmpty == false ? sub.planName! : sub.status.title)
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        if let price = sub.formattedPrice {
                            Text("\(price)/\(sub.billingCycle == .yearly ? "yr" : "mo")")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let effective = sub.effectiveDate {
                        let verb = sub.status == .active ? "Renews" : "Ends"
                        let days = Int(ceil(sub.daysRemaining(at: now) ?? 0))
                        Text("\(verb) \(Format.day(effective)) (\(days >= 0 ? "in \(days)d" : "past due"))")
                            .font(.caption)
                            .foregroundStyle(days <= 3 ? RunoutPalette.amber : .secondary)
                    }
                } else {
                    Text("Track manual billing renewal, trial end, or cancellation alerts.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func factsCard(account: AccountSnapshot, now: Date) -> some View {
        GlassCard(cornerRadius: 22, padding: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Account Details")
                    .font(.headline.weight(.semibold))
                if let signIn = account.signIn {
                    let line = signIn.expiresAt.map {
                        "\(signIn.headline(now: now)) · \(Format.dayTime($0))"
                    } ?? signIn.headline(now: now)
                    Text("Sign-in: \(line)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !account.recentModels.isEmpty {
                    Text("Models: \(account.recentModels.joined(separator: ", "))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if account.totalRequests > 0 {
                    Text("Requests: \(account.recentRequests) recent · \(account.totalRequests) total")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func extraUsageSheet(account: AccountSnapshot, identity: AccountIdentity) -> some View {
        let initialAllow = account.extraUsageInfo?.allowed ?? false
        return ExtraUsageEditorSheet(
            accountID: account.id,
            label: identity.label,
            initialAllow: initialAllow,
            initialCapText: capText
        ) { allow, cap in
            Task { await store.updateExtraUsage(accountID: account.id, allow: allow, maxSpend: cap) }
        }
    }

    private func subscriptionSheet(account: AccountSnapshot) -> some View {
        NavigationStack {
            Form {
                Section("Plan & Status") {
                    TextField("Plan (e.g. Claude Max 20x)", text: $subPlan)
                    Picker("Status", selection: $subStatus) {
                        ForEach(SubscriptionRecord.Status.allCases, id: \.self) { s in
                            Text(s.title).tag(s)
                        }
                    }
                    Picker("Billing Cycle", selection: $subCycle) {
                        ForEach(SubscriptionRecord.BillingCycle.allCases, id: \.self) { c in
                            Text(c.title).tag(c)
                        }
                    }
                    TextField("Price (USD)", text: $subPriceText)
                        .keyboardType(.decimalPad)
                }

                Section(subStatus == .active ? "Renewal Date" : "End Date") {
                    DatePicker("Date", selection: $subDate, displayedComponents: [.date])
                }

                if store.snapshot.subscriptions[account.id] != nil {
                    Section {
                        Button("Remove Subscription Dates", role: .destructive) {
                            showSubEditor = false
                            Task { await store.deleteSubscription(accountID: account.id) }
                        }
                    }
                }
            }
            .navigationTitle("Subscription Dates")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { showSubEditor = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") {
                        saveSubForm(accountID: account.id)
                        showSubEditor = false
                    }
                }
            }
        }
    }

    private func subtitleText(account: AccountSnapshot) -> String {
        var parts = [ProviderMetadata.title(for: account.provider)]
        if let plan = account.plan, !plan.isEmpty { parts.append(plan) }
        return parts.joined(separator: " · ")
    }

    private func loadSubForm(_ sub: SubscriptionRecord?) {
        if let sub {
            subPlan = sub.planName ?? ""
            subStatus = sub.status
            subCycle = sub.billingCycle
            subDate = sub.effectiveDate ?? Date().addingTimeInterval(30 * 86_400)
            if let minor = sub.priceMinor {
                subPriceText = String(format: "%.2f", minor / pow(10, Double(sub.exponent)))
            } else {
                subPriceText = ""
            }
        } else {
            subPlan = ""
            subStatus = .active
            subCycle = .monthly
            subDate = Date().addingTimeInterval(30 * 86_400)
            subPriceText = ""
        }
    }

    private func saveSubForm(accountID: String) {
        let trimmed = subPlan.trimmingCharacters(in: .whitespacesAndNewlines)
        let price = Double(subPriceText.replacingOccurrences(of: "$", with: "").trimmingCharacters(in: .whitespaces))
        let record = SubscriptionRecord(
            id: accountID,
            planName: trimmed.isEmpty ? nil : trimmed,
            status: subStatus,
            billingCycle: subCycle,
            renewsAt: subStatus == .active ? subDate : nil,
            endsAt: subStatus == .active ? nil : subDate,
            priceMinor: price.map { $0 * 100 },
            currency: "USD",
            exponent: 2
        )
        Task { await store.upsertSubscription(record) }
    }

    private func proxyResetDialogTitle(for account: AccountSnapshot) -> String {
        account.provider == .codex ? "Spend 1 Codex Banked Reset?" : "Spend 1 Claude Banked Reset?"
    }

    private func proxyResetDialogMessage(for account: AccountSnapshot) -> String {
        if account.provider == .codex {
            return "Claims the selected Codex reset credit through TeamClaude on your Mac. This cannot be undone."
        }
        return "Claims the selected reset grant through TeamClaude on your Mac. This cannot be undone."
    }

    private func grantTitle(_ grant: ClaudeResetGrant) -> String {
        if let label = grant.label, !label.isEmpty {
            return "\(label) · \(grant.resetsLeft) left"
        }
        return "\(grant.kind.title) reset · \(grant.resetsLeft) left"
    }
}

private struct ExtraUsageEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    var accountID: String
    var label: String
    @State private var allow: Bool
    @State private var capText: String
    var onSave: (Bool, Double?) -> Void

    init(accountID: String, label: String, initialAllow: Bool, initialCapText: String,
         onSave: @escaping (Bool, Double?) -> Void) {
        self.accountID = accountID
        self.label = label
        self._allow = State(initialValue: initialAllow)
        self._capText = State(initialValue: initialCapText)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Extra Usage Fallback for \(label)") {
                    Toggle("Allow Extra Usage", isOn: $allow)
                    if allow {
                        TextField("Monthly Spend Cap (optional, USD)", text: $capText)
                            .keyboardType(.decimalPad)
                    }
                }
            }
            .navigationTitle("Extra Usage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") {
                        let cap = allow ? Double(capText.trimmingCharacters(in: .whitespacesAndNewlines)) : nil
                        onSave(allow, cap)
                        dismiss()
                    }
                }
            }
        }
    }
}
