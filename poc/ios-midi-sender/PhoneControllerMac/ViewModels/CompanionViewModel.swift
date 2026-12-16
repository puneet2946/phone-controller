import AppKit
import Foundation
import Observation

/// Observable state container for PhoneControllerMac.
/// Coordinates connection state presentation (Phase 2), internal engine lifecycle management (Phase 3),
/// and native `usbmuxd` USB-C transport orchestration (Phase 4).
@MainActor
@Observable
final class CompanionViewModel {
    private static let maxDiagnosticEntries = 100

    var settings: CompanionSettings
    var diagnostics: [DiagnosticEntry]

    var isDiagnosticsPresented: Bool = false
    var activePreset: PreviewConnectionPreset

    let lifecycleManager: ProcessLifecycleManager
    let usbTransport: USBTransportCoordinator
    let manageProcesses: Bool
    let transportPolicy: TransportPolicy = .usbCOnly
    let midiEndpointName: String = "PhoneController"

    private var previewConnectionState: ConnectionState = .disconnected
    private var isPreviewOverride: Bool = false
    private var previewEngineStatus: EngineStatus = .standby
    private var previewMidiState: OutputBridgeState = .ready
    private var previewKeyboardState: OutputBridgeState = .ready
    private var hasPerformedInitialEngineStart = false

    init(
        initialPreset: PreviewConnectionPreset = .disconnected,
        lifecycleManager: ProcessLifecycleManager? = nil,
        usbTransport: USBTransportCoordinator? = nil,
        manageProcesses: Bool = false
    ) {
        self.settings = CompanionSettings()
        self.diagnostics = []
        self.activePreset = initialPreset
        self.manageProcesses = manageProcesses
        self.lifecycleManager = lifecycleManager ?? ProcessLifecycleManager()
        self.usbTransport = usbTransport ?? USBTransportCoordinator()

        self.lifecycleManager.onDiagnosticEvent = { [weak self] severity, subsystem, message in
            self?.log(severity: severity, subsystem: subsystem, message: message)
        }

        self.usbTransport.onDiagnosticEvent = { [weak self] severity, subsystem, message in
            self?.log(severity: severity, subsystem: subsystem, message: message)
        }

        self.usbTransport.setGameInputForwardingEnabled(settings.keyboardOutputEnabled)

        log(
            severity: .info,
            subsystem: "Shell",
            message: "PhoneControllerMac companion initialized."
        )
        log(
            severity: .transport,
            subsystem: "Policy",
            message: "Transport locked to USB-C only. Wi-Fi fallback is disabled."
        )

        if initialPreset != .disconnected {
            applyPreviewPreset(initialPreset)
        }
    }

    // MARK: - Live Subsystem & USB Connection State

    var connectionState: ConnectionState {
        guard manageProcesses, !isPreviewOverride else {
            return previewConnectionState
        }

        switch usbTransport.phase {
        case .stopped, .listening:
            return .disconnected

        case .discovering(let device):
            return .connecting(deviceName: device.displayName, stage: .usbDiscovery)

        case .connectingTunnel(let device):
            return .connecting(deviceName: device.displayName, stage: .socketTunnel)

        case .awaitingControllerAuth(let device):
            return .connecting(deviceName: device.displayName, stage: .engineSync)

        case .connected(let device):
            return .connected(
                ConnectedDeviceTelemetry(
                    deviceName: device.displayName,
                    systemVersion: "USB ID #\(device.deviceID)",
                    connectionMedium: device.linkSpeedDescription,
                    latencyMilliseconds: usbTransport.lastLatencyMs ?? 0.5,
                    packetRateHz: usbTransport.packetRateHz,
                    sessionDurationText: Self.formatDuration(usbTransport.sessionDurationSeconds)
                )
            )

        case .trustRequired(let device):
            return .error(
                ConnectionError(
                    code: "E-USB-TRUST",
                    title: "Trust This Computer on iPhone",
                    message: "\(device.displayName) is plugged in over USB-C but has not been trusted yet.",
                    remediation: "Unlock your iPhone, tap \"Trust\" on \"Trust This Computer?\", enter your passcode, and click Retry USB."
                )
            )

        case .error(let error):
            return .error(error)
        }
    }

