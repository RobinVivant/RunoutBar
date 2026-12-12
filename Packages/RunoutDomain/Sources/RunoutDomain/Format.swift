import Foundation

public enum Format {
    /// "2d 9h", "23h 40m", "12m", "40s".
    public static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded()))
        let days = s / 86_400, hours = s % 86_400 / 3600, minutes = s % 3600 / 60
        if days > 0 { return hours > 0 ? "\(days)d \(hours)h" : "\(days)d" }
        if hours > 0 { return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h" }
        if minutes > 0 { return "\(minutes)m" }
        return "\(s)s"
    }

    /// A wait that ticks: "2m 40s", "40s". From ten minutes up, as `duration`.
    public static func countdown(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.up)))
        if s >= 600 { return duration(seconds) }
        return s >= 60 ? "\(s / 60)m \(s % 60)s" : "\(s)s"
    }

    public static func until(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "" }
        let delta = date.timeIntervalSince(now)
        return delta <= 0 ? "now" : duration(delta)
    }

    private static func formatter(_ template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }

    /// "Sat 21:00".
    public static func dayTime(_ date: Date) -> String { formatter("EEE HH:mm").string(from: date) }

    /// "Sat 28 Nov".
    public static func day(_ date: Date) -> String { formatter("EEE d MMM").string(from: date) }

    /// "12:13".
    public static func time(_ date: Date) -> String { formatter("HH:mm").string(from: date) }

    /// "12:13:05".
    public static func timeSeconds(_ date: Date) -> String { formatter("HH:mm:ss").string(from: date) }

    /// "51%".
    public static func percent(_ value: Double?) -> String {
        guard let value else { return "—" }
        return "\(Int(value.rounded()))%"
    }

    /// "126M", "3.1M", "896K", "19K", "812".
    public static func count(_ value: Double) -> String {
        let units: [(Double, String)] = [(1e12, "T"), (1e9, "B"), (1e6, "M"), (1e3, "K")]
        for (scale, suffix) in units where value >= scale {
            let scaled = value / scale
            return (scaled >= 100 ? String(format: "%.0f", scaled) : String(format: "%.1f", scaled)
                .replacingOccurrences(of: ".0", with: "")) + suffix
        }
        return String(Int(value))
    }

    /// "claude-opus-5-5" → "Opus 5.5".
    public static func modelName(_ id: String) -> String {
        if id.hasPrefix("gpt-") { return "GPT-" + id.dropFirst(4) }
        var parts = id.split(separator: "-").map(String.init)
        if parts.first == "claude" { parts.removeFirst() }
        guard let family = parts.first else { return id }
        let version = parts.dropFirst().prefix { Int($0) != nil && $0.count <= 2 }.joined(separator: ".")
        return family.prefix(1).uppercased() + family.dropFirst() + (version.isEmpty ? "" : " " + version)
    }

    private static let currencySymbols = ["USD": "$", "EUR": "€", "GBP": "£", "JPY": "¥"]

    /// "$14.35", "$10,000.00", or in compact form "$14", "$10k", "$1.5k".
    public static func money(_ major: Double, currency: String? = "USD", exponent: Int = 2,
                             compact: Bool = false) -> String {
        guard major.isFinite, (0...6).contains(exponent) else { return "—" }
        let code = (currency ?? "").uppercased()
        let symbol = currencySymbols[code]
        let negative = major < 0
        let value = abs(major)
        let prefix = (negative ? "-" : "") + (symbol ?? "")
        let suffix = symbol == nil && !code.isEmpty ? " \(code)" : ""

        if compact {
            let formatted: String
            if value >= 1_000_000 {
                formatted = compactScaled(value / 1_000_000) + "M"
            } else if value >= 1_000 {
                formatted = compactScaled(value / 1_000) + "k"
            } else if value == 0 || value >= 100 || value.rounded() == value {
                formatted = String(Int(value.rounded()))
            } else if value >= 10 {
                formatted = String(format: "%.0f", value)
            } else {
                formatted = String(format: "%.\(min(exponent, 2))f", value)
            }
            return prefix + formatted + suffix
        }

        let numberFormatter = NumberFormatter()
        numberFormatter.locale = Locale(identifier: "en_US_POSIX")
        numberFormatter.numberStyle = .decimal
        numberFormatter.minimumFractionDigits = exponent
        numberFormatter.maximumFractionDigits = exponent
        numberFormatter.usesGroupingSeparator = true
        let text = numberFormatter.string(from: NSNumber(value: value))
            ?? String(format: "%.\(exponent)f", value)
        return prefix + text + suffix
    }

    private static func compactScaled(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        if rounded.rounded() == rounded, rounded < Double(Int.max) { return String(Int(rounded)) }
        return String(format: "%.1f", rounded)
    }
}
