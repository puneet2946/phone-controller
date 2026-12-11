import SwiftUI

struct MainWindowView: View {
    @Bindable var model: CompanionViewModel

    var body: some View {
        ZStack {
            backgroundBackdrop

            VStack(spacing: 18) {
                headerBar
                heroConnectionCard
                subsystemGrid
                Spacer(minLength: 0)
                footerBar
            }
            .padding(.horizontal, 26)
            .padding(.top, 38)
            .padding(.bottom, 20)
        }
        .frame(minWidth: 800, minHeight: 540)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $model.isDiagnosticsPresented) {
            DiagnosticsView(model: model)
        }
    }

    // MARK: - Backdrop

    private var backgroundBackdrop: some View {
        ZStack {
            MotorsportTheme.obsidian.ignoresSafeArea()

            RadialGradient(
                colors: [
                    heroGlowColor.opacity(0.14),
                    heroGlowColor.opacity(0.04),
                    .clear
                ],
                center: UnitPoint(x: 0.5, y: 0.28),
                startRadius: 20,
                endRadius: 460
            )
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 0.35), value: model.connectionState)
        }
    }

    private var heroGlowColor: Color {
        switch model.connectionState {
        case .disconnected:
            return MotorsportTheme.gold
        case .connecting:
            return MotorsportTheme.gold
        case .connected:
            return MotorsportTheme.emerald
        case .error:
            return MotorsportTheme.crimson
        }
    }

    // MARK: - Header Identity & Navigation

    private var headerBar: some View {
        HStack(spacing: 14) {
            HStack(spacing: 12) {
                Image("BrandEmblem")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(MotorsportTheme.goldHairline, lineWidth: 1)
                    )
                    .shadow(color: MotorsportTheme.gold.opacity(0.18), radius: 8, x: 0, y: 2)

                VStack(alignment: .leading, spacing: 2) {
                    Text("PhoneController")
                        .font(.system(size: 16, weight: .semibold))
                        .tracking(0.2)
                        .foregroundStyle(MotorsportTheme.textPrimary)

                    Text("MACOS COMPANION")
                        .font(.system(size: 9.5, weight: .bold))
                        .tracking(1.6)
                        .foregroundStyle(MotorsportTheme.gold)
                }
            }

            Spacer()

            HStack(spacing: 10) {
                USBOnlyBadge()

                StatusPill(
                    text: model.connectionState.badgeText,
                    color: model.connectionState.accentColor,
                    isPulsing: isConnecting
                )

                headerUtilityButton(
                    systemImage: "waveform.path.ecg",
                    label: "Diagnostics"
                ) {
                    model.isDiagnosticsPresented = true
                }
                .keyboardShortcut("d", modifiers: .command)

                SettingsLink {
                    HStack(spacing: 5) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("Settings")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(MotorsportTheme.textSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(MotorsportTheme.panel)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(MotorsportTheme.hairline, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .help("Open Settings (⌘,)")
            }
        }
    }

    private func headerUtilityButton(
        systemImage: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 11.5, weight: .semibold))
                Text(label)
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(MotorsportTheme.textSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(MotorsportTheme.panel)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(MotorsportTheme.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var isConnecting: Bool {
        if case .connecting = model.connectionState {
            return true
        }
        return false
    }

    // MARK: - Hero Connection Stage

    private var heroConnectionCard: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 18) {
                heroEmblem

                VStack(alignment: .leading, spacing: 5) {
                    Text(heroHeadline)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(MotorsportTheme.textPrimary)

                    Text(heroSubheadline)
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(MotorsportTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 16)

                heroPrimaryControls
            }

            Divider()
                .overlay(MotorsportTheme.hairline)

            heroDetailStrip
        }
        .padding(22)
        .carbonPanel(
            cornerRadius: 18,
            borderColor: heroBorderColor
        )
    }

    private var heroBorderColor: Color? {
        switch model.connectionState {
        case .disconnected:
            return nil
        case .connecting:
            return MotorsportTheme.gold.opacity(0.35)
        case .connected:
            return MotorsportTheme.emerald.opacity(0.38)
        case .error:
            return MotorsportTheme.crimson.opacity(0.48)
        }
    }

    private var heroEmblem: some View {
        ZStack {
            Circle()
                .fill(MotorsportTheme.chassis)
                .frame(width: 60, height: 60)

            Circle()
                .strokeBorder(model.connectionState.accentColor.opacity(0.45), lineWidth: 1.5)
                .frame(width: 60, height: 60)

            Circle()
                .strokeBorder(MotorsportTheme.gold.opacity(0.18), lineWidth: 1)
                .frame(width: 48, height: 48)

            Image(systemName: heroSymbolName)
                .font(.system(size: 23, weight: .medium))
                .foregroundStyle(heroSymbolColor)
        }
    }

    private var heroSymbolName: String {
        switch model.connectionState {
        case .disconnected:
            return "iphone.gen3"
        case .connecting:
            return "cable.connector.horizontal"
        case .connected:
            return "iphone.gen3.radiowaves.left.and.right"
        case .error:
            return "exclamationmark.triangle"
        }
    }

    private var heroSymbolColor: Color {
        switch model.connectionState {
        case .disconnected:
            return MotorsportTheme.gold
        case .connecting:
            return MotorsportTheme.gold
        case .connected:
            return MotorsportTheme.emerald
        case .error:
            return MotorsportTheme.crimson
        }
    }

    private var heroHeadline: String {
        switch model.connectionState {
        case .disconnected:
            return "Connect iPhone via USB-C"
        case .connecting(let deviceName, _):
            return "Linking \(deviceName) over USB-C"
        case .connected(let telemetry):
            return "\(telemetry.deviceName) Connected"
        case .error(let error):
            return error.title
        }
    }

    private var heroSubheadline: String {
        switch model.connectionState {
        case .disconnected:
            if model.manageProcesses {
                return model.usbTransport.lastStatusNote
            }
            return "Attach your iPhone directly with a USB-C cable and launch PhoneController on iOS. Wireless fallback is disabled."
        case .connecting(_, let stage):
            return "Establishing a deterministic wired tunnel (\(stage.label))."
        case .connected(let telemetry):
            return "\(telemetry.systemVersion) · \(telemetry.connectionMedium) bridge verified and ready for telemetry routing."
        case .error(let error):
            return error.message
        }
    }

    @ViewBuilder
    private var heroPrimaryControls: some View {
        switch model.connectionState {
        case .disconnected:
            if model.manageProcesses {
                Button(model.usbTransport.discoveredUSBDevices.isEmpty ? "Retry USB" : "Connect USB-C") {
                    model.performPrimaryAction()
                }
                .buttonStyle(MotorsportActionButtonStyle(prominent: true))
                .help("Scan / reconnect USB-C tunnel via usbmuxd")
            } else {
                Button("Simulate Link") {
                    model.performPrimaryAction()
                }
                .buttonStyle(MotorsportActionButtonStyle(prominent: true))
                .help("Preview connecting state")
            }

        case .connecting:
            Button("Cancel") {
                model.performPrimaryAction()
            }
            .buttonStyle(MotorsportActionButtonStyle(prominent: false))

        case .connected:
            Button("Disconnect") {
                model.performPrimaryAction()
            }
            .buttonStyle(MotorsportActionButtonStyle(prominent: false))

        case .error:
            HStack(spacing: 8) {
                Button("Diagnostics") {
                    model.isDiagnosticsPresented = true
                }
                .buttonStyle(MotorsportActionButtonStyle(prominent: false))

                Button(model.manageProcesses ? "Retry USB" : "Retry Link") {
                    model.performPrimaryAction()
                }
                .buttonStyle(MotorsportActionButtonStyle(prominent: true))
            }
        }
    }

    @ViewBuilder
    private var heroDetailStrip: some View {
        switch model.connectionState {
        case .disconnected:
            HStack(spacing: 12) {
                readinessChip(step: "01", title: "Direct USB-C Cable", detail: "No Wi-Fi or hub hops")
                readinessChip(step: "02", title: "Trust This Mac", detail: "Confirm iPhone prompt")
                if model.manageProcesses, let pairingCode = model.lifecycleManager.pairingCode {
                    readinessChip(step: "PAIR", title: pairingCode, detail: "Enter on iPhone", highlightTitle: true)
                } else {
                    readinessChip(step: "03", title: "Launch Controller", detail: "Open iOS companion")
                }
            }

        case .connecting(_, let activeStage):
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    ForEach(HandshakeStage.allCases, id: \.self) { stage in
                        let isDone = stage.rawValue < activeStage.rawValue
                        let isCurrent = stage == activeStage
                        HStack(spacing: 8) {
                            Image(systemName: isDone ? "checkmark.circle.fill" : (isCurrent ? "dot.radiowaves.left.and.right" : "circle"))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(isDone ? MotorsportTheme.emerald : (isCurrent ? MotorsportTheme.gold : MotorsportTheme.textMuted))

                            Text(stage.label)
                                .font(.system(size: 12, weight: isCurrent ? .semibold : .medium))
                                .foregroundStyle(isCurrent || isDone ? MotorsportTheme.textPrimary : MotorsportTheme.textMuted)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(MotorsportTheme.chassis)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(
                                    isCurrent ? MotorsportTheme.goldHairline : MotorsportTheme.hairline,
                                    lineWidth: 1
                                )
                        )
                    }
                }

                if model.manageProcesses, let pairingCode = model.lifecycleManager.pairingCode {
                    HStack(spacing: 10) {
                        Text("PAIRING CODE")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(1.1)
                            .foregroundStyle(MotorsportTheme.gold)

                        Text(pairingCode)
                            .font(.system(size: 15, weight: .bold, design: .monospaced))
                            .tracking(2.0)
                            .foregroundStyle(MotorsportTheme.textPrimary)

                        Text("Enter this 6-digit code in the iPhone app to authorize the wired controller.")
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundStyle(MotorsportTheme.textSecondary)

                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(MotorsportTheme.gold.opacity(0.08))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(MotorsportTheme.goldHairline, lineWidth: 1)
                    )
                }
            }

        case .connected(let telemetry):
            HStack(spacing: 12) {
                TelemetryMetricChip(
                    label: "Transport",
                    value: telemetry.connectionMedium,
                    accent: MotorsportTheme.gold
                )
                TelemetryMetricChip(
                    label: "Round-Trip",
                    value: String(format: "%.1f ms", telemetry.latencyMilliseconds),
                    accent: MotorsportTheme.emerald
                )
                TelemetryMetricChip(
                    label: "Input Rate",
                    value: "\(telemetry.packetRateHz) Hz",
                    accent: MotorsportTheme.textPrimary
                )
                TelemetryMetricChip(
                    label: "Session",
                    value: telemetry.sessionDurationText,
                    accent: MotorsportTheme.textSecondary
                )
                Spacer(minLength: 0)
            }

        case .error(let error):
            HStack(spacing: 12) {
                Text(error.code)
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(MotorsportTheme.crimson)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(MotorsportTheme.crimson.opacity(0.14))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(MotorsportTheme.crimson.opacity(0.35), lineWidth: 1)
                    )

                Text(error.remediation)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(MotorsportTheme.textPrimary.opacity(0.88))
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(MotorsportTheme.crimson.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(MotorsportTheme.crimson.opacity(0.24), lineWidth: 1)
            )
        }
    }

    private func readinessChip(
        step: String,
        title: String,
        detail: String,
        highlightTitle: Bool = false
    ) -> some View {
        HStack(spacing: 10) {
            Text(step)
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundStyle(MotorsportTheme.gold)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(MotorsportTheme.gold.opacity(0.10))
                )

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(
                        size: highlightTitle ? 13 : 12,
                        weight: highlightTitle ? .bold : .semibold,
                        design: highlightTitle ? .monospaced : .default
                    ))
                    .foregroundStyle(highlightTitle ? MotorsportTheme.gold : MotorsportTheme.textPrimary)

                Text(detail)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(MotorsportTheme.textMuted)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(MotorsportTheme.chassis)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(highlightTitle ? MotorsportTheme.goldHairline : MotorsportTheme.hairline, lineWidth: 1)
        )
    }

    // MARK: - Subsystem Triad

    private var subsystemGrid: some View {
        HStack(spacing: 14) {
            SubsystemCard(
                iconName: "cpu",
                title: "Controller Engine",
                subtitle: model.engineStatus.detail,
                badgeText: model.engineStatus.title.uppercased(),
                badgeColor: model.engineStatus.accentColor,
                footnote: model.engineFootnote,
                toggleAction: model.manageProcesses ? {
                    Task { await model.toggleEngines() }
                } : nil,
                toggleLabel: model.manageProcesses
                    ? (model.lifecycleManager.hasAnyActiveProcess ? "Stop" : "Start")
                    : nil
            )

            SubsystemCard(
                iconName: "pianokeys",
                title: "MIDI Output",
                subtitle: model.midiStatusSummary,
                badgeText: model.midiOutputState.badgeText,
                badgeColor: model.midiOutputState.accentColor,
                footnote: "Steer Pitch Bend · Throttle CC20 · Brake CC21",
                toggleAction: {
                    model.setMidiOutputEnabled(!model.settings.midiOutputEnabled)
                },
                toggleLabel: model.settings.midiOutputEnabled ? "Mute" : "Enable"
            )

            SubsystemCard(
                iconName: "keyboard",
                title: "Keyboard Output",
                subtitle: model.keyboardStatusSummary,
                badgeText: model.keyboardOutputState.badgeText,
                badgeColor: model.keyboardOutputState.accentColor,
                footnote: model.lifecycleManager.accessibilityTrusted
                    ? "Accessibility granted · DRS & Gear Shift HID"
                    : "Requires Accessibility permission in System Settings",
                toggleAction: {
                    model.setKeyboardOutputEnabled(!model.settings.keyboardOutputEnabled)
                },
                toggleLabel: model.settings.keyboardOutputEnabled ? "Mute" : "Enable"
            )
        }
    }

    // MARK: - Footer Strip

    private var footerBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Circle()
                    .fill(MotorsportTheme.gold.opacity(0.75))
                    .frame(width: 5, height: 5)

                Text(model.transportPolicy.subtitle)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(MotorsportTheme.textMuted)
            }

            Spacer()

            Text("Diagnostics: ⌘D   ·   Settings: ⌘,")
                .font(.system(size: 11, weight: .regular, design: .monospaced))
                .foregroundStyle(MotorsportTheme.textMuted)
        }
        .padding(.top, 2)
    }
}
