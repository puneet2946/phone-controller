import AppKit
import SwiftUI

struct MenuBarPopoverView: View {
    @Bindable var model: CompanionViewModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss

    private var isConnecting: Bool {
        if case .connecting = model.connectionState {
            return true
        }
        return false
    }

    private var isEngineFaulted: Bool {
        guard model.manageProcesses else { return false }
        if case .failed = model.lifecycleManager.controllerServerState { return true }
        if case .failed = model.lifecycleManager.midiReceiverState { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow
            connectionCard
            gameControlsCard

            Divider()
                .overlay(CompanionTheme.hairline)

            actionMenuList
        }
        .padding(14)
        .frame(width: 344)
        .background(CompanionTheme.canvas)
        .onAppear {
            model.lifecycleManager.refreshAccessibilityStatus()
        }
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(spacing: 10) {
            Image("BrandEmblem")
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(width: 24, height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(CompanionTheme.hairlineStrong, lineWidth: 1)
                )

            VStack(alignment: .leading, spacing: 1) {
                Text("PhoneController")
                    .font(.system(size: 13, weight: .semibold))
                    .tracking(-0.25)
                    .foregroundStyle(CompanionTheme.textPrimary)

                Text("USB-C Direct")
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundStyle(CompanionTheme.textMuted)
            }

            Spacer(minLength: 8)

            StatusPill(
                text: model.connectionState.badgeText,
                color: model.connectionState.accentColor,
                isPulsing: isConnecting
            )
        }
    }

