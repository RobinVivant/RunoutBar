import Foundation

public enum Tier: String, Codable, Sendable, Comparable {
    case ok, high, full

    public static func < (a: Tier, b: Tier) -> Bool {
        let order: [Tier] = [.ok, .high, .full]
        return order.firstIndex(of: a)! < order.firstIndex(of: b)!
    }
}

public enum Levels {
    public static let high: Double = 90
    /// TeamClaude's default switch threshold: the account leaves rotation.
    public static let full: Double = 98
    public static let staleAfter: TimeInterval = 180
    /// How long the last reading still counts while the provider rate-limits the usage checks, which can
    /// go on for hours. An idle account's weekly figure hardly moves in that time, and traffic through
    /// the proxy refreshes the others.
    public static let heldFor: TimeInterval = 12 * 3600
    /// A reading older than this is shown with its time.
    public static let agedAfter: TimeInterval = 600

    /// Stale cutoff for a proxy that checks usage every `probeInterval` seconds (0 means off):
    /// one missed check is tolerated, so a 5 or 10 minute interval does not grey out idle accounts.
    public static func staleAfter(probeInterval: Int) -> TimeInterval {
        probeInterval > 0 ? max(staleAfter, Double(probeInterval) * 2 + 60) : staleAfter
    }

    public static func tier(_ used: Double, full: Double = Levels.full) -> Tier {
        used >= full ? .full : used >= high ? .high : .ok
    }
}

extension AccountSnapshot {
    public func isStale(at now: Date) -> Bool {
        if error != nil { return true }
        guard let fetchedAt else { return true }
        return now.timeIntervalSince(fetchedAt) > staleAfter
    }

    /// The reading still counts, but is old enough to say when it was taken.
    public func isAged(at now: Date) -> Bool {
        guard !isStale(at: now), let fetchedAt else { return false }
        return now.timeIntervalSince(fetchedAt) > Levels.agedAfter
    }

    /// The fullest window as last read, for a stale account. A window that has reset since says nothing.
    public func lastKnownPeak(at now: Date) -> Double? {
        readings.filter { $0.isCurrent(at: now) }.compactMap(\.used).max()
    }

    var readings: [LimitWindow] { windows.filter { $0.used != nil } }

    /// Every window has a fresh value.
    public func isKnown(at now: Date) -> Bool {
        !windows.isEmpty && readings.count == windows.count && !isStale(at: now)
    }

    /// Some windows have values, others are not reported.
    public func isPartial(at now: Date) -> Bool {
        !readings.isEmpty && readings.count < windows.count && !isStale(at: now)
    }

    /// The fullest window with a value.
    public var peakWindow: LimitWindow? { readings.max { ($0.used ?? 0) < ($1.used ?? 0) } }

    public var peak: Double? { peakWindow?.used }

    public func tier(at now: Date, full: Double = Levels.full) -> Tier? {
        guard isKnown(at: now) || isPartial(at: now) else { return nil }
        return readings.compactMap { $0.tier(full: windowThresholds[$0.id] ?? full) }.max()
    }

    /// The time the account is usable again when it is full: the latest reset
    /// among its exhausted windows, honoring per-window switch thresholds.
    public func freeAgainAt(full: Double = Levels.full) -> Date? {
        let blocking = readings.filter { ($0.used ?? 0) >= (windowThresholds[$0.id] ?? full) }
        guard !blocking.isEmpty, blocking.allSatisfy({ $0.resetsAt != nil }) else { return nil }
        return blocking.compactMap(\.resetsAt).max()
    }

    /// The reset that belongs beside `peak`: when a full account is usable again, otherwise the reset of
    /// the window the figure is taken from. After a banked reset the weekly window is low while the
    /// session fills within hours, and the weekly reset would then count down to the wrong thing.
    public func headlineReset(full: Double = Levels.full) -> Date? {
        freeAgainAt(full: full) ?? peakWindow?.resetsAt
    }
}