    var engineStatus: EngineStatus {
        guard manageProcesses else {
            return previewEngineStatus
        }

        if case .failed(let failure) = lifecycleManager.controllerServerState {
            return .fault(failure.message)
        }
        if case .failed(let failure) = lifecycleManager.midiReceiverState {
            return .fault(failure.message)
        }
        if lifecycleManager.isTransitioning
            || lifecycleManager.controllerServerState == .starting
            || lifecycleManager.midiReceiverState == .starting
        {
            return .initializing
        }
        if lifecycleManager.allEnginesRunning {
            if let pairingCode = lifecycleManager.pairingCode {
                return .running(activeSessionLabel: "Engines active · Pairing \(pairingCode)")
            }
            return .running(activeSessionLabel: "Server & MIDI receiver active")
        }
        return .standby
    }

    var midiOutputState: OutputBridgeState {
        guard settings.midiOutputEnabled else {
            return .disabled
        }
        guard manageProcesses else {
            return previewMidiState
        }

        switch lifecycleManager.midiOutputBridgeState {
        case .ready:
            if case .connected = connectionState {
                return .streaming
            }
            return .ready
        case .starting:
            return .ready
        case .failed(let reason):
            return .fault(reason)
        case .permissionRequired(let note):
            return .permissionRequired(note)
        case .idle, .stopped:
            return .ready
        }
    }

    var keyboardOutputState: OutputBridgeState {
        guard settings.keyboardOutputEnabled else {
            return .disabled
        }
        guard manageProcesses else {
            return previewKeyboardState
        }

        switch lifecycleManager.keyboardBridgeState {
        case .ready:
            if !lifecycleManager.accessibilityTrusted {
                return .permissionRequired("Accessibility authorization needed")
            }
            if case .connected = connectionState {
                return .streaming
            }
            return .ready
        case .starting:
            return .ready
        case .permissionRequired(let note):
            return .permissionRequired(note)
        case .failed(let reason):
            return .fault(reason)
        case .idle, .stopped:
            return lifecycleManager.accessibilityTrusted
                ? .ready
                : .permissionRequired("Accessibility authorization needed")
        }
    }

    var engineFootnote: String {
        guard manageProcesses else {
            return settings.autoArmEngineOnConnect
                ? "Auto-arm enabled"
                : "Manual engine start configured"
        }

        switch (lifecycleManager.controllerServerState, lifecycleManager.midiReceiverState) {
        case (.running(let srvPID), .running(let midiPID)):
            return "Server PID \(srvPID) · MIDI PID \(midiPID)"
        case (.failed, _), (_, .failed):
            return lifecycleManager.lastError ?? "Inspect Diagnostics for error log"
        case (.starting, _), (_, .starting):
            return "Starting MIDI receiver & controller server..."
        case (.stopping, _), (_, .stopping):
            return "Stopping internal engines..."
        default:
            return settings.autoArmEngineOnConnect
                ? "Auto-start enabled · Click Start to launch"
                : "Manual start configured"
        }
    }

    var midiStatusSummary: String {
        guard settings.midiOutputEnabled else {
            return "Muted in Settings"
        }
        if manageProcesses, let telemetry = lifecycleManager.midiTelemetrySummary {
            return telemetry
        }
        switch midiOutputState {
        case .ready:
            return "Virtual port \"\(midiEndpointName)\" · Ch \(settings.midiChannel)"
        case .streaming:
            return "Streaming CC20 / CC21 · Ch \(settings.midiChannel)"
        case .disabled:
            return "Muted in Settings"
        case .permissionRequired(let note), .fault(let note):
            return note
        }
    }

    var keyboardStatusSummary: String {
        guard settings.keyboardOutputEnabled else {
            return "Muted in Settings"
        }
        switch keyboardOutputState {
        case .ready:
            return "HID key dispatch armed (Shift / DRS)"
        case .streaming:
            return "Live HID events · Accessibility ready"
        case .disabled:
            return "Muted in Settings"
        case .permissionRequired(let note), .fault(let note):
            return note
        }
    }

    var menuBarSystemImage: String {
        switch connectionState {
        case .connected:
            return "gamecontroller.fill"
        case .error:
            return "exclamationmark.triangle"
        case .disconnected, .connecting:
            return "gamecontroller"
        }
    }

    // MARK: - Process Lifecycle & USB Controls

    func startEnginesIfConfigured() async {
        guard manageProcesses, !hasPerformedInitialEngineStart else { return }
        hasPerformedInitialEngineStart = true
        usbTransport.setGameInputForwardingEnabled(settings.keyboardOutputEnabled)
        if settings.autoArmEngineOnConnect {
            await lifecycleManager.startAll()
        }
        usbTransport.start()
    }

