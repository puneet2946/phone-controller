import AppKit
import SwiftUI

enum SidebarSection: String, CaseIterable, Identifiable {
    case controller = "Controller"
    case subsystems = "Subsystems"
    case inspector = "Inspector"

    var id: String { rawValue }
}

struct MainWindowView: View {
    @Bindable var model: CompanionViewModel
    @State private var selectedSection: SidebarSection? = .controller
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var isSubsystemsStripHovered = false
    @State private var showErrorDetails = false

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
                .navigationSplitViewColumnWidth(min: 190, ideal: 206, max: 240)
        } detail: {
            detailCanvas
        }
        .frame(minWidth: 840, minHeight: 560)
        .navigationTitle("PhoneController")
        .background(WindowAccessibilityBridge(title: "PhoneController"))
        .sheet(isPresented: $model.isDiagnosticsPresented) {
            DiagnosticsView(model: model)
        }
    }

    // MARK: - Vibrancy Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            sidebarHeader
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 12)

            List(selection: $selectedSection) {
                Section("Workspace") {
                    Label("Controller", systemImage: "iphone.gen3")
                        .tag(SidebarSection.controller)

                    Label("Subsystems", systemImage: "square.stack.3d.up")
                        .tag(SidebarSection.subsystems)
                }

                Section("System") {
                    Label("Inspector", systemImage: "waveform.path.ecg")
                        .tag(SidebarSection.inspector)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .tint(CompanionTheme.mutedBlue)

            sidebarFooter
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
        }
    }

    private var sidebarHeader: some View {
        HStack(spacing: 10) {
            Image("BrandEmblem")
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(width: 28, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(CompanionTheme.hairlineStrong, lineWidth: 1)
                )

            Text("PhoneController")
                .font(.system(size: 13.5, weight: .semibold))
                .tracking(-0.3)
                .foregroundStyle(CompanionTheme.textPrimary)
        }
    }

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
                .overlay(CompanionTheme.hairline)

            USBOnlyBadge()
        }
    }

    // MARK: - Detail Canvas

    private var detailCanvas: some View {
        ZStack {
            CompanionTheme.canvas
                .ignoresSafeArea()

            Group {
                switch selectedSection ?? .controller {
                case .controller:
                    controllerWorkspace
                case .subsystems:
                    subsystemsWorkspace
                case .inspector:
                    inspectorWorkspace
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    model.isDiagnosticsPresented = true
                } label: {
                    Label("Diagnostics", systemImage: "waveform.path.ecg")
                        .labelStyle(.titleAndIcon)
                }
                .keyboardShortcut("d", modifiers: .command)
                .help("Open Diagnostics Inspector (⌘D)")

                SettingsLink {
                    Label("Settings", systemImage: "gearshape")
                }
                .help("Open Settings (⌘,)")
            }
        }
    }

    private var isConnecting: Bool {
        if case .connecting = model.connectionState {
            return true
        }
        return false
    }

    private var isConnected: Bool {
        if case .connected = model.connectionState {
            return true
        }
        return false
    }

    // MARK: - Minimal Controller Workspace

    private var controllerWorkspace: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)

            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .center, spacing: 12) {
                    Text("Controller")
                        .font(.system(size: 24, weight: .semibold))
                        .tracking(-0.45)
                        .foregroundStyle(CompanionTheme.textPrimary)

                    Spacer(minLength: 12)

                    StatusPill(
                        text: model.connectionState.badgeText,
                        color: model.connectionState.accentColor,
                        isPulsing: isConnecting
                    )
                }

                heroConnectionCard

                minimalSubsystemStrip
            }
            .frame(maxWidth: 580, alignment: .leading)
            .padding(.horizontal, 32)

            Spacer(minLength: 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Minimal Hero Card

    private var heroConnectionCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 16) {
                heroEmblem

                VStack(alignment: .leading, spacing: 3) {
                    Text(heroHeadline)
                        .font(.system(size: 16.5, weight: .semibold))
                        .tracking(-0.3)
                        .foregroundStyle(CompanionTheme.textPrimary)

                    if let heroShortMeta {
                        Text(heroShortMeta)
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(CompanionTheme.textSecondary)
                    }
                }

                Spacer(minLength: 12)

                heroPrimaryControls
            }

            if hasHeroFooterContent {
                Divider()
                    .overlay(CompanionTheme.hairline)

                heroDetailStrip
            }
        }
        .padding(22)
        .floatingCard(
            cornerRadius: 16,
            accentBorder: isConnecting || isConnected
        )
    }

    private var heroEmblem: some View {
        Image("BrandEmblem")
            .resizable()
            .interpolation(.high)
            .scaledToFill()
            .frame(width: 46, height: 46)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        isConnecting || isConnected
                            ? CompanionTheme.mutedBlue.opacity(0.45)
                            : CompanionTheme.hairlineStrong,
                        lineWidth: 1
                    )
            )
    }

    private var heroHeadline: String {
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

    private var heroShortMeta: String? {
        switch model.connectionState {
        case .disconnected:
            if model.manageProcesses, !model.usbTransport.discoveredUSBDevices.isEmpty {
                return "\(model.usbTransport.discoveredUSBDevices.count) iPhone detected"
            }
            return "Plug in iPhone to begin"
        case .connecting(_, let stage):
            return stage.label
        case .connected:
            return "USB-C Active"
        case .error(let error):
            return error.code
        }
    }

    private var visiblePairingCode: String? {
        model.lifecycleManager.pairingCode
    }

    private var isEngineFaulted: Bool {
        guard model.manageProcesses else { return false }
        if case .failed = model.lifecycleManager.controllerServerState { return true }
        if case .failed = model.lifecycleManager.midiReceiverState { return true }
        return false
    }

    private var hasHeroFooterContent: Bool {
        switch model.connectionState {
        case .disconnected:
            return visiblePairingCode != nil || isEngineFaulted
        case .connecting, .connected, .error:
            return true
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
                .buttonStyle(CompanionActionButtonStyle(prominent: true))
            } else {
                Button("Simulate Link") {
                    model.performPrimaryAction()
                }
                .buttonStyle(CompanionActionButtonStyle(prominent: true))
            }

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
            HStack(spacing: 8) {
                Button("Diagnostics") {
                    model.isDiagnosticsPresented = true
                }
                .buttonStyle(CompanionActionButtonStyle(prominent: false))

                Button(model.manageProcesses ? "Retry USB" : "Retry Link") {
                    model.performPrimaryAction()
                }
                .buttonStyle(CompanionActionButtonStyle(prominent: true))
            }
        }
    }

    @ViewBuilder
    private var heroDetailStrip: some View {
        switch model.connectionState {
        case .disconnected:
            if let pairingCode = visiblePairingCode {
                PairingCodeInlinePill(code: pairingCode)
            } else if isEngineFaulted {
                inlineEngineRecoveryRow
            }

        case .connecting(_, let activeStage):
            VStack(alignment: .leading, spacing: 10) {
                if let pairingCode = visiblePairingCode {
                    PairingCodeInlinePill(code: pairingCode)
                } else if isEngineFaulted {
                    inlineEngineRecoveryRow
                }

                HStack(spacing: 8) {
                    ForEach(HandshakeStage.allCases, id: \.self) { stage in
                        let isDone = stage.rawValue < activeStage.rawValue
                        let isCurrent = stage == activeStage
                        HStack(spacing: 6) {
                            Image(systemName: isDone ? "checkmark.circle.fill" : (isCurrent ? "dot.radiowaves.left.and.right" : "circle"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(isDone || isCurrent ? CompanionTheme.mutedBlue : CompanionTheme.textMuted)

                            Text(stage.label)
                                .font(.system(size: 11.5, weight: isCurrent ? .semibold : .regular))
                                .foregroundStyle(isCurrent || isDone ? CompanionTheme.textPrimary : CompanionTheme.textMuted)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(CompanionTheme.subtleSurface)
                        )
                    }
                }
            }

        case .connected(let telemetry):
            HStack(spacing: 10) {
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

        case .error(let error):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(error.message)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(CompanionTheme.textSecondary)
                        .lineLimit(showErrorDetails ? nil : 1)

                    Spacer(minLength: 8)

                    Button(showErrorDetails ? "Hide" : "Details") {
                        withAnimation(.easeOut(duration: 0.15)) {
                            showErrorDetails.toggle()
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(CompanionTheme.mutedBlue)
                }

                if showErrorDetails {
                    Text(error.remediation)
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(CompanionTheme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var inlineEngineRecoveryRow: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(CompanionTheme.subtleError)
                .frame(width: 6, height: 6)

            Text("Engine fault")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(CompanionTheme.textSecondary)

            Spacer(minLength: 8)

            Button("Restart") {
                Task { await model.restartEngines() }
            }
            .buttonStyle(CompanionActionButtonStyle(prominent: false))
            .disabled(model.lifecycleManager.isTransitioning)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(CompanionTheme.subtleSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(CompanionTheme.subtleError.opacity(0.25), lineWidth: 1)
        )
    }

    // MARK: - Minimal Subsystem Strip

    private var minimalSubsystemStrip: some View {
        HStack(spacing: 0) {
            minimalSubsystemItem(
                title: "Controller Engine",
                color: model.engineStatus.accentColor
            )

            Divider()
                .frame(height: 16)
                .overlay(CompanionTheme.hairline)

            minimalSubsystemItem(
                title: "MIDI Output",
                color: model.midiOutputState.accentColor
            )

            Divider()
                .frame(height: 16)
                .overlay(CompanionTheme.hairline)

            minimalSubsystemItem(
                title: "Keyboard Output",
                color: model.keyboardOutputState.accentColor
            )

            if isSubsystemsStripHovered {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(CompanionTheme.textMuted)
                    .padding(.leading, 6)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity)
        .floatingCard(cornerRadius: 12)
        .contentShape(Rectangle())
        .onTapGesture {
            selectedSection = .subsystems
        }
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) {
                isSubsystemsStripHovered = hovering
            }
        }
        .help("Open Subsystems to configure Engine, MIDI, and Keyboard bridges")
    }

    private func minimalSubsystemItem(title: String, color: Color) -> some View {
        HStack(spacing: 7) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)

            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(CompanionTheme.textSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Subsystems Workspace

    private var subsystemsWorkspace: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                pageHeader(
                    overline: "LOCAL PIPELINE",
                    title: "Subsystems",
                    subtitle: "Manage internal controller engines, CoreMIDI virtual routing, and Accessibility HID permissions."
                )

                VStack(spacing: 12) {
                    subsystemManagementRow(
                        icon: "cpu",
                        title: "Controller Engine",
                        status: model.engineStatus.title,
                        accent: model.engineStatus.accentColor,
                        detail: "\(model.engineStatus.detail) · \(model.engineFootnote)"
                    ) {
                        HStack(spacing: 8) {
                            if model.manageProcesses {
                                Button(model.lifecycleManager.hasAnyActiveProcess ? "Stop" : "Start") {
                                    Task { await model.toggleEngines() }
                                }
                                .buttonStyle(CompanionActionButtonStyle(prominent: false))
                                .disabled(model.lifecycleManager.isTransitioning)

                                Button("Restart") {
                                    Task { await model.restartEngines() }
                                }
                                .buttonStyle(CompanionActionButtonStyle(prominent: true))
                                .disabled(model.lifecycleManager.isTransitioning)
                            } else {
                                Text("Preview Mode")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(CompanionTheme.textMuted)
                            }
                        }
                    }

                    subsystemManagementRow(
                        icon: "pianokeys",
                        title: "MIDI Output",
                        status: model.midiOutputState.badgeText,
                        accent: model.midiOutputState.accentColor,
                        detail: "\(model.midiStatusSummary) · Endpoint \"\(model.midiEndpointName)\" · Pitch Bend, CC20, CC21"
                    ) {
                        Button(model.settings.midiOutputEnabled ? "Mute Output" : "Enable Output") {
                            model.setMidiOutputEnabled(!model.settings.midiOutputEnabled)
                        }
                        .buttonStyle(CompanionActionButtonStyle(prominent: !model.settings.midiOutputEnabled))
                    }

                    subsystemManagementRow(
                        icon: "keyboard",
                        title: "Keyboard Output",
                        status: model.keyboardOutputState.badgeText,
                        accent: model.keyboardOutputState.accentColor,
                        detail: model.keyboardStatusSummary
                    ) {
                        HStack(spacing: 8) {
                            if !model.lifecycleManager.accessibilityTrusted {
                                Button("Grant Accessibility") {
                                    model.requestAccessibilityPermission()
                                }
                                .buttonStyle(CompanionActionButtonStyle(prominent: false))
                            }

                            Button(model.settings.keyboardOutputEnabled ? "Mute Output" : "Enable Output") {
                                model.setKeyboardOutputEnabled(!model.settings.keyboardOutputEnabled)
                            }
                            .buttonStyle(CompanionActionButtonStyle(prominent: !model.settings.keyboardOutputEnabled))
                        }
                    }
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, 34)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity)
        }
    }

    private func pageHeader<Trailing: View>(
        overline: String,
        title: String,
        subtitle: String,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) -> some View {
        HStack(alignment: .bottom, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(overline)
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.9)
                    .foregroundStyle(CompanionTheme.textMuted)

                Text(title)
                    .font(.system(size: 24, weight: .semibold))
                    .tracking(-0.45)
                    .foregroundStyle(CompanionTheme.textPrimary)

                Text(subtitle)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(CompanionTheme.textSecondary)
            }

            Spacer(minLength: 12)

            trailing()
        }
    }

    private func subsystemManagementRow<Actions: View>(
        icon: String,
        title: String,
        status: String,
        accent: Color,
        detail: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(CompanionTheme.subtleSurface)
                    .frame(width: 38, height: 38)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(CompanionTheme.hairline, lineWidth: 1)
                    )

                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(accent == CompanionTheme.textMuted ? CompanionTheme.textSecondary : accent)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .tracking(-0.2)
                        .foregroundStyle(CompanionTheme.textPrimary)

                    Text(status)
                        .font(.system(size: 9.5, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(CompanionTheme.subtleSurface)
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(CompanionTheme.hairline, lineWidth: 1)
                        )
                }

                Text(detail)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(CompanionTheme.textSecondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 12)

            actions()
        }
        .padding(16)
        .floatingCard(cornerRadius: 14)
    }

    // MARK: - Inspector Workspace

    private var inspectorWorkspace: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                pageHeader(
                    overline: "TRANSPORT & TELEMETRY",
                    title: "Transport Inspector",
                    subtitle: "Live usbmuxd tunnel diagnostics, pairing token, and recent companion events."
                ) {
                    HStack(spacing: 8) {
                        Button("Copy Report") {
                            model.copyDiagnosticsToPasteboard()
                        }
                        .buttonStyle(CompanionActionButtonStyle(prominent: false))

                        Button("Open Full Window") {
                            model.isDiagnosticsPresented = true
                        }
                        .buttonStyle(CompanionActionButtonStyle(prominent: true))
                    }
                }

                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        TelemetryMetricChip(
                            label: "Daemon Socket",
                            value: USBTransportConstants.usbmuxdSocketPath
                        )
                        TelemetryMetricChip(
                            label: "Pairing Code",
                            value: model.lifecycleManager.pairingCode ?? "Standby",
                            accent: CompanionTheme.mutedBlue
                        )
                    }

                    HStack(spacing: 12) {
                        TelemetryMetricChip(
                            label: "USB Devices",
                            value: "\(model.usbTransport.discoveredUSBDevices.count) wired"
                        )
                        TelemetryMetricChip(
                            label: "Relayed Frames",
                            value: "\(model.usbTransport.totalPacketsRelayed) (\(model.usbTransport.packetRateHz) Hz)"
                        )
                    }
                }
                .padding(16)
                .floatingCard(cornerRadius: 14)

                VStack(alignment: .leading, spacing: 10) {
                    Text("Recent Events")
                        .font(.system(size: 12.5, weight: .semibold))
                        .tracking(-0.2)
                        .foregroundStyle(CompanionTheme.textSecondary)

                    VStack(spacing: 6) {
                        ForEach(model.diagnostics.prefix(10)) { entry in
                            HStack(alignment: .top, spacing: 10) {
                                Text(entry.severity.rawValue)
                                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(entry.severity.color)
                                    .frame(width: 40, alignment: .leading)

                                Text(entry.subsystem)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(CompanionTheme.textSecondary)
                                    .frame(width: 78, alignment: .leading)

                                Text(entry.message)
                                    .font(.system(size: 11.5, weight: .regular))
                                    .foregroundStyle(CompanionTheme.textPrimary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(CompanionTheme.subtleSurface)
                            )
                        }
                    }
                    .padding(12)
                    .floatingCard(cornerRadius: 14)
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, 34)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct WindowAccessibilityBridge: NSViewRepresentable {
    let title: String

    func makeNSView(context: Context) -> BridgeView {
        let view = BridgeView(frame: .zero)
        view.desiredTitle = title
        return view
    }

    func updateNSView(_ nsView: BridgeView, context: Context) {
        nsView.desiredTitle = title
        nsView.applyWindowConfiguration()
    }

    final class BridgeView: NSView {
        var desiredTitle: String = ""

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyWindowConfiguration()
            DispatchQueue.main.async { [weak self] in
                self?.applyWindowConfiguration()
            }
        }

        func applyWindowConfiguration() {
            guard let window else { return }
            window.title = desiredTitle
            window.titleVisibility = .hidden
            window.setAccessibilityTitle(desiredTitle)
            window.setAccessibilityLabel(desiredTitle)
        }
    }
}
