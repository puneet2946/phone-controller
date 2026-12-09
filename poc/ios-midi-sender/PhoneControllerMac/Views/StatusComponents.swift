import SwiftUI

/// Compact status pill with a subtle luminous indicator dot and tracked uppercase label.
struct StatusPill: View {
    let text: String
    let color: Color
    var isPulsing: Bool = false

    @State private var pulse = false

    var body: some View {
        HStack(spacing: 7) {
            ZStack {
                if isPulsing {
                    Circle()
                        .fill(color.opacity(0.38))
                        .frame(width: 12, height: 12)
                        .scaleEffect(pulse ? 1.35 : 0.8)
                        .opacity(pulse ? 0.0 : 0.75)
                }

                Circle()
                    .fill(color)
                    .frame(width: 6, height: 6)
            }
            .frame(width: 10, height: 10)

            Text(text)
                .font(.system(size: 10, weight: .bold))
                .tracking(1.1)
                .foregroundStyle(color)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(
            Capsule(style: .continuous)
                .fill(MotorsportTheme.elevatedPanel)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(color.opacity(0.32), lineWidth: 1)
        )
        .onAppear {
            if isPulsing {
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: false)) {
                    pulse = true
                }
            }
        }
        .onChange(of: isPulsing) { _, active in
            if active {
                pulse = false
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: false)) {
                    pulse = true
                }
            } else {
                pulse = false
            }
        }
    }
}

/// Hardware-enforced USB-C-only transport badge.
struct USBOnlyBadge: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "cable.connector")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(MotorsportTheme.gold)

            Text("USB-C ONLY")
                .font(.system(size: 10, weight: .bold))
                .tracking(1.1)
                .foregroundStyle(MotorsportTheme.paleGold)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            Capsule(style: .continuous)
                .fill(MotorsportTheme.gold.opacity(0.10))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(MotorsportTheme.goldHairline, lineWidth: 1)
        )
        .help("Wired USB-C transport only. Wi-Fi fallback is disabled.")
    }
}

/// Telemetry data chip with monospaced numeric alignment.
struct TelemetryMetricChip: View {
    let label: String
    let value: String
    var accent: Color = MotorsportTheme.textPrimary

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label.uppercased())
                .font(.system(size: 9, weight: .semibold))
                .tracking(1.0)
                .foregroundStyle(MotorsportTheme.textMuted)

            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(accent)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(MotorsportTheme.chassis)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(MotorsportTheme.hairline, lineWidth: 1)
        )
    }
}

/// Subsystem card for Controller Engine, MIDI Output, and Keyboard Output.
struct SubsystemCard: View {
    let iconName: String
    let title: String
    let subtitle: String
    let badgeText: String
    let badgeColor: Color
    let footnote: String
    var toggleAction: (() -> Void)? = nil
    var toggleLabel: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(badgeColor.opacity(0.12))
                        .frame(width: 32, height: 32)
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(badgeColor.opacity(0.28), lineWidth: 1)
                        )

                    Image(systemName: iconName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(badgeColor)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(MotorsportTheme.textPrimary)

                    Text(badgeText)
                        .font(.system(size: 9.5, weight: .bold))
                        .tracking(1.0)
                        .foregroundStyle(badgeColor)
                }

                Spacer(minLength: 4)

                if let toggleAction, let toggleLabel {
                    Button(action: toggleAction) {
                        Text(toggleLabel)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(MotorsportTheme.textSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(MotorsportTheme.chassis)
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(MotorsportTheme.hairline, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            Text(subtitle)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(MotorsportTheme.textPrimary.opacity(0.88))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            Divider()
                .overlay(MotorsportTheme.hairline)

            Text(footnote)
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(MotorsportTheme.textMuted)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        .carbonPanel(cornerRadius: 15)
    }
}

/// Restrained metallic gold CTA button for primary connection actions.
struct MotorsportActionButtonStyle: ButtonStyle {
    var prominent: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(prominent ? MotorsportTheme.obsidian : MotorsportTheme.textPrimary)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background {
                if prominent {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(MotorsportTheme.metallicGoldGradient)
                        .opacity(configuration.isPressed ? 0.85 : 1.0)
                } else {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(MotorsportTheme.elevatedPanel)
                        .opacity(configuration.isPressed ? 0.78 : 1.0)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        prominent ? MotorsportTheme.paleGold.opacity(0.45) : MotorsportTheme.hairline,
                        lineWidth: 1
                    )
            )
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}