    func requestAccessibilityPermission() {
        let trusted = PermissionsInspector.isAccessibilityTrusted(promptIfNeeded: true)
        lifecycleManager.refreshAccessibilityStatus()
        log(
            severity: trusted ? .info : .warning,
            subsystem: "Keyboard",
            message: trusted
                ? "Accessibility authorization verified for game input."
                : "Accessibility authorization requested in System Settings."
        )
        if !trusted {
            PermissionsInspector.openAccessibilitySettings()
        }
    }

    func toggleEngines() async {
        guard manageProcesses else { return }
        if lifecycleManager.hasAnyActiveProcess {
            await lifecycleManager.stopAll()
        } else {
            await lifecycleManager.startAll()
        }
    }

    func restartEngines() async {
        guard manageProcesses else { return }
        await lifecycleManager.restartAll()
    }

    func reconnectUSB() {
        isPreviewOverride = false
        usbTransport.reconnect()
    }

    // MARK: - Preview / State Inspection

    /// Transitions the Phase 2 UI shell across all four required connection states for inspection.
    func applyPreviewPreset(_ preset: PreviewConnectionPreset) {
        activePreset = preset
        isPreviewOverride = manageProcesses

        switch preset {
        case .disconnected:
            previewConnectionState = .disconnected
            previewEngineStatus = .standby
            previewMidiState = settings.midiOutputEnabled ? .ready : .disabled
            previewKeyboardState = settings.keyboardOutputEnabled ? .ready : .disabled
            if manageProcesses {
                isPreviewOverride = false
            }
            log(
                severity: .info,
                subsystem: "Connection",
                message: "State set to Disconnected — awaiting USB-C iPhone link."
            )

        case .connecting:
            previewConnectionState = .connecting(
                deviceName: "iPhone 15 Pro",
                stage: .socketTunnel
            )
            previewEngineStatus = .initializing
            previewMidiState = settings.midiOutputEnabled ? .ready : .disabled
            previewKeyboardState = settings.keyboardOutputEnabled ? .ready : .disabled
            log(
                severity: .transport,
                subsystem: "USB-C",
                message: "Negotiating wired USB-C session with iPhone 15 Pro."
            )

        case .connected:
            let telemetry = ConnectedDeviceTelemetry(
                deviceName: "iPhone 15 Pro",
                systemVersion: "iOS 18.4",
                connectionMedium: "USB-C Direct",
                latencyMilliseconds: 0.8,
                packetRateHz: 120,
                sessionDurationText: "04:18"
            )
            previewConnectionState = .connected(telemetry)
            previewEngineStatus = .running(activeSessionLabel: "120 Hz telemetry pipeline")
            previewMidiState = settings.midiOutputEnabled ? .streaming : .disabled
            previewKeyboardState = settings.keyboardOutputEnabled ? .streaming : .disabled
            log(
                severity: .transport,
                subsystem: "Connection",
                message: "Wired link active with iPhone 15 Pro (0.8 ms RTT, 120 Hz)."
            )

        case .error:
            let err = ConnectionError(
                code: "E-USB-02",
                title: "USB-C Link Interrupted",
                message: "Unable to open the wired controller channel on this iPhone.",
                remediation: "Reconnect the USB-C cable directly to your Mac and confirm \"Trust This Computer\" on iPhone."
            )
            previewConnectionState = .error(err)
            previewEngineStatus = .fault("Session halted (E-USB-02)")
            previewMidiState = settings.midiOutputEnabled ? .ready : .disabled
            previewKeyboardState = .permissionRequired("Review Accessibility & cable status")
            log(
                severity: .error,
                subsystem: "USB-C",
                message: "\(err.code): \(err.title) — \(err.message)"
            )
        }
    }

    func setMidiOutputEnabled(_ enabled: Bool) {
        settings.midiOutputEnabled = enabled
        if !manageProcesses {
            if !enabled {
                previewMidiState = .disabled
            } else if case .connected = connectionState {
                previewMidiState = .streaming
            } else {
                previewMidiState = .ready
            }
        }
        log(
            severity: .info,
            subsystem: "MIDI",
            message: enabled ? "Virtual MIDI output enabled." : "Virtual MIDI output muted."
        )
    }

    func setKeyboardOutputEnabled(_ enabled: Bool) {
        settings.keyboardOutputEnabled = enabled
        usbTransport.setGameInputForwardingEnabled(
            enabled,
            reason: enabled ? "Keyboard HID output enabled." : "Game keyboard input paused — released held keys."
        )
        if !manageProcesses {
            if !enabled {
                previewKeyboardState = .disabled
            } else if case .connected = connectionState {
                previewKeyboardState = .streaming
            } else {
                previewKeyboardState = .ready
            }
        }
        log(
            severity: .info,
            subsystem: "Keyboard",
            message: enabled ? "Keyboard HID output enabled." : "Keyboard HID output muted."
        )
    }

