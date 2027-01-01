import Foundation

/// When a capacity lane runs out against the end of the work week.
///
/// The lane runs out when every account's weekly window in that lane reaches its threshold
/// (TeamClaude's switch threshold for pooled Claude accounts, 100% for direct CLIs).
/// Usage counts in percentage points of an account. Pace prefers recency over the last two
/// workdays so mid-week model switches reflect promptly without oscillating on single prompts.
/// Nights and weekends have a pace of their own, which is zero for a lane that rests then.
public struct PoolRunOut: Sendable, Hashable {
    public enum State: String, Codable, Sendable, Comparable {
        /// No measurable burn in the pace window and not exhausted.
        case idle
        /// Active burn, projected to last until the target.
        case lasts
        /// Projected to run out before the target.
        case short
        /// Out now, or runs out today before the target.
        case critical

        private var severity: Int {
            switch self {
            case .idle: return 0
            case .lasts: return 1
            case .short: return 2
            case .critical: return 3
            }
        }

        public static func < (lhs: State, rhs: State) -> Bool { lhs.severity < rhs.severity }
    }

    public enum PaceBasis: String, Codable, Sendable, Hashable {
        case twoWorkdays = "last 2 workdays"
        case recencyWeighted = "2-day recency"
        case activeToday = "active today"
    }

    /// When every account in the lane reaches the threshold; nil when later than a week past the target or idle.
    public var at: Date?
    /// The end of the work week.
    public var target: Date
    /// Points of the lane used per work hour.
    public var ratePerWorkHour: Double
    /// Points of the lane used per hour outside work, at night and at the weekend.
    public var ratePerOffHour: Double
    /// Work time the pace was measured over.
    public var measuredOver: TimeInterval
    /// The highest work pace that still lasts until the target, with off hours burning in the same
    /// proportion to it as now; nil when the lane is out now.
    public var budgetPerWorkHour: Double?
    public var state: State
    public var paceBasis: PaceBasis
    /// Burned in the prior workday, flat for at least 4 work hours today.
    public var quietToday: Bool

    /// How long after the target the lane runs out; negative when it runs out first.
    public var margin: TimeInterval? { at.map { $0.timeIntervalSince(target) } }

    /// Current pace divided by sustainable work-week budget (below 1.0 lasts, above 1.0 runs short).
    public var paceRatio: Double? {
        guard let budget = budgetPerWorkHour, budget > 1e-6 else { return nil }
        return ratePerWorkHour / budget
    }

    /// Workdays of History the pace is measured over.
    public static let paceWorkdays = 2.0
    /// A drop in a reading larger than this, in points, is a reset rather than noise.
    static let resetDrop = 2.0
    /// Less measured work time than this gives no pace.
    public static let minimumMeasured: TimeInterval = 2 * 3600

    public init(at: Date?, target: Date, ratePerWorkHour: Double, measuredOver: TimeInterval,
                budgetPerWorkHour: Double?, state: State, paceBasis: PaceBasis = .twoWorkdays,
                quietToday: Bool = false, ratePerOffHour: Double = 0) {
        self.at = at
        self.target = target
        self.ratePerWorkHour = ratePerWorkHour
        self.ratePerOffHour = ratePerOffHour
        self.measuredOver = measuredOver
        self.budgetPerWorkHour = budgetPerWorkHour
        self.state = state
        self.paceBasis = paceBasis
        self.quietToday = quietToday
    }

    /// The run-out time worth printing in the menu bar: before the target, or within six days so the
    /// weekday names a single day. Nil means it lasts well past the target or is idle.
    public func shownDate(now: Date) -> Date? {
        guard let at else { return nil }
        return at < target || at.timeIntervalSince(now) < 6 * 86_400 ? at : nil
    }

    /// One account's weekly window.
    struct Slot {
        var account: String
        var window: String
        var used: Double
        var threshold: Double
        var reset: Date
        var duration: TimeInterval
        var untouched: Bool
    }

    /// Projects run-out for the Claude pool from a mixed account list.
    public static func make(accounts: [AccountSnapshot], history: History, now: Date, threshold: Double = Levels.full,
                            week: WorkWeek, calendar: Calendar = .current) -> PoolRunOut? {
        let claude = accounts.filter { $0.provider == .claude && !$0.isApiKey }
        guard !claude.isEmpty else { return nil }
        let lane = CapacityLane(id: "claude", provider: .claude, title: "Claude",
                                kind: .pooled(proxy: "TeamClaude", switchThreshold: threshold),
                                accounts: claude, threshold: threshold)
        return make(lane: lane, history: history, now: now, week: week, calendar: calendar)
    }

