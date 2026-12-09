import SwiftUI

/// Luxury motorsport-inspired color tokens and hairline surface styling for PhoneControllerMac.
enum MotorsportTheme {
    // MARK: - Core Surfaces
    static let obsidian = Color(red: 0.025, green: 0.030, blue: 0.045)
    static let chassis = Color(red: 0.045, green: 0.053, blue: 0.075)
    static let panel = Color(red: 0.075, green: 0.090, blue: 0.120)
    static let elevatedPanel = Color(red: 0.102, green: 0.120, blue: 0.160)

    // MARK: - Metallic Gold Accents
    static let gold = Color(red: 0.910, green: 0.750, blue: 0.470)
    static let brushedGold = Color(red: 0.745, green: 0.595, blue: 0.345)
    static let paleGold = Color(red: 0.965, green: 0.875, blue: 0.695)

    // MARK: - Signal Semantics
    static let emerald = Color(red: 0.050, green: 0.780, blue: 0.480)
    static let amber = Color(red: 0.941, green: 0.659, blue: 0.235)
    static let crimson = Color(red: 0.940, green: 0.200, blue: 0.220)

    // MARK: - Typography Ink
    static let textPrimary = Color.white.opacity(0.94)
    static let textSecondary = Color.white.opacity(0.64)
    static let textMuted = Color.white.opacity(0.42)

    // MARK: - Borders & Dividers
    static let hairline = Color.white.opacity(0.08)
    static let goldHairline = gold.opacity(0.28)

    static var metallicGoldGradient: LinearGradient {
        LinearGradient(
            colors: [paleGold, gold, brushedGold],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static var cardBorderGradient: LinearGradient {
        LinearGradient(
            colors: [
                Color.white.opacity(0.14),
                Color.white.opacity(0.04),
                gold.opacity(0.12)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

/// Architectural panel container matching deep carbon/obsidian surfaces with subtle top specular border.
struct CarbonPanelModifier: ViewModifier {
    var cornerRadius: CGFloat = 16
    var borderColor: Color? = nil
    var backgroundColor: Color = MotorsportTheme.panel

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(backgroundColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        borderColor.map { AnyShapeStyle($0) }
                            ?? AnyShapeStyle(MotorsportTheme.cardBorderGradient),
                        lineWidth: 1
                    )
            )
            .shadow(color: .black.opacity(0.32), radius: 14, x: 0, y: 8)
    }
}

extension View {
    func carbonPanel(
        cornerRadius: CGFloat = 16,
        borderColor: Color? = nil,
        backgroundColor: Color = MotorsportTheme.panel
    ) -> some View {
        modifier(
            CarbonPanelModifier(
                cornerRadius: cornerRadius,
                borderColor: borderColor,
                backgroundColor: backgroundColor
            )
        )
    }
}