    // MARK: - Connection & Pairing Card

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(connectionTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .tracking(-0.2)
                        .foregroundStyle(CompanionTheme.textPrimary)
                        .lineLimit(1)

                    Text(connectionSubtitle)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(CompanionTheme.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                primaryConnectionButton
            }

            if let pairingCode = model.lifecycleManager.pairingCode,
               case .disconnected = model.connectionState
            {
                PairingCodeInlinePill(code: pairingCode)
            } else if let pairingCode = model.lifecycleManager.pairingCode,
                      case .connecting = model.connectionState
            {
                PairingCodeInlinePill(code: pairingCode)
            } else if isEngineFaulted {
                inlineFaultBanner
            }

            if case .connected(let telemetry) = model.connectionState {
                HStack(spacing: 8) {
                    TelemetryMetricChip(
                        label: "Latency",
                        value: String(format: "%.1f ms", telemetry.latencyMilliseconds),
                        accent: CompanionTheme.mutedBlue
                    )
                    TelemetryMetricChip(
                        label: "Rate",
                        value: "\(telemetry.packetRateHz) Hz",
                        accent: CompanionTheme.textPrimary
                    )
                    TelemetryMetricChip(
                        label: "Session",
                        value: telemetry.sessionDurationText,
                        accent: CompanionTheme.textSecondary
                    )
                }
            } else if case .error(let error) = model.connectionState {
                Text(error.message)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(CompanionTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .floatingCard(
            cornerRadius: 12,
            accentBorder: isConnecting || isConnectedState
        )
    }

    private var isConnectedState: Bool {
        if case .connected = model.connectionState { return true }
        return false
    }

    private var connectionTitle: String {
        switch model.connectionState {
        case .disconnected:
            return "Ready for USB-C"
        case .connecting(let deviceName, _):
            return deviceName
        case .connected(let telemetry):
            return telemetry.deviceName
        case .error(let error):
            return error.title
        }
    }

    private var connectionSubtitle: String {
        switch model.connectionState {
        case .disconnected:
            if model.manageProcesses, !model.usbTransport.discoveredUSBDevices.isEmpty {
                return "\(model.usbTransport.discoveredUSBDevices.count) iPhone detected"
            }
            return "Plug in iPhone to start"
        case .connecting(_, let stage):
            return stage.label
        case .connected:
            return "USB-C Active"
        case .error(let error):
            return error.code
        }
    }

    @ViewBuilder
    private var primaryConnectionButton: some View {
        switch model.connectionState {
        case .disconnected:
            Button(model.manageProcesses ? (model.usbTransport.discoveredUSBDevices.isEmpty ? "Retry USB" : "Connect") : "Simulate") {
                model.performPrimaryAction()
            }
            .buttonStyle(CompanionActionButtonStyle(prominent: true))

        case .connecting:
            Button("Cancel") {
                model.performPrimaryAction()
            }
            .buttonStyle(CompanionActionButtonStyle(prominent: false))

        case .connected:
            Button("Disconnect") {
                model.performPrimaryAction()
            }
            .buttonStyle(CompanionActionButtonStyle(prominent: false))

        case .error:
            Button(model.manageProcesses ? "Retry USB" : "Retry") {
                model.performPrimaryAction()
            }
            .buttonStyle(CompanionActionButtonStyle(prominent: true))
        }
    }

    private var inlineFaultBanner: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(CompanionTheme.subtleError)
                .frame(width: 6, height: 6)

            Text("Controller engine fault")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(CompanionTheme.textSecondary)

            Spacer(minLength: 6)

            Button("Restart") {
                Task { await model.restartEngines() }
            }
            .buttonStyle(CompanionActionButtonStyle(prominent: false))
            .disabled(model.lifecycleManager.isTransitioning)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(CompanionTheme.subtleSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(CompanionTheme.subtleError.opacity(0.25), lineWidth: 1)
        )
    }

    // MARK: - Background Game Output Card

    private var gameControlsCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Circle()
                    .fill(model.keyboardOutputState.accentColor)
                    .frame(width: 7, height: 7)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text("Game Keyboard Input")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(CompanionTheme.textPrimary)

                    Text(gameControlsSubtitle)
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(CompanionTheme.textMuted)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Toggle(
                    "Enable Game Keyboard Input",
                    isOn: Binding(
                        get: { model.settings.keyboardOutputEnabled },
                        set: { model.setKeyboardOutputEnabled($0) }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            if !model.lifecycleManager.accessibilityTrusted {
                Divider()
                    .overlay(CompanionTheme.hairline)

                HStack(spacing: 8) {
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(CompanionTheme.subtleWarning)

                    Text("Accessibility required")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(CompanionTheme.subtleWarning)
                        .lineLimit(1)

                    Spacer(minLength: 6)

                    Button("Authorize...") {
                        model.requestAccessibilityPermission()
                        dismiss()
                    }
                    .buttonStyle(CompanionActionButtonStyle(prominent: false))
                }
            }
        }
        .padding(12)
        .floatingCard(cornerRadius: 12)
    }

    private var gameControlsSubtitle: String {
        guard model.settings.keyboardOutputEnabled else {
            return "Paused — held keys released"
        }
        return "←/→ Steer · ↑ Gas · ↓ Drift · Space"
    }

    // MARK: - Window & App Menu Actions

    private var actionMenuList: some View {
        VStack(spacing: 2) {
            MenuBarActionRow(
                title: "Controller Window...",
                systemImage: "iphone.gen3"
            ) {
                presentWindow(id: "main")
            }

            MenuBarActionRow(
                title: "Diagnostics...",
                systemImage: "waveform.path.ecg",
                shortcutHint: "⌘D"
            ) {
                presentWindow(id: "diagnostics")
            }

            MenuBarActionRow(
                title: "Settings...",
                systemImage: "gearshape",
                shortcutHint: "⌘,"
            ) {
                presentSettings()
            }

            Divider()
                .overlay(CompanionTheme.hairline)
                .padding(.vertical, 4)

            MenuBarActionRow(
                title: "Quit PhoneController",
                systemImage: "power",
                shortcutHint: "⌘Q"
            ) {
                NSApplication.shared.terminate(nil)
            }
        }
    }

    private func presentWindow(id: String) {
        dismiss()
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: id)
    }

    private func presentSettings() {
        dismiss()
        NSApp.activate(ignoringOtherApps: true)
        openSettings()
    }
}

private struct MenuBarActionRow: View {
    let title: String
    let systemImage: String
    var shortcutHint: String? = nil
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isHovered ? CompanionTheme.textPrimary : CompanionTheme.textSecondary)
                    .frame(width: 16)

                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(CompanionTheme.textPrimary)

                Spacer(minLength: 8)

                if let shortcutHint {
                    Text(shortcutHint)
                        .font(.system(size: 11, weight: .regular, design: .monospaced))
                        .foregroundStyle(CompanionTheme.textMuted)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHovered ? CompanionTheme.hoverSurface : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

@MainActor
private func previewMenuBarPopover(
    preset: PreviewConnectionPreset,
    pairingCode: String? = nil
) -> some View {
    let model = CompanionViewModel(initialPreset: preset)
    if let pairingCode {
        model.lifecycleManager.pairingCode = pairingCode
    }
    return MenuBarPopoverView(model: model)
}

#Preview("MenuBar · Disconnected Light") {
    previewMenuBarPopover(preset: .disconnected, pairingCode: "744863")
        .preferredColorScheme(.light)
}

#Preview("MenuBar · Connected Dark") {
    previewMenuBarPopover(preset: .connected)
        .preferredColorScheme(.dark)
}
