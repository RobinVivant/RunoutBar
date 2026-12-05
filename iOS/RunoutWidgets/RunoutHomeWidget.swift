import AppIntents
import RunoutDomain
import SwiftUI
import WidgetKit

struct RunoutWidgetEntry: TimelineEntry {
    var date: Date
    var snapshot: WidgetSnapshot
    var isPlaceholder: Bool
}

struct RunoutTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> RunoutWidgetEntry {
        let demo = DemoSnapshot.make()
        let widget = WidgetSnapshot.from(demo.snapshot, history: demo.history)
        return RunoutWidgetEntry(date: Date(), snapshot: widget, isPlaceholder: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (RunoutWidgetEntry) -> Void) {
        if context.isPreview {
            completion(placeholder(in: context))
            return
        }
        let cached = AppGroupStore.loadWidgetSnapshot()
        let snap = cached ?? {
            let demo = DemoSnapshot.make()
            return WidgetSnapshot.from(demo.snapshot, history: demo.history)
        }()
        completion(RunoutWidgetEntry(date: Date(), snapshot: snap, isPlaceholder: cached == nil))
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<RunoutWidgetEntry>) -> Void) {
        Task {
            let fetched = await CompanionAPIClient.fetchWidgetSnapshot(timeout: 5)
            let snap: WidgetSnapshot
            let isPlaceholder: Bool
            if let live = fetched ?? AppGroupStore.loadWidgetSnapshot() {
                snap = live
                isPlaceholder = false
            } else {
                let demo = DemoSnapshot.make()
                snap = WidgetSnapshot.from(demo.snapshot, history: demo.history)
                isPlaceholder = true
            }

            let now = Date()
            var entries: [RunoutWidgetEntry] = []
            for step in 0..<8 {
                let entryDate = now.addingTimeInterval(Double(step) * 15 * 60)
                entries.append(RunoutWidgetEntry(date: entryDate, snapshot: snap, isPlaceholder: isPlaceholder))
            }
            let nextRefresh = now.addingTimeInterval(30 * 60)
            completion(Timeline(entries: entries, policy: .after(nextRefresh)))
        }
    }
}

struct RunoutHomeWidget: Widget {
    let kind: String = "RunoutHomeWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: RunoutTimelineProvider()) { entry in
            RunoutWidgetEntryView(entry: entry)
                .containerBackground(for: .widget) {
                    LinearGradient(
                        colors: [
                            Color(red: 0.05, green: 0.11, blue: 0.21),
                            Color(red: 0.03, green: 0.06, blue: 0.13),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }
        }
        .configurationDisplayName("Runout Usage")
        .description("Live quota runway, account bars, and alerts from your Mac.")
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .systemLarge,
            .accessoryInline,
            .accessoryCircular,
            .accessoryRectangular,
        ])
    }
}

