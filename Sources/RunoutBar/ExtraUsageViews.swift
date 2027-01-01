import SwiftUI
import RunoutCore

/// Paid overage ("extra usage") status and local TeamClaude controls for one Claude OAuth account.
struct ExtraUsageCard: View {
    @Environment(AppModel.self) private var model
    var account: AccountSnapshot
    var info: ExtraUsage

    @State private var draftAllow: Bool
    @State private var draftCapText: String
    @State private var initializedFor: String
    @State private var proxyKeyDraft = ""
    @State private var showManualProxyKey = false

    private static let capPresetValues: [Double?] = [50, 200, 1_000, 10_000, nil]

    private var currencyCode: String { info.currency ?? "USD" }

    private var zeroMoney: String {
        Format.money(0, currency: info.currency, exponent: info.exponent)
    }

    private func presetLabel(_ value: Double?) -> String {
        guard let value else { return "None" }
        return Format.money(value, currency: info.currency, exponent: info.exponent, compact: true)
    }

    init(account: AccountSnapshot, info: ExtraUsage) {
        self.account = account
        self.info = info
        _draftAllow = State(initialValue: info.allowed)
        _draftCapText = State(initialValue: TeamClaudeExtraUsageConfig.formatInput(info.maxSpend))
        _initializedFor = State(initialValue: account.id)
    }

    private var parsedDraftCap: Double?? {
        TeamClaudeExtraUsageConfig.parseMaxSpend(draftCapText)
    }

    private var isValidCap: Bool { parsedDraftCap != nil }

    private var effectiveDraftCap: Double? {
        guard let parsed = parsedDraftCap else { return info.maxSpend }
        return parsed
    }

    private var isDirty: Bool {
        if draftAllow != info.allowed { return true }
        guard let parsed = parsedDraftCap else { return true }
        return !capsEqual(parsed, info.maxSpend)
    }

    private var increasesSpendRisk: Bool {
        if !info.allowed && draftAllow { return true }
        guard draftAllow, let parsed = parsedDraftCap else { return false }
        switch (info.maxSpend, parsed) {
        case (let old?, nil): return old >= 0
        case (let old?, let new?): return new > old
        default: return false
        }
    }

    private var isSaving: Bool { model.extraUsageSaving == account.id }

