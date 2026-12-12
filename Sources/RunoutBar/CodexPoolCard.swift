import SwiftUI
import RunoutCore

/// TeamClaude owns sign-ins and rotation. Runout Bar selects its provider for new CLI sessions.
struct CodexPoolCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: "terminal").foregroundStyle(.secondary)
                    Text("Codex pool").font(.system(size: 12, weight: .semibold))
                    if model.codexRouting == .pooled {
                        Pill(text: "active", color: Palette.ok, symbol: "checkmark")
                    } else if model.codexRouting == .external {
                        Pill(text: "external", color: .secondary, symbol: "arrow.up.right")
                    }
                    Spacer(minLength: 4)
                    Toggle("Automatic", isOn: Binding(get: { model.automaticCodexPooling },
                        set: { enabled in Task { await model.setAutomaticCodexPooling(enabled) } }))
                        .toggleStyle(.switch).controlSize(.mini).font(.system(size: 11))
                        .disabled(model.refreshing)
                        .accessibilityLabel("Automatic Codex pooling")
                        .help("Use TeamClaude for new Codex sessions with two or more subscriptions. "
                              + "Turning this off restores the previous default set by Runout Bar.")
                }
                Text(detail).font(.system(size: 10.5))
                    .foregroundStyle(model.codexRoutingError == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Palette.amber))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    if !model.codexPool.isEmpty {
                        preferredAccount
                    }
                    Spacer(minLength: 2)
                    if model.codexReloadPending {
                        Button("Retry Reload") { Task { await model.retryCodexReload() } }
                            .buttonStyle(ActionButtonStyle(compact: true))
                    } else {
                        ReconnectControl(signIn: AppModel.newCodexAccount, title: "Add Codex")
                            .disabled(!model.proxy.up)
                    }
                }
                ReconnectStatus(signIn: AppModel.newCodexAccount)
            }
        }
    }

    private var detail: String {
        if let message = model.codexRoutingError { return message }
        if !model.proxy.up { return "Proxy offline. Routing settings are unchanged." }
        if !model.automaticCodexPooling { return "Automatic routing is off. Your Codex settings control new sessions." }
        let count = model.proxy.codexSignIns.count
        if model.codexRouting == .external { return "Your Codex provider already uses TeamClaude." }
        if count >= 2, model.codexRouting == .pooled {
            return "\(count) subscriptions. TeamClaude rotates new Codex sessions as limits approach."
        }
        if count >= 2 { return "\(count) subscriptions configured. Automatic routing has not been verified." }
        return count == 1
            ? "1 subscription. Add another to route new Codex sessions through TeamClaude automatically."
            : "Add two ChatGPT subscriptions to route new Codex sessions through TeamClaude automatically."
    }

    private var preferredAccount: some View {
        let accounts = model.codexPool
        let current = accounts.first(where: \.routing).map { model.identity($0.id).label } ?? "No current account"
        return Menu {
            ForEach(accounts) { account in
                let name = model.identity(account.id).label
                Button {
                    Task { await model.route(to: account.id) }
                } label: {
                    if account.routing {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(account.switchName == nil ? "\(name) (duplicate name)" : name)
                    }
                }
                .disabled(account.routing || account.switchName == nil)
            }
        } label: {
            Label(current, systemImage: "arrow.triangle.branch").lineLimit(1).truncationMode(.middle)
        }
        .controlSize(.small)
        .disabled(!model.proxy.up)
        .accessibilityLabel("Preferred Codex account")
        .accessibilityValue(current)
        .help("Prefer an account for new Codex requests. Automatic rotation stays on.")
    }
}