extension LimitWindow {
    /// The window the reading was taken in has not reset yet.
    public func isCurrent(at now: Date) -> Bool { resetsAt.map { $0 > now } ?? true }

    /// The window's own level, for a bar that draws this window alone.
    public func tier(full: Double = Levels.full) -> Tier? {
        used.map { Levels.tier($0, full: full) }
    }
}

public struct Pace: Sendable, Hashable {
    public enum Basis: String, Sendable {
        case proxyForecast = "proxy forecast"
        case recent = "last 30 min"
        case windowAverage = "window average"
    }

    /// Where an even pace would put usage now, 0 to 100.
    public var even: Double
    /// Percent per hour, when known.
    public var ratePerHour: Double?
    public var basis: Basis?
    /// When the window reaches the threshold at this pace, if before the reset.
    public var fullAt: Date?
    /// Projected usage at the reset, capped at 100.
    public var atReset: Double

    public var fullBeforeReset: Bool { fullAt != nil }
}

public enum PaceModel {
    /// A drop larger than this, in percent points, marks a reset rather than reading wobble.
    static let resetDrop: Double = 2.0

    /// Pace for one window. Prefers the proxy's own forecast, then the measured
    /// rate over the last half hour, then the average since the window began.
    public static func pace(for window: LimitWindow, samples: [Sample], now: Date,
                            observedAt: Date? = nil, threshold: Double = Levels.full) -> Pace? {
        guard let used = window.used, let reset = window.resetsAt, let duration = window.duration,
              reset > now, let elapsed = window.elapsed(at: now) else { return nil }
        let anchor = min(now, observedAt ?? now)
        let remaining = max(0, reset.timeIntervalSince(anchor))

        var rate: Double?  // percent per second
        var basis: Pace.Basis?
        var fullAt: Date?
        if let forecast = window.forecast, let perHour = forecast.ratePerHour, perHour > 1e-6 {
            rate = perHour / 3600
            basis = .proxyForecast
            if used < threshold, let at = forecast.reachesThresholdAt, at > now, at < reset { fullAt = at }
        } else if let measured = recentRate(samples: samples, window: window.id, value: used, now: anchor,
                                            windowStart: window.windowStart) {
            rate = measured
            basis = .recent
        } else if let anchorElapsed = window.elapsed(at: anchor), anchorElapsed > 0.05 {
            rate = used / (anchorElapsed * duration)
            basis = .windowAverage
        }

        if fullAt == nil, let rate, rate > 0, used < threshold {
            let at = anchor.addingTimeInterval((threshold - used) / rate)
            if at > now, at < reset { fullAt = at }
        }
        let atReset = min(100, used + (rate ?? 0) * remaining)
        return Pace(even: elapsed * 100, ratePerHour: rate.map { $0 * 3600 }, basis: basis, fullAt: fullAt,
                    atReset: atReset)
    }

    /// Percent per second over roughly the last half hour, within the current window.
    public static func recentRate(samples: [Sample], window: String, value: Double, now: Date,
                                  windowStart: Date? = nil, lookback: TimeInterval = 1800) -> Double? {
        var earlier: (Date, Double)?
        var low = value
        for sample in samples.reversed() {
            if sample.time > now { continue }
            if let windowStart, sample.time < windowStart { break }
            // Readings wobble slightly; a drop larger than `resetDrop` when walking forward means a reset.
            guard let v = sample.values[window], v - low <= resetDrop else { break }
            low = min(low, v)
            earlier = (sample.time, v)
            if now.timeIntervalSince(sample.time) >= lookback { break }
        }
        guard let (time, v) = earlier, now.timeIntervalSince(time) >= 600 else { return nil }
        return max(0, value - v) / now.timeIntervalSince(time)
    }
}