    private var needsProxyKey: Bool {
        model.extraUsageAuthAccount == account.id && model.proxyAuthRequired
    }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 7) {
                header
                if let fraction = info.capFraction, let cap = info.formattedCap {
                    let pctText = fraction > 0 && fraction < 0.01 ? "<1%" : "\(Int((fraction * 100).rounded()))%"
                    VStack(alignment: .leading, spacing: 3) {
                        CapsuleBar(used: fraction * 100, color: barColor)
                        HStack {
                            Text("\(pctText) of \(cap) cap")
                                .font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
                            Spacer()
                            if info.limitMinor == nil, info.maxSpend != nil {
                                Text("local cap · unlimited seat")
                                    .font(.system(size: 9.5)).foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
                statusCallouts
                if model.canEditLocalTeamClaudeConfig || model.demo {
                    Divider()
                    localControls
                } else {
                    Divider()
                    remoteSnippetSection
                }
            }
        }
        .onChange(of: account.id) { _, newID in
            syncFromModel(accountID: newID)
        }
        .onChange(of: info) { _, newInfo in
            if !isSaving && !isDirty {
                draftAllow = newInfo.allowed
                draftCapText = TeamClaudeExtraUsageConfig.formatInput(newInfo.maxSpend)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("Extra usage").font(.system(size: 12, weight: .semibold))
            Text(info.formattedUsed ?? (info.isRead ? zeroMoney : "—"))
                .font(.system(size: 20, weight: .bold, design: .rounded)).monospacedDigit()
                .foregroundStyle(headlineColor)
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 2) {
                statePill
                Text(capSubtitle)
                    .font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }

    private var isLive: Bool { model.isLive(account) }

    private var statePill: some View {
        if !isLive {
            return Pill(text: model.proxy.up ? "Stale" : "Offline", color: .secondary, symbol: "clock")
        }
        switch info.state {
        case .billing:
            return Pill(text: "On credits", color: Palette.amber, symbol: "dollarsign.circle.fill")
        case .spendCapped:
            return Pill(text: "Cap reached", color: Palette.amber, symbol: "creditcard.fill")
        case .unread:
            return Pill(text: "Not read yet", color: Palette.amber, symbol: "creditcard")
        case .outOfCredits where info.creditsUnconfirmed(at: model.now):
            return Pill(text: "Unknown", color: Palette.amber, symbol: "questionmark.circle")
        case .outOfCredits:
            let label = info.billingUnavailable && info.disabledReason != "out_of_credits"
                ? "Billing error" : "Out of credits"
            return Pill(text: label, color: Palette.red, symbol: "exclamationmark.triangle.fill")
        case .armed:
            return Pill(text: "Armed", color: Palette.ok, symbol: "checkmark.shield.fill")
        case .availableNotArmed:
            return Pill(text: "Off in proxy", color: Palette.amber, symbol: "creditcard")
        case .off:
            let raw = info.disabledReason?.isEmpty == false ? info.disabledReason : nil
            let label = raw?.replacingOccurrences(of: "_", with: " ") ?? "Off"
            return Pill(text: label.prefix(1).uppercased() + label.dropFirst(), color: .secondary, symbol: "creditcard")
        }
    }

    private var capSubtitle: String {
        if let note = info.agedNote(at: model.now) {
            return ["as read \(note)", info.formattedCompactCap.map { "cap \($0)" }].compactMap { $0 }
                .joined(separator: " · ")
        }
        if let cap = info.formattedCap {
            return "cap \(cap)"
        }
        if info.enabled && info.limitMinor == nil {
            return "unlimited seat"
        }
        return "this month"
    }

    private var headlineColor: Color {
        guard isLive, !info.creditsUnconfirmed(at: model.now) else { return .secondary }
        if info.state == .billing || info.state == .outOfCredits { return Palette.red }
        if info.state == .spendCapped { return Palette.amber }
        if info.hasSpend { return Palette.amber }
        return .primary
    }

    private var barColor: Color {
        guard isLive else { return .secondary }
        if info.state == .billing || info.state == .spendCapped || info.state == .outOfCredits { return Palette.red }
        if (info.capFraction ?? 0) >= 0.8 { return Palette.amber }
        return Color.accentColor
    }

    @ViewBuilder
    private var statusCallouts: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !isLive {
                let reason = model.proxy.up ? "readings are stale" : "TeamClaude is offline"
                Callout(symbol: "clock", color: .secondary,
                        text: "Live billing status unavailable while \(reason).")
            } else if info.state == .billing {
                Callout(symbol: "dollarsign.circle.fill", color: Palette.red,
                        text: "Serving on paid extra usage now. TeamClaude switches back once any Claude account resets.")
            } else if info.creditsUnconfirmed(at: model.now) {
                Callout(symbol: "questionmark.circle.fill", color: Palette.amber,
                        text: "No credits \(info.agedNote(at: model.now) ?? "earlier"), and no usage check has succeeded "
                            + "since. TeamClaude does not use credits added later until one does.")
            } else if info.state == .unread {
                Callout(symbol: "creditcard", color: .secondary,
                        text: "TeamClaude has not read this account's spending yet. It may use the credits.")
            } else if info.state == .outOfCredits {
                let text = info.billingUnavailable && info.disabledReason != "out_of_credits"
                    ? "Anthropic returned a billing error; paid fallback is paused until credits are restored."
                    : "Org or account extra-usage credits are empty. Top up org credits in Claude to resume paid fallback."
                Callout(symbol: "exclamationmark.triangle.fill", color: Palette.red, text: text)
            } else if info.state == .spendCapped {
                Callout(symbol: "hand.raised.fill", color: Palette.amber,
                        text: "Monthly spend cap reached. Only included quota is served until the month resets.")
            } else if info.state == .armed {
                Callout(symbol: "arrow.triangle.branch", color: .secondary,
                        text: "Drains free quota to 100% across the pool first, then bills this account.")
            } else if info.state == .availableNotArmed {
                Callout(symbol: "creditcard.fill", color: Palette.amber,
                        text: "Credits are enabled on this Claude account, but TeamClaude isn't allowed to bill it yet.")
            } else if let reason = info.disabledReason, !reason.isEmpty {
                Callout(symbol: "info.circle", color: .secondary,
                        text: "Extra usage is off upstream (\(reason.replacingOccurrences(of: "_", with: " "))).")
            } else if info.userDisabled {
                Callout(symbol: "info.circle", color: .secondary,
                        text: "Extra usage is switched off in this account's Claude settings.")
            }

            if info.enabled && info.limitMinor == nil && info.allowed && info.maxSpend == nil {
                Callout(symbol: "exclamationmark.triangle.fill", color: Palette.amber,
                        text: "Org seat limit is unlimited and no local TeamClaude max spend is set.")
            }
            if model.proxy.probeInterval == 0 && (info.maxSpend != nil || effectiveDraftCap != nil) {
                Callout(symbol: "exclamationmark.triangle.fill", color: Palette.amber,
                        text: "Usage check is Off in Sources; max spend only updates when the probe runs.")
            }
        }
    }

    private var localControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            Toggle(isOn: $draftAllow) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Allow paid fallback").font(.system(size: 11.5, weight: .semibold))
                    Text("Use extra usage once all included Claude quota hits 100%")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(isSaving)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("Max spend (\(currencyCode))").font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary)
                    Spacer()
                    TextField("Unlimited", text: $draftCapText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(width: 110)
                        .disabled(isSaving)
                        .onSubmit {
                            if isDirty && isValidCap && !increasesSpendRisk { applyChanges() }
                        }
                }
                HStack(spacing: 4) {
                    ForEach(Array(Self.capPresetValues.enumerated()), id: \.offset) { _, value in
                        let selected = isValidCap && capsEqual(effectiveDraftCap, value)
                        Button(presetLabel(value)) {
                            draftCapText = TeamClaudeExtraUsageConfig.formatInput(value)
                        }
                        .buttonStyle(ActionButtonStyle(prominent: selected, compact: true))
                        .font(.system(size: 10, weight: .medium))
                        .disabled(isSaving)
                    }
                    Spacer(minLength: 0)
                }
            }

            if !isValidCap {
                Callout(symbol: "exclamationmark.triangle.fill", color: Palette.amber,
                        text: "Enter a non-negative amount in \(currencyCode) (for example 200 or 10k), or leave blank for no cap.")
            }

            if isDirty && isValidCap && !isSaving {
                if increasesSpendRisk {
                    let capNote = effectiveDraftCap.map {
                        "capped at \(Format.money($0, currency: info.currency, exponent: info.exponent)) / mo"
                    } ?? "with no local cap"
                    Callout(symbol: "exclamationmark.triangle.fill", color: Palette.amber,
                            text: "Real money can be billed past 100% of included quota (\(capNote)).")
                }
                HStack(spacing: 6) {
                    Button("Cancel") {
                        draftAllow = info.allowed
                        draftCapText = TeamClaudeExtraUsageConfig.formatInput(info.maxSpend)
                    }
                    .buttonStyle(ActionButtonStyle(compact: true))
                    .fixedSize()
                    Spacer(minLength: 0)
                    Button(applyButtonTitle) { applyChanges() }
                        .buttonStyle(ActionButtonStyle(prominent: true, tint: increasesSpendRisk ? Palette.amber : .accentColor,
                                                       compact: true))
                        .fixedSize()
                }
            }

            if isSaving {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Updating TeamClaude and reloading…").font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
            }

            if let error = model.extraUsageError[account.id], !isSaving {
                Callout(symbol: "exclamationmark.triangle.fill", color: Palette.amber, text: error)
            }

            if needsProxyKey && !isSaving {
                proxyKeyReloadPrompt
            }
        }
    }

    private var applyButtonTitle: String {
        if !info.allowed && draftAllow { return "Enable Paid Fallback" }
        if info.allowed && !draftAllow { return "Disable Paid Fallback" }
        return "Save & Reload"
    }

    @ViewBuilder
    private var proxyKeyReloadPrompt: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.canImportLocalProxyKey {
                Button("Use Local Key & Reload") {
                    model.importLocalProxyApiKey()
                }
                .buttonStyle(ActionButtonStyle(prominent: true))
                .help("Reads only proxy.apiKey from your local TeamClaude config and reloads the proxy.")
                Button(showManualProxyKey ? "Hide manual key entry" : "Or enter key manually…") {
                    showManualProxyKey.toggle()
                }
                .buttonStyle(LinkButtonStyle())
                .font(.system(size: 10))
            }
            if !model.canImportLocalProxyKey || showManualProxyKey {
                HStack(spacing: 6) {
                    SecureField("Proxy API key (tc-...)", text: $proxyKeyDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))
                        .onSubmit { submitProxyKey() }
                    Button("Save & Reload") { submitProxyKey() }
                        .buttonStyle(ActionButtonStyle(prominent: !model.canImportLocalProxyKey, compact: true))
                        .fixedSize()
                        .disabled(proxyKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            if let keyErr = model.proxyKeyError {
                Callout(symbol: "exclamationmark.triangle.fill", color: Palette.amber, text: keyErr)
            }
        }
    }

    private var remoteSnippetSection: some View {
        let isLocal = ProxyKeyStore.isLocalDashboard(model.config.dashboard)
        let message = isLocal
            ? "No local TeamClaude config file was found. Edit allowExtraUsage / maxSpend in your proxy config and reload."
            : "This proxy is remote. Edit allowExtraUsage / maxSpend in its TeamClaude config and reload."
        return VStack(alignment: .leading, spacing: 6) {
            Callout(symbol: isLocal ? "doc.text" : "network", color: .secondary, text: message)
            Button("Copy Config Snippet") {
                let snippet = TeamClaudeExtraUsageConfig.configSnippet(
                    account: account.id,
                    settings: .init(allowExtraUsage: true, maxSpend: info.maxSpend ?? 200)
                )
                model.copy(snippet)
            }
            .buttonStyle(ActionButtonStyle(compact: true))
        }
    }

    private func applyChanges() {
        guard let parsedCap = parsedDraftCap else { return }
        let targetID = account.id
        let allow = draftAllow
        Task {
            let ok = await model.updateExtraUsage(account: targetID, allow: allow, maxSpend: parsedCap)
            if ok && account.id == targetID {
                draftAllow = allow
                draftCapText = TeamClaudeExtraUsageConfig.formatInput(parsedCap)
            }
        }
    }

    private func submitProxyKey() {
        let trimmed = proxyKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        proxyKeyDraft = ""
        showManualProxyKey = false
        model.saveProxyApiKey(trimmed)
    }

    private func syncFromModel(accountID: String) {
        guard initializedFor != accountID else { return }
        initializedFor = accountID
        draftAllow = info.allowed
        draftCapText = TeamClaudeExtraUsageConfig.formatInput(info.maxSpend)
    }

    private func capsEqual(_ a: Double?, _ b: Double?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case (let x?, let y?):
            return TeamClaudeExtraUsageConfig.normalizeMaxSpend(x) == TeamClaudeExtraUsageConfig.normalizeMaxSpend(y)
        default: return false
        }
    }
}

