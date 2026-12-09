import AppKit
import Foundation
import Observation

/// Observable state container for PhoneControllerMac.
/// Coordinates connection state presentation (Phase 2) with internal engine lifecycle management (Phase 3).
/// Note: USB-C `usbmuxd` device transport belongs to Phase 4.
@MainActor
@Observable
final class CompanionViewModel {
    private static let maxDiagnosticEntries = 100

    var connectionState: ConnectionState
    var settings: CompanionSettings
    var diagnostics: [DiagnosticEntry]

    var isDiagnosticsPresented: Bool = false
    var activePreset: PreviewConnectionPreset

    let lifecycleManager: ProcessLifecycleManager
    let manageProcesses: Bool
    let transportPolicy: TransportPolicy = .usbCOnly
    let midiEndpointName: String = "PhoneController"

    private var previewEngineStatus: EngineStatus = .standby
    private var previewMidiState: OutputBridgeState = .ready
    private var previewKeyboardState: OutputBridgeState = .ready

    init(
        initialPreset: PreviewConnectionPreset = .disconnected,
        lifecycleManager: ProcessLifecycleManager? = nil,
        manageProcesses: Bool = false
    ) {
        self.settings = CompanionSettings()
        self.connectionState = .disconnected
        self.diagnostics = []
        self.activePreset = initialPreset
        self.manageProcesses = manageProcesses
        self.lifecycleManager = lifecycleManager ?? ProcessLifecycleManager()

        self.lifecycleManager.onDiagnosticEvent = { [weak self] severity, subsystem, message in
            self?.log(severity: severity, subsystem: subsystem, message: message)
        }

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

    // MARK: - Live Subsystem State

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
        case .failed:
            return .permissionRequired("Check MIDI bridge diagnostics")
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
        case .failed:
            return .permissionRequired("Check keyboard bridge diagnostics")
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
        case .permissionRequired(let note):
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
        case .permissionRequired(let note):
            return note
        }
    }

    // MARK: - Process Lifecycle Controls

    func startEnginesIfConfigured() async {
        guard manageProcesses, settings.autoArmEngineOnConnect else { return }
        await lifecycleManager.startAll()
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

    // MARK: - Preview / State Inspection

    /// Transitions the Phase 2 UI shell across all four required connection states for inspection.
    func applyPreviewPreset(_ preset: PreviewConnectionPreset) {
        activePreset = preset
        switch preset {
        case .disconnected:
            connectionState = .disconnected
            previewEngineStatus = .standby
            previewMidiState = settings.midiOutputEnabled ? .ready : .disabled
            previewKeyboardState = settings.keyboardOutputEnabled ? .ready : .disabled
            log(
                severity: .info,
                subsystem: "Connection",
                message: "State set to Disconnected — awaiting USB-C iPhone link."
            )

        case .connecting:
            connectionState = .connecting(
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
            connectionState = .connected(telemetry)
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
            connectionState = .error(err)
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
        var lines: [String] = [
            "PhoneControllerMac Diagnostics Report",
            "Status: \(connectionState.statusLabel)",
            "Transport Policy: \(transportPolicy.rawValue) (\(transportPolicy.subtitle))",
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
}
