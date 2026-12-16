import AppKit
import SwiftUI

/// Minimal, adaptive monochrome design system for PhoneControllerMac.
/// Light mode: #FBFBFD off-white canvas with #FFFFFF floating surfaces.
/// Dark mode: #161618 deep charcoal canvas with #1E1E21 floating surfaces.
enum CompanionTheme {
    // MARK: - Adaptive Monochrome Palette

    static let canvas = Color.adaptive(
        light: NSColor(srgbRed: 251 / 255, green: 251 / 255, blue: 253 / 255, alpha: 1),
        dark: NSColor(srgbRed: 22 / 255, green: 22 / 255, blue: 24 / 255, alpha: 1)
    )

    static let cardSurface = Color.adaptive(
        light: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1),
        dark: NSColor(srgbRed: 30 / 255, green: 30 / 255, blue: 34 / 255, alpha: 1)
    )

    static let subtleSurface = Color.adaptive(
        light: NSColor(srgbRed: 243 / 255, green: 243 / 255, blue: 246 / 255, alpha: 1),
        dark: NSColor(srgbRed: 27 / 255, green: 27 / 255, blue: 30 / 255, alpha: 1)
    )

    static let hoverSurface = Color.adaptive(
        light: NSColor.black.withAlphaComponent(0.045),
        dark: NSColor.white.withAlphaComponent(0.065)
    )

    // MARK: - Single Muted Blue Accent

    static let mutedBlue = Color.adaptive(
        light: NSColor(srgbRed: 61 / 255, green: 110 / 255, blue: 201 / 255, alpha: 1),
        dark: NSColor(srgbRed: 100 / 255, green: 144 / 255, blue: 224 / 255, alpha: 1)
    )

    // MARK: - Typography Ink

    static let textPrimary = Color.adaptive(
        light: NSColor(srgbRed: 20 / 255, green: 20 / 255, blue: 22 / 255, alpha: 0.94),
        dark: NSColor(srgbRed: 244 / 255, green: 244 / 255, blue: 246 / 255, alpha: 0.94)
    )

    static let textSecondary = Color.adaptive(
        light: NSColor(srgbRed: 24 / 255, green: 24 / 255, blue: 28 / 255, alpha: 0.56),
        dark: NSColor(srgbRed: 235 / 255, green: 235 / 255, blue: 240 / 255, alpha: 0.56)
    )

    static let textMuted = Color.adaptive(
        light: NSColor(srgbRed: 24 / 255, green: 24 / 255, blue: 28 / 255, alpha: 0.38),
        dark: NSColor(srgbRed: 235 / 255, green: 235 / 255, blue: 240 / 255, alpha: 0.36)
    )

    // MARK: - Restrained Semantic Tones

    static let neutralIndicator = Color.adaptive(
        light: NSColor(srgbRed: 130 / 255, green: 132 / 255, blue: 140 / 255, alpha: 1),
        dark: NSColor(srgbRed: 140 / 255, green: 142 / 255, blue: 150 / 255, alpha: 1)
    )

    static let subtleError = Color.adaptive(
        light: NSColor(srgbRed: 185 / 255, green: 68 / 255, blue: 68 / 255, alpha: 1),
        dark: NSColor(srgbRed: 214 / 255, green: 102 / 255, blue: 102 / 255, alpha: 1)
    )

    static let subtleWarning = Color.adaptive(
        light: NSColor(srgbRed: 168 / 255, green: 118 / 255, blue: 52 / 255, alpha: 1),
        dark: NSColor(srgbRed: 204 / 255, green: 156 / 255, blue: 88 / 255, alpha: 1)
    )

    // MARK: - Hairline 1px Borders

    static let hairline = Color.adaptive(
        light: NSColor.black.withAlphaComponent(0.08),
        dark: NSColor.white.withAlphaComponent(0.085)
    )

    static let hairlineStrong = Color.adaptive(
        light: NSColor.black.withAlphaComponent(0.14),
        dark: NSColor.white.withAlphaComponent(0.14)
    )
}

typealias MotorsportTheme = CompanionTheme

private extension Color {
    static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.darkAqua, .aqua])
            return match == .darkAqua ? dark : light
        })
    }
}

/// Floating monochrome card with a crisp 1px outer hairline border and subtle top-bevel inner highlight.
struct FloatingCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 14
    var accentBorder: Bool = false
    var backgroundColor: Color = CompanionTheme.cardSurface

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(backgroundColor)
            )
            // Subtle top-bevel inner specular highlight
            .overlay(
                RoundedRectangle(cornerRadius: max(0, cornerRadius - 1), style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                colorScheme == .dark
                                    ? Color.white.opacity(0.11)
                                    : Color.white.opacity(0.95),
                                colorScheme == .dark
                                    ? Color.white.opacity(0.02)
                                    : Color.white.opacity(0.20),
                                Color.clear
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
                    .padding(1)
            )
            // 1px architectural hairline border
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        accentBorder
                            ? CompanionTheme.mutedBlue.opacity(0.42)
                            : CompanionTheme.hairline,
                        lineWidth: 1
                    )
            )
            .shadow(
                color: colorScheme == .dark
                    ? Color.black.opacity(0.30)
                    : Color.black.opacity(0.045),
                radius: colorScheme == .dark ? 16 : 12,
                x: 0,
                y: colorScheme == .dark ? 7 : 4
            )
    }
}

extension View {
    func floatingCard(
        cornerRadius: CGFloat = 14,
        accentBorder: Bool = false,
        backgroundColor: Color = CompanionTheme.cardSurface
    ) -> some View {
        modifier(
            FloatingCardModifier(
                cornerRadius: cornerRadius,
                accentBorder: accentBorder,
                backgroundColor: backgroundColor
            )
        )
    }
}