    /// Projects run-out for any capacity lane (`Claude` pool, `Codex`, or a Google AI group).
    /// Nil unless every account in the lane has a fresh weekly reading and enough work history (or is untouched).
    public static func make(lane: CapacityLane, history: History, now: Date, week: WorkWeek,
                            calendar: Calendar = .current) -> PoolRunOut? {
        guard !lane.accounts.isEmpty, let target = week.weekEnd(after: now, calendar: calendar) else { return nil }
        var slots: [Slot] = []
        for account in lane.accounts {
            guard !account.isStale(at: now), let weekly = account.weekly, let used = weekly.used,
                  let duration = weekly.duration, duration > 0 else { return nil }
            let untouched = weekly.resetsAt == nil && used == 0
            guard var reset = weekly.resetsAt ?? (untouched ? now.addingTimeInterval(duration) : nil) else {
                return nil
            }
            while reset <= now { reset.addTimeInterval(duration) }  // a reset the proxy has not caught up with
            let slotThreshold = account.effectiveThreshold(for: weekly.id, proxyThreshold: lane.threshold)
            slots.append(Slot(account: account.id, window: weekly.id, used: used, threshold: slotThreshold,
                              reset: reset, duration: duration, untouched: untouched))
        }

        let horizon = target.addingTimeInterval(7 * 86_400)
        let ahead = week.segments(from: now, to: horizon, calendar: calendar)
        if let result = pace(slots, history: history, now: now, week: week, calendar: calendar) {
            let budget = budget(slots, rate: result.rate, offRate: result.offRate, now: now, target: target,
                                ahead: ahead)
            if !slots.allSatisfy({ $0.used >= $0.threshold }) && result.rate < 0.05 && result.totalUsed < 0.5 {
                return PoolRunOut(at: nil, target: target, ratePerWorkHour: 0, measuredOver: result.measured,
                                  budgetPerWorkHour: budget, state: .idle, paceBasis: result.basis,
                                  quietToday: result.quietToday)
            }
            let at = project(slots, rate: result.rate, offRate: result.offRate, now: now, horizon: horizon,
                             ahead: ahead)
            let state: State
            if let at, at < target {
                state = at <= now || calendar.isDate(at, inSameDayAs: now) ? .critical : .short
            } else {
                state = .lasts
            }
            return PoolRunOut(at: at, target: target, ratePerWorkHour: result.rate, measuredOver: result.measured,
                              budgetPerWorkHour: budget, state: state, paceBasis: result.basis,
                              quietToday: result.quietToday, ratePerOffHour: result.offRate)
        }

        // An untouched lane ("starts on first use") is known idle even before 2 work hours of history accumulate.
        if slots.allSatisfy(\.untouched) {
            let budget = budget(slots, rate: 0, offRate: 0, now: now, target: target, ahead: ahead)
            return PoolRunOut(at: nil, target: target, ratePerWorkHour: 0, measuredOver: 0,
                              budgetPerWorkHour: budget, state: .idle, paceBasis: .twoWorkdays, quietToday: false)
        }
        return nil
    }

    struct PaceResult {
        /// Points per work hour, and per hour outside work.
        var rate: Double
        var offRate: Double
        var measured: TimeInterval
        var totalUsed: Double
        var basis: PaceBasis
        var quietToday: Bool
    }

