import Foundation
import SwiftUI

/// High-level lifecycle states for the wired iPhone companion connection.
enum ConnectionState: Equatable, Sendable {
    case disconnected
    case connecting(deviceName: String, stage: HandshakeStage)
    case connected(ConnectedDeviceTelemetry)
    case error(ConnectionError)

    var statusLabel: String {
        switch self {
        case .disconnected:
            return "Disconnected"
        case .connecting:
            return "Connecting"
        case .connected:
            return "Connected"
        case .error:
            return "Attention Required"
        }
    }

    var badgeText: String {
        switch self {
        case .disconnected:
            return "DISCONNECTED"
        case .connecting:
            return "CONNECTING"
        case .connected:
            return "CONNECTED"
        case .error:
            return "ERROR"
        }
    }

    var accentColor: Color {
        switch self {
        case .disconnected:
            return CompanionTheme.neutralIndicator
        case .connecting:
            return CompanionTheme.mutedBlue
        case .connected:
            return CompanionTheme.mutedBlue
        case .error:
            return CompanionTheme.subtleError
        }
    }
}

enum HandshakeStage: Int, CaseIterable, Equatable, Sendable {
    case usbDiscovery = 0
    case socketTunnel = 1
    case engineSync = 2

    var label: String {
        switch self {
        case .usbDiscovery:
            return "USB Device"
        case .socketTunnel:
            return "Wired Tunnel"
        case .engineSync:
            return "Controller Sync"
        }
    }
}

struct ConnectedDeviceTelemetry: Equatable, Sendable {
    let deviceName: String
    let systemVersion: String
    let connectionMedium: String
    let latencyMilliseconds: Double
    let packetRateHz: Int
    let sessionDurationText: String
}

struct ConnectionError: Equatable, Sendable {
    let code: String
    let title: String
    let message: String
    let remediation: String
}

/// Transport policy enforced across the PhoneController desktop stack.
enum TransportPolicy: String, Sendable {
    case usbCOnly = "USB-C ONLY"

    var subtitle: String {
        "Direct wired link · Wi-Fi disabled"
    }
}

/// Subsystem lifecycle status for the local controller engine host (managed in Phase 3).
enum EngineStatus: Equatable, Sendable {
    case standby
    case initializing
    case running(activeSessionLabel: String)
    case fault(String)

    var title: String {
        switch self {
        case .standby:
            return "Standby"
        case .initializing:
            return "Initializing"
        case .running:
            return "Active"
        case .fault:
            return "Fault"
        }
    }

    var detail: String {
        switch self {
        case .standby:
            return "Awaiting wired iPhone session"
        case .initializing:
            return "Preparing low-latency routing"
        case .running(let label):
            return label
        case .fault(let reason):
            return reason
        }
    }

    var accentColor: Color {
        switch self {
        case .standby:
            return CompanionTheme.textSecondary
        case .initializing:
            return CompanionTheme.mutedBlue
        case .running:
            return CompanionTheme.mutedBlue
        case .fault:
            return CompanionTheme.subtleError
        }
    }
}

/// Availability state for a host output bridge (CoreMIDI virtual source or HID keyboard bridge).
enum OutputBridgeState: Equatable, Sendable {
    case ready
    case streaming
    case disabled
    case permissionRequired(String)
    case fault(String)

    var badgeText: String {
        switch self {
        case .ready:
            return "READY"
        case .streaming:
            return "ACTIVE"
        case .disabled:
            return "MUTED"
        case .permissionRequired:
            return "SETUP"
        case .fault:
            return "FAULT"
        }
    }

    var accentColor: Color {
        switch self {
        case .ready:
            return CompanionTheme.textSecondary
        case .streaming:
            return CompanionTheme.mutedBlue
        case .disabled:
            return CompanionTheme.textMuted
        case .permissionRequired:
            return CompanionTheme.subtleWarning
        case .fault:
            return CompanionTheme.subtleError
        }
    }
}

/// User-configurable preferences for the macOS companion interface.
struct CompanionSettings: Equatable, Sendable {
    var autoArmEngineOnConnect: Bool = true
    var midiOutputEnabled: Bool = true
    var midiChannel: Int = 1
    var keyboardOutputEnabled: Bool = true
    var telemetryRefreshRateHz: Int = 120
    var showVerboseDiagnostics: Bool = false
    /// Wired transport is strictly enforced and cannot fall back to Wi-Fi.
    let strictUSBOnlyEnforced: Bool = true
}

enum DiagnosticSeverity: String, CaseIterable, Sendable {
    case info = "INFO"
    case transport = "USB-C"
    case warning = "WARN"
    case error = "ERR"

    var color: Color {
        switch self {
        case .info:
            return CompanionTheme.textSecondary
        case .transport:
            return CompanionTheme.mutedBlue
        case .warning:
            return CompanionTheme.subtleWarning
        case .error:
            return CompanionTheme.subtleError
        }
    }
}

struct DiagnosticEntry: Identifiable, Equatable, Sendable {
    let id: UUID
    let timestamp: Date
    let severity: DiagnosticSeverity
    let subsystem: String
    let message: String

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        severity: DiagnosticSeverity,
        subsystem: String,
        message: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.severity = severity
        self.subsystem = subsystem
        self.message = message
    }
}

/// Presets used during Phase 2 interface verification and Diagnostics inspection.
enum PreviewConnectionPreset: String, CaseIterable, Identifiable, Sendable {
    case disconnected = "Disconnected"
    case connecting = "Connecting"
    case connected = "Connected"
    case error = "Error"

    var id: String { rawValue }
}
