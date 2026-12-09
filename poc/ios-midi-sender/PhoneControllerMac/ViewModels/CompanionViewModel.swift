import AppKit
import Foundation
import Observation

/// Observable state container for the Phase 2 PhoneControllerMac shell.
/// Note: USB-C transport (`usbmuxd`) and child process management belong to Phases 3-5.
@MainActor
@Observable
final class CompanionViewModel {
    private static let maxDiagnosticEntries = 100

    var connectionState: ConnectionState
    var engineStatus: EngineStatus
    var midiOutputState: OutputBridgeState
    var keyboardOutputState: OutputBridgeState
    var settings: CompanionSettings
    var diagnostics: [DiagnosticEntry]

    var isDiagnosticsPresented: Bool = false
    var activePreset: PreviewConnectionPreset

    let transportPolicy: TransportPolicy = .usbCOnly
    let midiEndpointName: String = "PhoneController"

    init(initialPreset: PreviewConnectionPreset = .disconnected) {
        self.settings = CompanionSettings()
        self.connectionState = .disconnected
        self.engineStatus = .standby
        self.midiOutputState = .ready
        self.keyboardOutputState = .ready
        self.diagnostics = []
        self.activePreset = initialPreset

        log(
            severity: .info,
            subsystem: "Shell",
            message: "PhoneControllerMac companion interface initialized (Phase 2 UI shell)."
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

    var midiStatusSummary: String {
        guard settings.midiOutputEnabled else {
            return "Muted in Settings"
        }
        switch midiOutputState {
        case .ready:
            return "Virtual port \"\(midiEndpointName)\" · Ch \(settings.midiChannel)"
        case .streaming:
            return "Streaming CC1 / CC11 / CC12 · Ch \(settings.midiChannel)"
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

    /// Transitions the Phase 2 UI shell across all four required connection states for inspection.
    func applyPreviewPreset(_ preset: PreviewConnectionPreset) {
        activePreset = preset
        switch preset {
        case .disconnected:
            connectionState = .disconnected
            engineStatus = .standby
            midiOutputState = settings.midiOutputEnabled ? .ready : .disabled
            keyboardOutputState = settings.keyboardOutputEnabled ? .ready : .disabled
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
            engineStatus = .initializing
            midiOutputState = settings.midiOutputEnabled ? .ready : .disabled
            keyboardOutputState = settings.keyboardOutputEnabled ? .ready : .disabled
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
            engineStatus = .running(activeSessionLabel: "120 Hz telemetry pipeline")
            midiOutputState = settings.midiOutputEnabled ? .streaming : .disabled
            keyboardOutputState = settings.keyboardOutputEnabled ? .streaming : .disabled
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
            engineStatus = .fault("Session halted (E-USB-02)")
            midiOutputState = settings.midiOutputEnabled ? .ready : .disabled
            keyboardOutputState = .permissionRequired("Review Accessibility & cable status")
            log(
                severity: .error,
                subsystem: "USB-C",
                message: "\(err.code): \(err.title) — \(err.message)"
            )
        }
    }

    func setMidiOutputEnabled(_ enabled: Bool) {
        settings.midiOutputEnabled = enabled
        if !enabled {
            midiOutputState = .disabled
        } else if case .connected = connectionState {
            midiOutputState = .streaming
        } else {
            midiOutputState = .ready
        }
        log(
            severity: .info,
            subsystem: "MIDI",
            message: enabled ? "Virtual MIDI output enabled." : "Virtual MIDI output muted."
        )
    }

    func setKeyboardOutputEnabled(_ enabled: Bool) {
        settings.keyboardOutputEnabled = enabled
        if !enabled {
            keyboardOutputState = .disabled
        } else if case .connected = connectionState {
            keyboardOutputState = .streaming
        } else {
            keyboardOutputState = .ready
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
            "MIDI Output: \(midiStatusSummary)",
            "Keyboard Output: \(keyboardStatusSummary)",
            "",
            "--- Recent Events ---"
        ]
        for entry in diagnostics {
            lines.append("[\(formatter.string(from: entry.timestamp))] [\(entry.severity.rawValue)] [\(entry.subsystem)] \(entry.message)")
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
