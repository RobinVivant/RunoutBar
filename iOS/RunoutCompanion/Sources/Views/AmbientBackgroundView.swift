import RunoutDomain
import SwiftUI

enum RunoutTheme {
    enum Mood: Equatable {
        case healthy
        case billing
        case caution
        case critical
    }

    static func mood(
        globalState: PoolRunOut.State,
        proxyUp: Bool,
        proxyDisabled: Bool,
        isBilling: Bool
    ) -> Mood {
        if !proxyDisabled && !proxyUp { return .critical }
        if globalState == .critical { return .critical }
        if isBilling { return .billing }
        if globalState == .short { return .caution }
        return .healthy
    }

    static func accent(for mood: Mood) -> Color {
        switch mood {
        case .healthy: return Color(red: 0.14, green: 0.72, blue: 0.98)
        case .billing: return Color(red: 0.75, green: 0.35, blue: 0.95)
        case .caution: return Color(red: 1.00, green: 0.62, blue: 0.14)
        case .critical: return Color(red: 1.00, green: 0.32, blue: 0.28)
        }
    }
}

struct AmbientBackgroundView: View {
    @Environment(\.colorScheme) private var colorScheme
    let mood: RunoutTheme.Mood

    var body: some View {
        MeshGradient(
            width: 3,
            height: 3,
            points: [
                SIMD2(0.0, 0.0), SIMD2(0.5, 0.0), SIMD2(1.0, 0.0),
                SIMD2(0.0, 0.5), SIMD2(0.55, 0.42), SIMD2(1.0, 0.5),
                SIMD2(0.0, 1.0), SIMD2(0.5, 1.0), SIMD2(1.0, 1.0),
            ],
            colors: meshColors
        )
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.75), value: mood)
    }

    private var meshColors: [Color] {
        let dark = colorScheme == .dark
        switch mood {
        case .healthy:
            return dark ? [
                Color(red: 0.03, green: 0.08, blue: 0.18),
                Color(red: 0.04, green: 0.17, blue: 0.31),
                Color(red: 0.03, green: 0.11, blue: 0.22),
                Color(red: 0.04, green: 0.15, blue: 0.29),
                Color(red: 0.07, green: 0.31, blue: 0.48),
                Color(red: 0.05, green: 0.19, blue: 0.33),
                Color(red: 0.02, green: 0.05, blue: 0.12),
                Color(red: 0.04, green: 0.10, blue: 0.20),
                Color(red: 0.02, green: 0.06, blue: 0.14),
            ] : [
                Color(red: 0.85, green: 0.93, blue: 1.00),
                Color(red: 0.78, green: 0.90, blue: 0.99),
                Color(red: 0.88, green: 0.94, blue: 1.00),
                Color(red: 0.80, green: 0.91, blue: 0.99),
                Color(red: 0.70, green: 0.87, blue: 0.98),
                Color(red: 0.82, green: 0.93, blue: 0.98),
                Color(red: 0.88, green: 0.94, blue: 0.99),
                Color(red: 0.84, green: 0.91, blue: 0.98),
                Color(red: 0.89, green: 0.95, blue: 1.00),
            ]

        case .billing:
            return dark ? [
                Color(red: 0.12, green: 0.04, blue: 0.20),
                Color(red: 0.23, green: 0.07, blue: 0.36),
                Color(red: 0.14, green: 0.05, blue: 0.24),
                Color(red: 0.20, green: 0.06, blue: 0.32),
                Color(red: 0.38, green: 0.14, blue: 0.54),
                Color(red: 0.24, green: 0.09, blue: 0.36),
                Color(red: 0.07, green: 0.02, blue: 0.13),
                Color(red: 0.13, green: 0.04, blue: 0.22),
                Color(red: 0.08, green: 0.03, blue: 0.15),
            ] : [
                Color(red: 0.95, green: 0.89, blue: 1.00),
                Color(red: 0.92, green: 0.83, blue: 0.99),
                Color(red: 0.96, green: 0.91, blue: 1.00),
                Color(red: 0.94, green: 0.85, blue: 0.99),
                Color(red: 0.88, green: 0.76, blue: 0.98),
                Color(red: 0.94, green: 0.86, blue: 0.99),
                Color(red: 0.96, green: 0.92, blue: 1.00),
                Color(red: 0.93, green: 0.88, blue: 0.99),
                Color(red: 0.97, green: 0.93, blue: 1.00),
            ]

        case .caution:
            return dark ? [
                Color(red: 0.16, green: 0.09, blue: 0.03),
                Color(red: 0.28, green: 0.16, blue: 0.05),
                Color(red: 0.18, green: 0.11, blue: 0.04),
                Color(red: 0.24, green: 0.14, blue: 0.04),
                Color(red: 0.42, green: 0.24, blue: 0.06),
                Color(red: 0.26, green: 0.15, blue: 0.05),
                Color(red: 0.10, green: 0.05, blue: 0.02),
                Color(red: 0.16, green: 0.09, blue: 0.03),
                Color(red: 0.11, green: 0.06, blue: 0.02),
            ] : [
                Color(red: 1.00, green: 0.94, blue: 0.86),
                Color(red: 1.00, green: 0.89, blue: 0.76),
                Color(red: 1.00, green: 0.95, blue: 0.88),
                Color(red: 1.00, green: 0.91, blue: 0.80),
                Color(red: 0.99, green: 0.84, blue: 0.67),
                Color(red: 1.00, green: 0.90, blue: 0.78),
                Color(red: 1.00, green: 0.96, blue: 0.90),
                Color(red: 0.99, green: 0.92, blue: 0.84),
                Color(red: 1.00, green: 0.96, blue: 0.91),
            ]

        case .critical:
            return dark ? [
                Color(red: 0.18, green: 0.04, blue: 0.05),
                Color(red: 0.34, green: 0.08, blue: 0.08),
                Color(red: 0.20, green: 0.05, blue: 0.06),
                Color(red: 0.28, green: 0.07, blue: 0.08),
                Color(red: 0.48, green: 0.12, blue: 0.12),
                Color(red: 0.30, green: 0.08, blue: 0.09),
                Color(red: 0.11, green: 0.02, blue: 0.03),
                Color(red: 0.19, green: 0.04, blue: 0.05),
                Color(red: 0.12, green: 0.03, blue: 0.04),
            ] : [
                Color(red: 1.00, green: 0.90, blue: 0.90),
                Color(red: 1.00, green: 0.83, blue: 0.83),
                Color(red: 1.00, green: 0.91, blue: 0.91),
                Color(red: 1.00, green: 0.86, blue: 0.86),
                Color(red: 0.99, green: 0.77, blue: 0.77),
                Color(red: 1.00, green: 0.85, blue: 0.85),
                Color(red: 1.00, green: 0.93, blue: 0.93),
                Color(red: 1.00, green: 0.89, blue: 0.89),
                Color(red: 1.00, green: 0.94, blue: 0.94),
            ]
        }
    }
}
