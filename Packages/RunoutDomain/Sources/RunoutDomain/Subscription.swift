import Foundation

/// Per-account manual subscription metadata (renewal / cancellation / trial expiry dates)
/// because provider APIs do not expose billing cycle renewal dates.
public struct SubscriptionRecord: Identifiable, Codable, Sendable, Hashable {
    public enum Status: String, Codable, Sendable, CaseIterable, Hashable {
        case active
        case canceling
        case trial

        public var title: String {
            switch self {
            case .active: return "Active"
            case .canceling: return "Canceling"
            case .trial: return "Trial"
            }
        }
    }

    public enum BillingCycle: String, Codable, Sendable, CaseIterable, Hashable {
        case monthly
        case yearly
        case custom

        public var title: String {
            switch self {
            case .monthly: return "Monthly"
            case .yearly: return "Yearly"
            case .custom: return "Custom"
            }
        }
    }

    public var id: String
    public var planName: String?
    public var status: Status
    public var billingCycle: BillingCycle
    public var renewsAt: Date?
    public var endsAt: Date?
    public var priceMinor: Double?
    public var currency: String?
    public var exponent: Int
    public var notifyDaysBefore: [Int]
    public var notes: String?

    public init(id: String, planName: String? = nil, status: Status = .active,
                billingCycle: BillingCycle = .monthly, renewsAt: Date? = nil, endsAt: Date? = nil,
                priceMinor: Double? = nil, currency: String? = "USD", exponent: Int = 2,
                notifyDaysBefore: [Int] = [7, 3, 1], notes: String? = nil) {
        self.id = id
        self.planName = planName
        self.status = status
        self.billingCycle = billingCycle
        self.renewsAt = renewsAt
        self.endsAt = endsAt
        self.priceMinor = priceMinor
        self.currency = currency
        self.exponent = exponent
        self.notifyDaysBefore = notifyDaysBefore
        self.notes = notes
    }

    enum CodingKeys: String, CodingKey {
        case id, planName, status, billingCycle, renewsAt, endsAt, priceMinor, currency, exponent, notifyDaysBefore, notes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        planName = try c.decodeIfPresent(String.self, forKey: .planName)
        status = try c.decodeIfPresent(Status.self, forKey: .status) ?? .active
        billingCycle = try c.decodeIfPresent(BillingCycle.self, forKey: .billingCycle) ?? .monthly
        renewsAt = try c.decodeIfPresent(Date.self, forKey: .renewsAt)
        endsAt = try c.decodeIfPresent(Date.self, forKey: .endsAt)
        priceMinor = try c.decodeIfPresent(Double.self, forKey: .priceMinor)
        currency = try c.decodeIfPresent(String.self, forKey: .currency) ?? "USD"
        exponent = try c.decodeIfPresent(Int.self, forKey: .exponent) ?? 2
        notifyDaysBefore = try c.decodeIfPresent([Int].self, forKey: .notifyDaysBefore) ?? [7, 3, 1]
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
    }

    /// For canceling or trial records, `endsAt` wins; otherwise `renewsAt`.
    public var effectiveDate: Date? {
        switch status {
        case .canceling, .trial: return endsAt ?? renewsAt
        case .active: return renewsAt ?? endsAt
        }
    }

    public var formattedPrice: String? {
        guard let priceMinor, (0...6).contains(exponent) else { return nil }
        let major = priceMinor / pow(10, Double(exponent))
        return Format.money(major, currency: currency, exponent: exponent)
    }

    public func daysRemaining(at now: Date) -> Double? {
        effectiveDate.map { $0.timeIntervalSince(now) / 86_400 }
    }
}
