import RunoutDomain
import SwiftUI

extension Color {
    init(hex: String) {
        let (r, g, b) = Self.rgb(hex: hex)
        self.init(.sRGB, red: r, green: g, blue: b)
    }

    static func rgb(hex: String) -> (Double, Double, Double) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        let value = UInt64(cleaned, radix: 16) ?? 0x8e8e93
        return (
            Double((value >> 16) & 0xff) / 255,
            Double((value >> 8) & 0xff) / 255,
            Double(value & 0xff) / 255
        )
    }

    static func perceivedLuminance(hex: String) -> Double {
        let (r, g, b) = rgb(hex: hex)
        return 0.299 * r + 0.587 * g + 0.114 * b
    }
}

enum RunoutPalette {
    static let ok = Color(hex: "#30d158")
    static let amber = Color(hex: "#ff9f0a")
    static let red = Color(hex: "#ff453a")
    static let violet = Color(hex: "#bf5af2")
    static let cyan = Color(hex: "#64d2ff")

    static func level(_ used: Double?, full: Double = Levels.full) -> Color {
        guard let used else { return .secondary }
        if used >= full { return red }
        if used >= Levels.high { return amber }
        return ok
    }

    static func remaining(_ left: Double?, full: Double = Levels.full) -> Color {
        guard let left else { return .secondary }
        if left <= 100 - full { return red }
        if left <= 100 - Levels.high { return amber }
        return ok
    }

    static func runOutState(_ state: PoolRunOut.State?) -> Color {
        switch state {
        case .critical: return red
        case .short: return amber
        case .lasts, .idle, nil: return ok
        }
    }
}

struct GlassCard<Content: View>: View {
    var cornerRadius: CGFloat = 22
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

struct GlassPill: View {
    var text: String
    var color: Color
    var symbol: String?

    var body: some View {
        HStack(spacing: 4) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.caption2.weight(.bold))
            }
            Text(text)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .glassEffect(.regular.tint(color.opacity(0.22)), in: Capsule())
        .fixedSize()
    }
}

struct AccountBadge: View {
    var identity: AccountIdentity
    var size: CGFloat = 34

    var body: some View {
        let fg: Color = Color.perceivedLuminance(hex: identity.color) > 0.62
            ? Color.black.opacity(0.85) : .white
        Text(identity.letter)
            .font(.system(size: size * 0.48, weight: .bold, design: .rounded))
            .foregroundStyle(fg)
            .frame(width: size, height: size)
            .background(
                Color(hex: identity.color).gradient,
                in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
            )
    }
}

struct SegmentedLevelBar: View {
    var used: Double?
    var even: Double?
    var color: Color
    var segments = 20
    var height: CGFloat = 8

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<segments, id: \.self) { index in
                let lit = used.map { Double(index) < ($0 / 100 * Double(segments)).rounded() } ?? false
                RoundedRectangle(cornerRadius: height * 0.32, style: .continuous)
                    .fill(lit ? AnyShapeStyle(color) : AnyShapeStyle(Color.primary.opacity(0.14)))
                    .overlay {
                        if let even, Int(even / 100 * Double(segments)) == index, even > 0 {
                            RoundedRectangle(cornerRadius: height * 0.32, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.85), lineWidth: 1.2)
                        }
                    }
                    .frame(height: height)
            }
        }
    }
}

struct ConnectionStatusPill: View {
    var status: ConnectionStatus

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
            Text(status.label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .glassEffect(.regular, in: Capsule())
    }

    private var dotColor: Color {
        switch status {
        case .connectedTailscale, .connectedLocal: return RunoutPalette.ok
        case .demo: return RunoutPalette.cyan
        case .connecting, .reconnecting: return RunoutPalette.amber
        case .offline: return RunoutPalette.red
        }
    }
}

enum ProviderMetadata {
    static func title(for provider: Provider) -> String {
        switch provider {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .google: return "Google AI"
        }
    }

    static func symbol(for provider: Provider) -> String {
        switch provider {
        case .claude: return "sparkles"
        case .codex: return "terminal"
        case .google: return "globe"
        }
    }
}
