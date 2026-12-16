import AppKit
import SwiftUI

/// Restrained status pill with a subtle indicator dot and clean monochrome framing.
struct StatusPill: View {
    let text: String
    let color: Color
    var isPulsing: Bool = false

    @State private var pulse = false

    var body: some View {
        HStack(spacing: 6) {
            ZStack {
                if isPulsing {
                    Circle()
                        .fill(color.opacity(0.32))
                        .frame(width: 11, height: 11)
                        .scaleEffect(pulse ? 1.45 : 0.8)
                        .opacity(pulse ? 0.0 : 0.75)
                }

                Circle()
                    .fill(color)
                    .frame(width: 6, height: 6)
            }
            .frame(width: 10, height: 10)

            Text(text)
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.7)
                .lineLimit(1)
                .foregroundStyle(color == CompanionTheme.neutralIndicator ? CompanionTheme.textSecondary : color)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Capsule(style: .continuous)
                .fill(CompanionTheme.subtleSurface)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(
                    color == CompanionTheme.neutralIndicator
                        ? CompanionTheme.hairline
                        : color.opacity(0.28),
                    lineWidth: 1
                )
        )
        .onAppear {
            if isPulsing {
                withAnimation(.easeInOut(duration: 1.15).repeatForever(autoreverses: false)) {
                    pulse = true
                }
            }
        }
        .onChange(of: isPulsing) { _, active in
            if active {
                pulse = false
                withAnimation(.easeInOut(duration: 1.15).repeatForever(autoreverses: false)) {
                    pulse = true
                }
            } else {
                pulse = false
            }
        }
    }
}

/// Quiet monochrome badge indicating hardware-enforced USB-C-only transport.
struct USBOnlyBadge: View {
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "cable.connector")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(CompanionTheme.textSecondary)

            Text("USB-C ONLY")
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(CompanionTheme.textSecondary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4.5)
        .background(
            Capsule(style: .continuous)
                .fill(CompanionTheme.subtleSurface)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(CompanionTheme.hairline, lineWidth: 1)
        )
        .help("Wired USB-C transport only. Wi-Fi fallback is disabled.")
    }
}

/// Telemetry data chip with tabular monospaced numeric alignment.
struct TelemetryMetricChip: View {
    let label: String
    let value: String
    var accent: Color = CompanionTheme.textPrimary

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label.uppercased())
                .font(.system(size: 9, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(CompanionTheme.textMuted)

            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(accent)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(CompanionTheme.subtleSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(CompanionTheme.hairline, lineWidth: 1)
        )
    }
}

/// Minimal floating subsystem card with progressive disclosure of secondary actions on hover.
struct SubsystemCard: View {
    let iconName: String
    let title: String
    let subtitle: String
    let badgeText: String
    let badgeColor: Color
    let footnote: String
    var toggleAction: (() -> Void)? = nil
    var toggleLabel: String? = nil

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(CompanionTheme.subtleSurface)
                        .frame(width: 30, height: 30)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(CompanionTheme.hairline, lineWidth: 1)
                        )

                    Image(systemName: iconName)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(badgeColor == CompanionTheme.textMuted ? CompanionTheme.textSecondary : badgeColor)
                }

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .tracking(-0.25)
                        .foregroundStyle(CompanionTheme.textPrimary)
                        .lineLimit(1)

                    HStack(spacing: 5) {
                        Circle()
                            .fill(badgeColor)
                            .frame(width: 5, height: 5)

                        Text(badgeText)
                            .font(.system(size: 9.5, weight: .semibold))
                            .tracking(0.6)
                            .foregroundStyle(badgeColor)
                    }
                }

                Spacer(minLength: 0)
            }
            .overlay(alignment: .topTrailing) {
                if isHovered, let toggleAction, let toggleLabel {
                    Button(action: toggleAction) {
                        Text(toggleLabel)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(CompanionTheme.textPrimary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(CompanionTheme.cardSurface)
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(CompanionTheme.hairlineStrong, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .transition(.opacity.combined(with: .scale(scale: 0.95)))
                    .accessibilityLabel("\(toggleLabel) \(title)")
                }
            }

            Text(subtitle)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(CompanionTheme.textSecondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            Divider()
                .overlay(CompanionTheme.hairline)

            Text(footnote)
                .font(.system(size: 10.5, weight: .regular))
                .foregroundStyle(isHovered ? CompanionTheme.textSecondary : CompanionTheme.textMuted)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(15)
        .frame(maxWidth: .infinity, minHeight: 142, alignment: .topLeading)
        .floatingCard(cornerRadius: 13)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.16)) {
                isHovered = hovering
            }
        }
    }
}

/// Minimal pairing code row with monospace digits and a quiet Copy button.
struct PairingCodeInlinePill: View {
    let code: String

    @State private var isHovered = false
    @State private var copied = false

    var body: some View {
        HStack(spacing: 12) {
            Text("Pairing Code")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(CompanionTheme.textSecondary)

            Spacer(minLength: 8)

            Text(code)
                .font(.system(size: 17, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .tracking(3.0)
                .foregroundStyle(CompanionTheme.textPrimary)
                .textSelection(.enabled)

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(code, forType: .string)
                copied = true
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.4))
                    copied = false
                }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(copied ? CompanionTheme.mutedBlue : CompanionTheme.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isHovered || copied ? CompanionTheme.cardSurface : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(isHovered || copied ? CompanionTheme.hairline : Color.clear, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .opacity(isHovered || copied ? 1.0 : 0.55)
            .help(copied ? "Copied" : "Copy pairing code")
            .accessibilityLabel("Copy pairing code")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(CompanionTheme.subtleSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(CompanionTheme.hairline, lineWidth: 1)
        )
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) {
                isHovered = hovering
            }
        }
    }
}

/// Restrained button style using muted blue for primary CTAs and crisp monochrome hairline for secondary actions.
struct CompanionActionButtonStyle: ButtonStyle {
    var prominent: Bool = true
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(prominent ? Color.white : CompanionTheme.textPrimary)
            .padding(.horizontal, 14)
            .padding(.vertical, 7.5)
            .background {
                if prominent {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(CompanionTheme.mutedBlue)
                        .opacity(configuration.isPressed ? 0.86 : 1.0)
                } else {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(configuration.isPressed ? CompanionTheme.subtleSurface : CompanionTheme.cardSurface)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(prominent ? 0.25 : (colorScheme == .dark ? 0.10 : 0.90)),
                                Color.clear
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
                    .padding(1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        prominent ? CompanionTheme.mutedBlue.opacity(0.45) : CompanionTheme.hairlineStrong,
                        lineWidth: 1
                    )
            )
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

typealias MotorsportActionButtonStyle = CompanionActionButtonStyle
