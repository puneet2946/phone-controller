import SwiftUI

struct DiagnosticsView: View {
    @Bindable var model: CompanionViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTab: DiagnosticsTab = .overview

    enum DiagnosticsTab: String, CaseIterable, Identifiable {
        case overview = "Overview & Events"
        case console = "Engine Console"

        var id: String { rawValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            Picker("Diagnostics View", selection: $selectedTab) {
                ForEach(DiagnosticsTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if selectedTab == .overview {
                previewStateInspector
                transportSpecCard
                usbMuxDiagnosticsCard
                eventLogSection
            } else {
                engineProcessGrid
                engineConsoleSection
            }

            footerActions
        }
        .padding(22)
        .frame(width: 700, height: 610)
        .background(MotorsportTheme.obsidian)
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("Diagnostics & Transport Inspector")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(MotorsportTheme.textPrimary)

                Text("Inspect USB-C multiplexing, usbmuxd tunnel health, managed runtime processes, and output readiness.")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(MotorsportTheme.textSecondary)
            }

            Spacer()

            Button("Done") {
                dismiss()
            }
            .buttonStyle(MotorsportActionButtonStyle(prominent: false))
            .keyboardShortcut(.cancelAction)
        }
    }

    // MARK: - Overview Tab

    private var previewStateInspector: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("CONNECTION STATE PREVIEW")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(1.1)
                    .foregroundStyle(MotorsportTheme.gold)

                Spacer()