    /// Points per hour across the slots' windows over the last `paceWorkdays`, inside and outside work hours.
    /// When at least `minimumMeasured` work hours exist both today and prior to today, the work pace blends
    /// today's rate (65%) with prior workday rate (35%), or uses today's rate alone for a freshly
    /// activated lane that was flat in the prior workday.
    static func pace(_ slots: [Slot], history: History, now: Date, week: WorkWeek,
                     calendar: Calendar) -> PaceResult? {
        let since = week.date(subtractingWork: paceWorkdays * week.hoursPerDay * 3600, from: now, calendar: calendar,
                              limit: now.addingTimeInterval(-History.retention))
        let todayStart = calendar.startOfDay(for: now)
        let shifts = week.segments(from: since, to: now, calendar: calendar).filter(\.isWork)
        func work(_ from: Date, _ to: Date) -> TimeInterval {
            shifts.reduce(0) { $0 + max(0, min($1.end, to).timeIntervalSince(max($1.start, from))) }
        }

        var earliest: Date?
        var usedBefore = 0.0, usedToday = 0.0, usedOff = 0.0

        for slot in slots {
            var points = history.samples(slot.account)
                .filter { $0.time >= since && $0.time <= now }
                .compactMap { sample in sample.values[slot.window].map { (time: sample.time, value: $0) } }
            if points.last.map({ $0.time < now }) ?? true { points.append((now, slot.used)) }
            guard points.count > 1 else { continue }
            earliest = min(earliest ?? points[0].time, points[0].time)
            // Readings wobble by a point around a rounding edge (50, 49, 50), so usage is the rise of the
            // highest value seen. A larger drop is a reset: the window started again from zero.
            var level = points[0].value
            for (previous, point) in zip(points, points.dropFirst()) {
                var delta = 0.0
                if point.value > level {
                    delta = point.value - level
                    level = point.value
                } else if level - point.value > resetDrop {
                    delta = point.value
                    level = point.value
                }
                let span = point.time.timeIntervalSince(previous.time)
                guard delta > 0, span > 0 else { continue }
                // Readings can be hours apart, so a rise is spread over the time since the one before it.
                let inWork = work(previous.time, point.time)
                let inToday = point.time > todayStart ? work(max(previous.time, todayStart), point.time) : 0
                usedToday += delta * inToday / span
                usedBefore += delta * (inWork - inToday) / span
                usedOff += delta * (span - inWork) / span
            }
        }
        guard let earliest else { return nil }
        let totalWork = work(earliest, now)
        guard totalWork >= minimumMeasured else { return nil }

        let offTime = now.timeIntervalSince(earliest) - totalWork
        let offRate = offTime >= minimumMeasured ? usedOff / (offTime / 3600) : 0
        let totalUsed = usedBefore + usedToday + usedOff
        let todayWork = work(todayStart, now)
        let priorWork = totalWork - work(max(earliest, todayStart), now)
        if todayWork >= minimumMeasured, priorWork >= minimumMeasured {
            let priorRate = usedBefore / (priorWork / 3600)
            let recentRate = usedToday / (todayWork / 3600)
            if usedBefore < 1.0 && usedToday >= 2.0 {
                return PaceResult(rate: recentRate, offRate: offRate, measured: todayWork, totalUsed: totalUsed,
                                  basis: .activeToday, quietToday: false)
            }
            let weighted = 0.65 * recentRate + 0.35 * priorRate
            let quiet = usedBefore >= 1.0 && usedToday < 0.5 && todayWork >= 4 * 3600
            return PaceResult(rate: weighted, offRate: offRate, measured: totalWork, totalUsed: totalUsed,
                              basis: .recencyWeighted, quietToday: quiet)
        }
        return PaceResult(rate: (usedBefore + usedToday) / (totalWork / 3600), offRate: offRate, measured: totalWork,
                          totalUsed: totalUsed, basis: .twoWorkdays, quietToday: false)
    }

    /// When every slot reaches its threshold at these points per hour, or nil if not by `horizon`.
    /// `ahead` is the time from `now` cut into work and off hours, at least up to `horizon`.
    static func project(_ slots: [Slot], rate: Double, offRate: Double, now: Date, horizon: Date,
                        ahead: [WorkWeek.Segment]) -> Date? {
        var slots = slots
        var time = now
        func isOut() -> Bool { slots.allSatisfy { $0.used >= $0.threshold } }
        for segment in ahead where segment.start < horizon {
            let end = min(segment.end, horizon)
            let perSecond = (segment.isWork ? rate : offRate) / 3600
            while time < end {
                if isOut() { return time }
                let until = min(slots.map(\.reset).min() ?? end, end)
                // Drain the open account whose week ends first, so the least capacity expires unused.
                let open = slots.indices.filter { slots[$0].used < slots[$0].threshold }
                if perSecond > 0, let index = open.min(by: { slots[$0].reset < slots[$1].reset }) {
                    let full = time.addingTimeInterval((slots[index].threshold - slots[index].used) / perSecond)
                    if full <= until {
                        slots[index].used = slots[index].threshold
                        time = full
                        continue
                    }
                    slots[index].used += until.timeIntervalSince(time) * perSecond
                }
                time = until
                for index in slots.indices where slots[index].reset <= time {
                    slots[index].used = 0
                    slots[index].reset.addTimeInterval(slots[index].duration)
                }
            }
        }
        return isOut() ? time : nil
    }

    /// The highest work pace whose projection still reaches the target, by bisection. Off hours scale
    /// with it, so the pace ratio says how far the whole burn is from one that lasts.
    static func budget(_ slots: [Slot], rate: Double, offRate: Double, now: Date, target: Date,
                       ahead: [WorkWeek.Segment]) -> Double? {
        let offShare = rate > 0 ? offRate / rate : 0
        func lasts(_ rate: Double) -> Bool {
            project(slots, rate: rate, offRate: rate * offShare, now: now, horizon: target, ahead: ahead)
                .map { $0 >= target } ?? true
        }
        guard lasts(1e-9) else { return nil }
        var low = 0.0, high = 1.0
        for _ in 0..<40 where lasts(high) { low = high; high *= 2 }
        guard !lasts(high) else { return nil }  // no work time before the target: any pace lasts
        for _ in 0..<40 {
            let mid = (low + high) / 2
            if lasts(mid) { low = mid } else { high = mid }
        }
        return low
    }
}