private struct RunoutWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    var entry: RunoutWidgetEntry

    var body: some View {
        switch family {
        case .systemSmall:
            smallView
                .widgetURL(URL(string: "runoutbar://usage"))
        case .systemMedium:
            mediumView
                .widgetURL(URL(string: "runoutbar://usage"))
        case .systemLarge:
            largeView
                .widgetURL(URL(string: "runoutbar://usage"))
        case .accessoryInline:
            inlineView
                .widgetURL(URL(string: "runoutbar://usage"))
        case .accessoryCircular:
            circularView
                .widgetURL(URL(string: "runoutbar://usage"))
        case .accessoryRectangular:
            rectangularView
                .widgetURL(URL(string: "runoutbar://usage"))
        @unknown default:
            smallView
        }
    }

    private var primaryLane: WidgetLaneSummary? {
        entry.snapshot.lanes.first
    }

    private var statusColor: Color {
        if !entry.snapshot.proxyUp { return Color(red: 1, green: 0.27, blue: 0.23) }
        if entry.snapshot.billingAccount != nil { return Color(red: 0.75, green: 0.35, blue: 0.95) }
        switch entry.snapshot.globalState {
        case .critical: return Color(red: 1, green: 0.27, blue: 0.23)
        case .short: return Color(red: 1, green: 0.62, blue: 0.04)
        case .lasts, .idle: return Color(red: 0.19, green: 0.82, blue: 0.35)
        }
    }

    // MARK: - Home Screen Families

    private var smallView: some View {
        let lane = entry.snapshot.lanes.min { ($0.weeklyLeft ?? 100) < ($1.weeklyLeft ?? 100) } ?? primaryLane
        let leftPct = lane?.weeklyLeft
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                Text(entry.snapshot.hostName)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
                Spacer()
                Button(intent: RefreshRunoutIntent()) {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 0)

            Text(leftPct.map { "\(Int($0.rounded()))%" } ?? "—")
                .font(.system(size: 34, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white)

            Text("\(lane?.title ?? "Quota") left")
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.72))

            if let warn = entry.snapshot.warningText {
                Text(warn)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(statusColor)
                    .lineLimit(1)
            } else {
                Text(entry.snapshot.asOf, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .padding(2)
    }

    private var mediumView: some View {
        let topAccounts = Array(entry.snapshot.accounts.prefix(3))
        let headline = entry.snapshot.warningText ?? runwayHeadline
        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Circle().fill(statusColor).frame(width: 8, height: 8)
                    Text(entry.snapshot.hostName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if let lane = entry.snapshot.lanes.first, let left = lane.weeklyLeft {
                    Text("\(Int(left.rounded()))%")
                        .font(.system(size: 32, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                    Text("\(lane.title) left")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.7))
                }
                Text(headline)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(statusColor)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Spacer()
                    Button(intent: RefreshRunoutIntent()) {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .buttonStyle(.plain)
                }
                ForEach(topAccounts) { acct in
                    compactAccountBar(acct)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(2)
    }

    private var largeView: some View {
        let shownAccounts = Array(entry.snapshot.accounts.prefix(5))
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Circle().fill(statusColor).frame(width: 9, height: 9)
                Text(entry.snapshot.hostName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Text("· \(entry.snapshot.activeSessions) active")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.68))
                Spacer()
                Button(intent: RefreshRunoutIntent()) {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.8))
                }
                .buttonStyle(.plain)
            }

            if !entry.snapshot.lanes.isEmpty {
                HStack(spacing: 8) {
                    ForEach(entry.snapshot.lanes.prefix(3)) { lane in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(lane.title)
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.65))
                                .lineLimit(1)
                            Text(lane.weeklyLeft.map { "\(Int($0.rounded()))%" } ?? "—")
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }

            Divider().overlay(Color.white.opacity(0.14))

            VStack(spacing: 9) {
                ForEach(shownAccounts) { acct in
                    if let url = URL(string: "runoutbar://account/\(acct.id)") {
                        Link(destination: url) {
                            compactAccountBar(acct)
                        }
                    } else {
                        compactAccountBar(acct)
                    }
                }
            }

            Spacer(minLength: 0)

            HStack {
                Text(entry.snapshot.warningText ?? runwayHeadline)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(statusColor)
                    .lineLimit(1)
                Spacer()
                Text(entry.snapshot.asOf, style: .time)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
        .padding(2)
    }

    private func compactAccountBar(_ acct: WidgetAccountSummary) -> some View {
        let leftPct = acct.weeklyUsed.map { max(0, 100 - $0) }
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(acct.letter)
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 16, height: 16)
                    .background(Color(hexHex: acct.colorHex), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                Text(acct.label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer()
                if acct.billing, let spend = acct.spendSummary {
                    Text(spend)
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Color(red: 0.75, green: 0.35, blue: 0.95))
                } else {
                    Text(acct.stale ? "stale" : (leftPct.map { "\(Int($0.rounded()))%" } ?? "—"))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.9))
                }
            }
            GeometryReader { geo in
                let fraction = acct.stale ? 0 : min(1, max(0, (acct.weeklyUsed ?? 0) / 100))
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.14))
                    Capsule()
                        .fill(Color(hexHex: acct.colorHex))
                        .frame(width: geo.size.width * fraction)
                }
            }
            .frame(height: 5)
        }
    }

    // MARK: - Lock Screen Families

    private var inlineView: some View {
        let lane = primaryLane
        let pct = lane?.weeklyLeft.map { "\(Int($0.rounded()))%" } ?? "—"
        let title = entry.snapshot.warningText ?? "\(lane?.title ?? "Runout") \(pct) left"
        return Label(title, systemImage: entry.snapshot.proxyUp ? "gauge.medium" : "exclamationmark.triangle")
    }

    private var circularView: some View {
        let left = (primaryLane?.weeklyLeft ?? 0) / 100
        return Gauge(value: min(1, max(0, left))) {
            Text(primaryLane?.title ?? "Quota")
        } currentValueLabel: {
            Text("\(Int((left * 100).rounded()))%")
                .font(.caption2.weight(.bold).monospacedDigit())
        }
        .gaugeStyle(.accessoryCircular)
    }

    private var rectangularView: some View {
        let top = Array(entry.snapshot.accounts.prefix(2))
        return VStack(alignment: .leading, spacing: 2) {
            Text(entry.snapshot.warningText ?? runwayHeadline)
                .font(.caption.weight(.bold))
                .lineLimit(1)
            ForEach(top) { acct in
                let left = acct.weeklyUsed.map { "\(Int(max(0, 100 - $0).rounded()))%" } ?? "—"
                HStack {
                    Text(acct.label)
                    Spacer()
                    Text(acct.stale ? "stale" : "\(left) left")
                        .monospacedDigit()
                }
                .font(.caption2)
            }
        }
    }

    private var runwayHeadline: String {
        switch entry.snapshot.globalState {
        case .critical: return "Runway critical"
        case .short: return "Running short"
        case .lasts: return "On track"
        case .idle: return "Idle · steady"
        }
    }
}

private extension Color {
    init(hexHex: String) {
        let cleaned = hexHex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        let value = UInt64(cleaned, radix: 16) ?? 0x8e8e93
        self.init(
            .sRGB,
            red: Double((value >> 16) & 0xff) / 255,
            green: Double((value >> 8) & 0xff) / 255,
            blue: Double(value & 0xff) / 255
        )
    }
}
