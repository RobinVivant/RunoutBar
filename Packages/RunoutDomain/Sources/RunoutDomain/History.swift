import Foundation

public struct Sample: Codable, Sendable, Hashable {
    public var time: Date
    /// Percent used per window id.
    public var values: [String: Double]

    public init(time: Date, values: [String: Double]) {
        self.time = time
        self.values = values
    }

    enum CodingKeys: String, CodingKey { case time = "t", values = "v" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        time = Date(timeIntervalSince1970: try c.decode(Double.self, forKey: .time))
        values = try c.decode([String: Double].self, forKey: .values)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode((time.timeIntervalSince1970 * 10).rounded() / 10, forKey: .time)
        try c.encode(values, forKey: .values)
    }
}

/// Usage samples per account, kept for eight days so a full weekly window fits.
public struct History: Codable, Sendable, Equatable {
    public var accounts: [String: [Sample]] = [:]

    public static let retention: TimeInterval = 8 * 86_400
    /// A sample is kept when a value changed, or at least this often while flat.
    public static let heartbeat: TimeInterval = 600

    /// Around a weekly reset a source can answer with the old and the new window in turn: 84, 0, 83, 0.
    /// A drop of more than `blipDrop` points that is back within `blipReturn` after at most `blipSpan` is
    /// that, not a reset followed by a burst.
    static let blipDrop = 10.0
    static let blipReturn = 5.0
    static let blipSpan: TimeInterval = 1800

    public init(accounts: [String: [Sample]] = [:]) {
        self.accounts = accounts
    }

    public func samples(_ account: String) -> [Sample] { accounts[account] ?? [] }

    /// Percentage points burned on `window` over the last `seconds`, tolerance-aware across resets.
    /// Returns nil when fewer than two readings fall in the window.
    public func burned(account: String, window: String, over seconds: TimeInterval,
                       current: Double?, now: Date) -> Double? {
        let from = now.addingTimeInterval(-seconds)
        var points = samples(account)
            .filter { $0.time >= from && $0.time <= now }
            .compactMap { sample in sample.values[window].map { (time: sample.time, value: $0) } }
        if let current, points.last.map({ $0.time < now }) ?? true {
            points.append((time: now, value: current))
        }
        guard points.count > 1 else { return nil }
        var total = 0.0
        var level = points[0].value
        for point in points.dropFirst() {
            if point.value > level {
                total += point.value - level
                level = point.value
            } else if level - point.value > 2.0 {
                total += point.value
                level = point.value
            }
        }
        return total
    }

    /// Record fresh readings. Stale or unknown accounts add nothing, so a gap
    /// stays a gap instead of a flat line of old numbers.
    public mutating func record(_ snapshots: [AccountSnapshot], now: Date) {
        for snapshot in snapshots where !snapshot.isStale(at: now) {
            var values: [String: Double] = [:]
            for window in snapshot.windows {
                if let used = window.used { values[window.id] = used }
            }
            guard !values.isEmpty else { continue }
            let sampleTime = min(now, snapshot.fetchedAt ?? now)
            var list = accounts[snapshot.id] ?? []
            if let last = list.last {
                if sampleTime <= last.time { continue }
                if last.values == values, sampleTime.timeIntervalSince(last.time) < Self.heartbeat { continue }
            }
            Self.append(Sample(time: sampleTime, values: values), to: &list)
            accounts[snapshot.id] = list
        }
        prune(now: now)
    }

    /// Adds a sample, dropping the ones before it that turn out to be a blip in a weekly window. A 5-hour
    /// window can really refill that fast, so it is left alone.
    static func append(_ sample: Sample, to list: inout [Sample]) {
        for (window, value) in sample.values where window.hasPrefix("7d") {
            guard let last = list.last?.values[window], value - last > blipDrop else { continue }
            for index in list.indices.reversed() {
                guard sample.time.timeIntervalSince(list[index].time) <= blipSpan else { break }
                if let earlier = list[index].values[window], abs(earlier - value) <= blipReturn {
                    list.removeSubrange((index + 1)...)
                    break
                }
            }
        }
        list.append(sample)
    }

    public mutating func prune(now: Date) {
        for (account, list) in accounts {
            let kept = list.filter { now.timeIntervalSince($0.time) <= Self.retention }
            accounts[account] = kept.isEmpty ? nil : kept
        }
    }

    public mutating func merge(_ other: History) {
        for (account, list) in other.accounts {
            var combined = (accounts[account] ?? []) + list
            combined.sort { $0.time < $1.time }
            var deduped: [Sample] = []
            deduped.reserveCapacity(combined.count)
            for sample in combined {
                if let last = deduped.last, abs(last.time.timeIntervalSince(sample.time)) < 0.2 {
                    deduped[deduped.count - 1] = sample
                } else {
                    Self.append(sample, to: &deduped)
                }
            }
            accounts[account] = deduped
        }
    }

    /// Returns a slice of samples strictly after `since` (inclusive when exact).
    public func delta(since: Date?) -> [String: [Sample]] {
        guard let since else { return accounts }
        var out: [String: [Sample]] = [:]
        for (account, list) in accounts {
            let filtered = list.filter { $0.time > since }
            if !filtered.isEmpty { out[account] = filtered }
        }
        return out
    }

    public var latestSampleTime: Date? {
        accounts.values.compactMap { $0.last?.time }.max()
    }

    public static func load(from url: URL) -> History? {
        guard let data = try? Data(contentsOf: url),
              var history = try? JSONDecoder().decode(History.self, from: data) else { return nil }
        history.accounts = history.accounts.mapValues { list in
            list.reduce(into: []) { append($1, to: &$0) }
        }
        return history
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}