/// Prepaid monthly API credit card for an Anthropic API-key account (`accounts[].credit`).
struct PrepaidCreditCard: View {
    @Environment(AppModel.self) private var model
    var account: AccountSnapshot
    var credit: PrepaidCredit

    var body: some View {
        let barColor: Color = credit.isExceeded ? Palette.red
            : (credit.usedFraction ?? 0) >= 0.85 ? Palette.amber : Color.accentColor
        Card {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Prepaid credit").font(.system(size: 12, weight: .semibold))
                    Text(credit.compactBalance)
                        .font(.system(size: 20, weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(credit.isExceeded ? Palette.red : .primary)
                    Spacer()
                    if let end = credit.cycleEnd {
                        VStack(alignment: .trailing, spacing: 0) {
                            Text("renews \(Format.day(end))").font(.system(size: 10.5))
                            Text("in \(Format.until(end, now: model.now))").font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        .monospacedDigit()
                    }
                }
                if let usedPct = credit.usedPercent {
                    CapsuleBar(used: min(100, max(0, usedPct)), color: barColor)
                }
                if let spent = credit.spentMajor, let total = credit.amountMajor {
                    let prefix = credit.isEstimate ? "~" : ""
                    let spentText = Format.money(spent, currency: credit.currency, exponent: credit.exponent)
                    let totalText = Format.money(total, currency: credit.currency, exponent: credit.exponent)
                    Callout(symbol: "dollarsign.circle", color: .secondary,
                            text: "\(prefix)\(spentText) of \(totalText) used this cycle (\(credit.sourceLabel))")
                }
                if credit.incomplete {
                    Callout(symbol: "exclamationmark.triangle.fill", color: Palette.amber,
                            text: "Some replies used models absent from TeamClaude's local price table; estimate is a floor.")
                }
                if let err = credit.errorMessage {
                    Callout(symbol: "exclamationmark.triangle.fill", color: Palette.amber, text: err)
                }
            }
        }
    }
}