/// Figures for the dashboard's stat tiles.
public struct PoolSummary: Sendable, Hashable {
    /// Mean share left on each Claude account's weekly window, 0 to 100.
    public var claudeLeft: Double?
    public var exhausted: Bool
    public var freeAgainAt: Date?
    /// Earliest projected hard wall across direct windows or the last open pooled account.
    public var nextLimit: (account: String, window: String, at: Date)?
    /// Earliest projected routine switch in the TeamClaude pool while another Claude account has headroom.
    public var nextRotation: (account: String, window: String, at: Date)?

    public init(claudeLeft: Double? = nil, exhausted: Bool = false, freeAgainAt: Date? = nil,
                nextLimit: (account: String, window: String, at: Date)? = nil,
                nextRotation: (account: String, window: String, at: Date)? = nil) {
        self.claudeLeft = claudeLeft
        self.exhausted = exhausted
        self.freeAgainAt = freeAgainAt
        self.nextLimit = nextLimit
        self.nextRotation = nextRotation
    }

    public static func == (a: PoolSummary, b: PoolSummary) -> Bool {
        a.claudeLeft == b.claudeLeft && a.exhausted == b.exhausted && a.freeAgainAt == b.freeAgainAt
            && a.nextLimit?.account == b.nextLimit?.account
            && a.nextLimit?.window == b.nextLimit?.window
            && a.nextLimit?.at == b.nextLimit?.at
            && a.nextRotation?.account == b.nextRotation?.account
            && a.nextRotation?.window == b.nextRotation?.window
            && a.nextRotation?.at == b.nextRotation?.at
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(claudeLeft)
        hasher.combine(exhausted)
        hasher.combine(freeAgainAt)
        hasher.combine(nextLimit?.account)
        hasher.combine(nextLimit?.window)
        hasher.combine(nextLimit?.at)
        hasher.combine(nextRotation?.account)
        hasher.combine(nextRotation?.window)
        hasher.combine(nextRotation?.at)
    }

    public static func make(accounts: [AccountSnapshot], history: History, now: Date,
                            threshold: Double = Levels.full) -> PoolSummary {
        var summary = PoolSummary()
        let lanes = CapacityLane.build(accounts: accounts, proxyThreshold: threshold) { $0.id }
        let claudeLane = lanes.first { $0.provider == .claude }
        if let claudeLane {
            summary.claudeLeft = claudeLane.weeklyLeft(at: now)
            let claudeFresh = claudeLane.accounts.filter { !$0.isStale(at: now) }
            if !claudeFresh.isEmpty, claudeFresh.count == claudeLane.accounts.count {
                let tiers = claudeFresh.compactMap {
                    $0.tier(at: now, full: $0.effectiveThreshold(proxyThreshold: threshold))
                }
                if tiers.count == claudeFresh.count, tiers.allSatisfy({ $0 == .full }) {
                    summary.exhausted = true
                    summary.freeAgainAt = claudeFresh.compactMap {
                        $0.freeAgainAt(full: $0.effectiveThreshold(proxyThreshold: threshold))
                    }.min()
                }
            }
        }

        for lane in lanes {
            for account in lane.accounts where !account.isStale(at: now) {
                let isPoolRotation = lane.hasHeadroom(excluding: account.id, at: now)
                for window in account.windows {
                    let windowThreshold = account.effectiveThreshold(for: window.id, proxyThreshold: threshold)
                    guard let pace = PaceModel.pace(for: window, samples: history.samples(account.id), now: now,
                                                    observedAt: account.fetchedAt, threshold: windowThreshold),
                          let fullAt = pace.fullAt else { continue }
                    if isPoolRotation {
                        if summary.nextRotation.map({ fullAt < $0.at }) ?? true {
                            summary.nextRotation = (account.id, window.id, fullAt)
                        }
                    } else if summary.nextLimit.map({ fullAt < $0.at }) ?? true {
                        summary.nextLimit = (account.id, window.id, fullAt)
                    }
                }
            }
        }
        return summary
    }
}
