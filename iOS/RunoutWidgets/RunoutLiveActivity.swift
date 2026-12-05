#if canImport(ActivityKit)
import ActivityKit
import RunoutDomain
import SwiftUI
import WidgetKit

struct RunoutLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RunoutActivityAttributes.self) { context in
            lockScreenView(context: context)
                .activityBackgroundTint(Color.black.opacity(0.45))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            let accent = tintColor(for: state)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.accountLabel)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(accent)
                        Text(context.attributes.hostName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        if let spend = state.spendText {
                            Text(spend)
                                .font(.headline.weight(.bold).monospacedDigit())
                                .foregroundStyle(accent)
                        } else if let used = state.usedPercent {
                            Text("\(Int(max(0, 100 - used).rounded()))% left")
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .foregroundStyle(accent)
                        }
                        if let reset = state.resetsAt {
                            Text(reset, style: .relative)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(state.headline)
                            .font(.subheadline.weight(.semibold))
                        Text(state.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } compactLeading: {
                Image(systemName: state.mode == .billing ? "creditcard.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(accent)
            } compactTrailing: {
                if let spend = state.spendText {
                    Text(spend)
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(accent)
                } else if let used = state.usedPercent {
                    Text("\(Int(max(0, 100 - used).rounded()))%")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(accent)
                }
            } minimal: {
                Image(systemName: state.mode == .billing ? "creditcard.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(accent)
            }
            .widgetURL(URL(string: "runoutbar://usage"))
        }
    }

    private func lockScreenView(context: ActivityViewContext<RunoutActivityAttributes>) -> some View {
        let state = context.state
        let accent = tintColor(for: state)
        return HStack(spacing: 12) {
            Image(systemName: state.mode == .billing ? "creditcard.fill" : "exclamationmark.triangle.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(accent)

            VStack(alignment: .leading, spacing: 2) {
                Text(state.headline)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                Text(state.detail)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.75))
            }

            Spacer()

            if let reset = state.resetsAt ?? state.runOutAt {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(state.mode == .billing ? "Resets" : "Out in")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.65))
                    Text(reset, style: .relative)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(accent)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func tintColor(for state: LiveActivityContent) -> Color {
        switch state.mode {
        case .billing: return Color(red: 0.75, green: 0.35, blue: 0.95)
        case .criticalRunway: return Color(red: 1.00, green: 0.27, blue: 0.23)
        }
    }
}
#endif