    func performPrimaryAction() {
        if manageProcesses && !isPreviewOverride {
            switch connectionState {
            case .disconnected, .error:
                usbTransport.reconnect()
            case .connecting, .connected:
                usbTransport.disconnectActiveController()
            }
            return
        }

        switch connectionState {
        case .disconnected:
            applyPreviewPreset(.connecting)
        case .connecting:
            applyPreviewPreset(.disconnected)
        case .connected:
            applyPreviewPreset(.disconnected)
        case .error:
            applyPreviewPreset(.connecting)
        }
    }

    func clearDiagnostics() {
        diagnostics.removeAll()
        log(severity: .info, subsystem: "Diagnostics", message: "Diagnostic log cleared.")
    }

    func formattedDiagnosticReport() -> String {
        let formatter = ISO8601DateFormatter()
        let usbSummary: String
        if usbTransport.discoveredUSBDevices.isEmpty {
            usbSummary = "None detected"
        } else {
            usbSummary = usbTransport.discoveredUSBDevices
                .map { "#\($0.deviceID) \($0.displayName) (\($0.linkSpeedDescription))" }
                .joined(separator: ", ")
        }
        let rttSummary = usbTransport.lastLatencyMs.map { String(format: "%.2f ms", $0) } ?? "N/A"

        var lines: [String] = [
            "PhoneControllerMac Diagnostics Report",
            "Status: \(connectionState.statusLabel)",
            "Transport Policy: \(transportPolicy.rawValue) (\(transportPolicy.subtitle))",
            "usbmuxd Socket: \(USBTransportConstants.usbmuxdSocketPath)",
            "iPhone Listener Endpoint: 127.0.0.1:\(USBTransportConstants.iphoneListenerPort)",
            "Local Controller Server: \(lifecycleManager.websocketListenEndpoint ?? "ws://127.0.0.1:\(USBTransportConstants.localControllerServerPort)")",
            "USB Transport Status: \(usbTransport.lastStatusNote)",
            "Discovered USB Devices: \(usbSummary)",
            "Ignored Non-USB Devices: \(usbTransport.ignoredNonUSBDevices.count)",
            "USB Relayed Packets: \(usbTransport.totalPacketsRelayed) (\(usbTransport.packetRateHz) Hz)",
            "USB Wired RTT: \(rttSummary)",
            "Pairing Code: \(lifecycleManager.pairingCode ?? "Unavailable")",
            "Engine: \(engineStatus.title) — \(engineStatus.detail)",
            "Swift MIDI Receiver: \(lifecycleManager.midiReceiverState.label)",
            "Controller Server: \(lifecycleManager.controllerServerState.label)",
            "MIDI Bridge: \(lifecycleManager.midiOutputBridgeState.shortLabel)",
            "Keyboard Bridge: \(lifecycleManager.keyboardBridgeState.shortLabel) (Accessibility: \(lifecycleManager.accessibilityTrusted ? "Granted" : "Not Granted"))",
            "MIDI Output: \(midiStatusSummary)",
            "Keyboard Output: \(keyboardStatusSummary)",
            "",
            "--- Recent Events ---"
        ]
        for entry in diagnostics {
            lines.append("[\(formatter.string(from: entry.timestamp))] [\(entry.severity.rawValue)] [\(entry.subsystem)] \(entry.message)")
        }
        if !lifecycleManager.consoleLogs.isEmpty {
            lines.append("")
            lines.append("--- Engine Console (Latest 40) ---")
            for entry in lifecycleManager.consoleLogs.prefix(40) {
                lines.append("[\(formatter.string(from: entry.timestamp))] [\(entry.stream.rawValue)] [\(entry.source)] \(entry.line)")
            }
        }
        return lines.joined(separator: "\n")
    }

    func copyDiagnosticsToPasteboard() {
        let report = formattedDiagnosticReport()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        log(severity: .info, subsystem: "Diagnostics", message: "Copied diagnostic summary to clipboard.")
    }

    func log(severity: DiagnosticSeverity, subsystem: String, message: String) {
        let entry = DiagnosticEntry(severity: severity, subsystem: subsystem, message: message)
        diagnostics.insert(entry, at: 0)
        if diagnostics.count > Self.maxDiagnosticEntries {
            diagnostics.removeLast(diagnostics.count - Self.maxDiagnosticEntries)
        }
    }

    private static func formatDuration(_ totalSeconds: Int) -> String {
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%02d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }
}
