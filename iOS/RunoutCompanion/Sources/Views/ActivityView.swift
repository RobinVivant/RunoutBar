import Charts
import RunoutDomain
import SwiftUI

struct ActivityView: View {
    @Environment(CompanionStore.self) private var store
    @State private var windowDays: Double = 3

    private struct ChartPoint: Identifiable {
        let id = UUID()
        var accountID: String
        var label: String
        var colorHex: String
        var date: Date
        var used: Double
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    sessionSummaryCard
                    usageHistoryChartCard
                    runwayBreakdownCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .scrollIndicators(.hidden)
            .refreshable {
                await store.refreshNow(forceMacRefresh: true)
            }
            .navigationTitle("Activity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    ConnectionStatusPill(status: store.connectionStatus)
                }
            }
        }
    }

    private var sessionSummaryCard: some View {
        GlassCard(cornerRadius: 22, padding: 16) {
            HStack(spacing: 14) {
                statBlock(
                    value: "\(store.snapshot.activeSessions)",
                    label: "Active sessions",
                    color: store.snapshot.activeSessions > 0 ? RunoutPalette.ok : .secondary
                )
                Divider().frame(height: 36)
                statBlock(
                    value: "\(store.snapshot.knownSessions)",
                    label: "Known",
                    color: .primary
                )
                Divider().frame(height: 36)
                statBlock(
                    value: "\(store.snapshot.accounts.count)",
                    label: "Accounts",
                    color: .primary
                )
            }
        }
    }

    private func statBlock(value: String, label: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.title2.weight(.bold).monospacedDigit())
                .foregroundStyle(color)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var usageHistoryChartCard: some View {
        let now = Date()
        let cutoff = now.addingTimeInterval(-windowDays * 86_400)
        let points = chartPoints(since: cutoff)
        let threshold = store.snapshot.proxy.threshold

        return GlassCard(cornerRadius: 22, padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Weekly Quota History")
                        .font(.headline.weight(.semibold))
                    Spacer()
                    Picker("Range", selection: $windowDays) {
                        Text("24h").tag(1.0)
                        Text("3d").tag(3.0)
                        Text("7d").tag(7.0)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 150)
                }

                if points.isEmpty {
                    Text("Not enough history samples recorded yet.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 160)
                } else {
                    Chart {
                        RuleMark(y: .value("Threshold", threshold))
                            .foregroundStyle(RunoutPalette.amber.opacity(0.6))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))

                        ForEach(points) { pt in
                            LineMark(
                                x: .value("Time", pt.date),
                                y: .value("Used", pt.used)
                            )
                            .foregroundStyle(by: .value("Account", pt.label))
                            .interpolationMethod(.monotone)
                        }
                    }
                    .chartYScale(domain: 0...100)
                    .chartForegroundStyleScale(
                        domain: legendDomain,
                        range: legendRange
                    )
                    .frame(height: 210)
                }
            }
        }
    }

    private var runwayBreakdownCard: some View {
        let now = Date()
        return GlassCard(cornerRadius: 22, padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Burn Pace & Work-Week Runway")
                    .font(.headline.weight(.semibold))

                ForEach(store.globalRunOut.lanes) { entry in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(entry.lane.title)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            GlassPill(
                                text: stateTitle(entry.runOut?.state),
                                color: RunoutPalette.runOutState(entry.runOut?.state)
                            )
                        }
                        if let runOut = entry.runOut {
                            HStack {
                                Text(paceLine(runOut))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if let at = runOut.shownDate(now: now) {
                                    Text("out \(Format.dayTime(at))")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } else if let left = entry.weeklyLeft {
                            Text("\(Format.percent(left)) weekly left")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if entry.id != store.globalRunOut.lanes.last?.id {
                        Divider().opacity(0.35)
                    }
                }
            }
        }
    }

    private func chartPoints(since cutoff: Date) -> [ChartPoint] {
        var pts: [ChartPoint] = []
        for account in store.snapshot.accounts {
            let id = store.snapshot.identity(for: account.id)
            let samples = store.history.samples(account.id).filter { $0.time >= cutoff }
            for sample in samples {
                if let val = sample.values["7d"] ?? sample.values["5h"] {
                    pts.append(ChartPoint(
                        accountID: account.id,
                        label: id.label,
                        colorHex: id.color,
                        date: sample.time,
                        used: val
                    ))
                }
            }
        }
        return pts.sorted { $0.date < $1.date }
    }

    private var legendDomain: [String] {
        store.snapshot.accounts.map { store.snapshot.identity(for: $0.id).label }
    }

    private var legendRange: [Color] {
        store.snapshot.accounts.map { Color(hex: store.snapshot.identity(for: $0.id).color) }
    }

    private func stateTitle(_ state: PoolRunOut.State?) -> String {
        switch state {
        case .critical: return "Critical"
        case .short: return "Short"
        case .lasts: return "Lasts"
        case .idle, nil: return "Idle"
        }
    }

    private func paceLine(_ runOut: PoolRunOut) -> String {
        let rate = String(format: "%.1f%%/wh", runOut.ratePerWorkHour)
        if let budget = runOut.budgetPerWorkHour {
            return "\(rate) burn · budget \(String(format: "%.1f%%/wh", budget))"
        }
        return "\(rate) burn"
    }
}