                Text("UI State Inspector")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(MotorsportTheme.textMuted)
            }

            Picker("Preview Connection State", selection: Binding(
                get: { model.activePreset },
                set: { model.applyPreviewPreset($0) }
            )) {
                ForEach(PreviewConnectionPreset.allCases) { preset in
                    Text(preset.rawValue).tag(preset)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        .padding(14)
        .carbonPanel(cornerRadius: 12)
    }

    private var transportSpecCard: some View {
        HStack(spacing: 16) {
            specItem(title: "Transport", value: "USB-C Direct Only")
            Divider().frame(height: 28).overlay(MotorsportTheme.hairline)
            specItem(title: "Wi-Fi Fallback", value: "Disabled")
            Divider().frame(height: 28).overlay(MotorsportTheme.hairline)
            specItem(title: "MIDI Destination", value: "\"\(model.midiEndpointName)\" Ch \(model.settings.midiChannel)")
            Divider().frame(height: 28).overlay(MotorsportTheme.hairline)
            specItem(
                title: "Accessibility",
                value: model.lifecycleManager.accessibilityTrusted ? "Granted" : "Not Granted"
            )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .carbonPanel(cornerRadius: 12)
    }

    private var usbMuxDiagnosticsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("USB-C MULTIPLEXER (USBMUXD)")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(1.1)
                    .foregroundStyle(MotorsportTheme.gold)

                Spacer()

                if model.manageProcesses {
                    Button("Reconnect USB") {
                        model.reconnectUSB()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(MotorsportTheme.gold)
                }
            }

            HStack(spacing: 14) {
                specItem(
                    title: "Daemon Socket",
                    value: USBTransportConstants.usbmuxdSocketPath
                )
                Divider().frame(height: 28).overlay(MotorsportTheme.hairline)
                specItem(
                    title: "iPhone Target",
                    value: "127.0.0.1:\(USBTransportConstants.iphoneListenerPort)"
                )
                Divider().frame(height: 28).overlay(MotorsportTheme.hairline)
                specItem(
                    title: "Local Server",
                    value: model.lifecycleManager.websocketListenEndpoint ?? "ws://127.0.0.1:\(USBTransportConstants.localControllerServerPort)"
                )
                Divider().frame(height: 28).overlay(MotorsportTheme.hairline)
                specItem(
                    title: "Pairing Code",
                    value: model.lifecycleManager.pairingCode ?? "Standby"
                )
            }

            Divider().overlay(MotorsportTheme.hairline)

            HStack(spacing: 14) {
                specItem(
                    title: "USB Devices",
                    value: usbDeviceSummary
                )
                Divider().frame(height: 28).overlay(MotorsportTheme.hairline)
                specItem(
                    title: "Ignored Non-USB",
                    value: "\(model.usbTransport.ignoredNonUSBDevices.count) (Network)"
                )
                Divider().frame(height: 28).overlay(MotorsportTheme.hairline)
                specItem(
                    title: "Wired RTT",
                    value: model.usbTransport.lastLatencyMs.map { String(format: "%.1f ms", $0) } ?? "--"
                )
                Divider().frame(height: 28).overlay(MotorsportTheme.hairline)
                specItem(
                    title: "Relayed Frames",
                    value: "\(model.usbTransport.totalPacketsRelayed) (\(model.usbTransport.packetRateHz) Hz)"
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .carbonPanel(cornerRadius: 12)
    }

    private var usbDeviceSummary: String {
        if let active = model.usbTransport.activeDevice {
            return "#\(active.deviceID) · \(active.linkSpeedDescription)"
        }
        if let first = model.usbTransport.discoveredUSBDevices.first {
            return "#\(first.deviceID) · \(first.linkSpeedDescription)"
        }
        return "None detected"
    }

    private func specItem(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.uppercased())
                .font(.system(size: 9, weight: .bold))
                .tracking(0.9)
                .foregroundStyle(MotorsportTheme.textMuted)

            Text(value)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(MotorsportTheme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var eventLogSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("EVENT LOG")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(1.1)
                    .foregroundStyle(MotorsportTheme.textMuted)

                Spacer()

                Text("\(model.diagnostics.count) entries")
                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                    .foregroundStyle(MotorsportTheme.textMuted)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(model.diagnostics) { entry in
                        HStack(alignment: .top, spacing: 10) {
                            Text(Self.timeFormatter.string(from: entry.timestamp))
                                .font(.system(size: 11, weight: .regular, design: .monospaced))
                                .foregroundStyle(MotorsportTheme.textMuted)

                            Text(entry.severity.rawValue)
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(entry.severity.color)
                                .frame(width: 42, alignment: .leading)

                            Text(entry.subsystem)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(MotorsportTheme.textSecondary)
                                .frame(width: 82, alignment: .leading)

                            Text(entry.message)
                                .font(.system(size: 11.5, weight: .regular))
                                .foregroundStyle(MotorsportTheme.textPrimary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(MotorsportTheme.chassis)
                        )
                    }
                }
                .padding(10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .carbonPanel(cornerRadius: 12)
        }
    }

    // MARK: - Engine Console Tab

    private var engineProcessGrid: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("MANAGED RUNTIME PROCESSES")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(1.1)
                    .foregroundStyle(MotorsportTheme.gold)

                Spacer()

                if model.manageProcesses {
                    HStack(spacing: 8) {
                        Button(model.lifecycleManager.hasAnyActiveProcess ? "Stop Engines" : "Start Engines") {
                            Task { await model.toggleEngines() }
                        }
                        .buttonStyle(MotorsportActionButtonStyle(prominent: false))
                        .disabled(model.lifecycleManager.isTransitioning)

                        Button("Restart") {
                            Task { await model.restartEngines() }
                        }
                        .buttonStyle(MotorsportActionButtonStyle(prominent: true))
                        .disabled(model.lifecycleManager.isTransitioning)
                    }
                }
            }

            HStack(spacing: 10) {
                processTile(
                    name: "Swift MIDI Receiver",
                    status: model.lifecycleManager.midiReceiverState.label,
                    color: colorForProcessState(model.lifecycleManager.midiReceiverState)
                )
                processTile(
                    name: "Node Controller Server",
                    status: model.lifecycleManager.controllerServerState.label,
                    color: colorForProcessState(model.lifecycleManager.controllerServerState)
                )
                processTile(
                    name: "MIDI Output Bridge",
                    status: model.lifecycleManager.midiOutputBridgeState.shortLabel,
                    color: colorForBridgeState(model.lifecycleManager.midiOutputBridgeState)
                )
                processTile(
                    name: "Keyboard Bridge",
                    status: model.lifecycleManager.keyboardBridgeState.shortLabel,
                    color: colorForBridgeState(model.lifecycleManager.keyboardBridgeState)
                )
            }
        }
        .padding(14)
        .carbonPanel(cornerRadius: 12)
    }

    private func processTile(name: String, status: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(MotorsportTheme.textPrimary)

            Text(status)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(color)
                .lineLimit(2)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(MotorsportTheme.chassis)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(MotorsportTheme.hairline, lineWidth: 1)
        )
    }

    private var engineConsoleSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("CAPTURED STDOUT / STDERR")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(1.1)
                    .foregroundStyle(MotorsportTheme.textMuted)

                Spacer()

                Button("Clear Console") {
                    model.lifecycleManager.clearLogs()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(MotorsportTheme.textSecondary)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    if model.lifecycleManager.consoleLogs.isEmpty {
                        Text("No process output captured yet.")
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(MotorsportTheme.textMuted)
                            .padding(10)
                    } else {
                        ForEach(model.lifecycleManager.consoleLogs) { entry in
                            HStack(alignment: .top, spacing: 8) {
                                Text(Self.timeFormatter.string(from: entry.timestamp))
                                    .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                                    .foregroundStyle(MotorsportTheme.textMuted)

                                Text(entry.stream.rawValue)
                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(entry.stream == .stderr ? MotorsportTheme.crimson : (entry.stream == .lifecycle ? MotorsportTheme.gold : MotorsportTheme.emerald))
                                    .frame(width: 28, alignment: .leading)

                                Text(entry.source)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(MotorsportTheme.textSecondary)
                                    .frame(width: 108, alignment: .leading)

                                Text(entry.line)
                                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                                    .foregroundStyle(MotorsportTheme.textPrimary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(MotorsportTheme.chassis)
                            )
                        }
                    }
                }
                .padding(10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .carbonPanel(cornerRadius: 12)
        }
    }

    private func colorForProcessState(_ state: ProcessRunState) -> Color {
        switch state {
        case .stopped:
            return MotorsportTheme.textMuted
        case .starting, .stopping:
            return MotorsportTheme.amber
        case .running:
            return MotorsportTheme.emerald
        case .failed:
            return MotorsportTheme.crimson
        }
    }

    private func colorForBridgeState(_ state: DependencyBridgeState) -> Color {
        switch state {
        case .idle, .stopped:
            return MotorsportTheme.textMuted
        case .starting:
            return MotorsportTheme.amber
        case .ready:
            return MotorsportTheme.emerald
        case .permissionRequired:
            return MotorsportTheme.amber
        case .failed:
            return MotorsportTheme.crimson
        }
    }

    private var footerActions: some View {
        HStack {
            Button("Clear Log") {
                model.clearDiagnostics()
            }
            .buttonStyle(MotorsportActionButtonStyle(prominent: false))

            Spacer()

            Button("Copy Diagnostic Report") {
                model.copyDiagnosticsToPasteboard()
            }
            .buttonStyle(MotorsportActionButtonStyle(prominent: true))
        }
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}
