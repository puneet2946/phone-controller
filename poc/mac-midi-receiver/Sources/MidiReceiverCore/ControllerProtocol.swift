import Foundation

/// Discrete edge-triggered racing actions shared across iOS, server, and MIDI bridges.
public enum ControllerAction: String, Codable, CaseIterable, Sendable {
    case gearUp
    case gearDown
    case drs
    case pause
}

/// Normalized continuous driving controls.
public struct ControlsSnapshot: Equatable, Codable, Sendable {
    public let steering: Double
    public let throttle: Double
    public let brake: Double

    public static let neutral = ControlsSnapshot(steering: 0, throttle: 0, brake: 0)

    public init(steering: Double, throttle: Double, brake: Double) {
        self.steering = Self.clamp(steering, min: -1.0, max: 1.0)
        self.throttle = Self.clamp(throttle, min: 0.0, max: 1.0)
        self.brake = Self.clamp(brake, min: 0.0, max: 1.0)
    }

    public var isValid: Bool {
        steering.isFinite
            && throttle.isFinite
            && brake.isFinite
            && (-1.0...1.0).contains(steering)
            && (0.0...1.0).contains(throttle)
            && (0.0...1.0).contains(brake)
    }

    private static func clamp(_ value: Double, min lower: Double, max upper: Double) -> Double {
        guard value.isFinite else { return 0 }
        return Swift.min(upper, Swift.max(lower, value))
    }
}

/// Canonical MIDI channel, CC numbers, and note mappings for PhoneController.
public enum ControllerMidiMapping {
    public static let channel: UInt8 = 0
    public static let throttleCC: UInt8 = 20
    public static let brakeCC: UInt8 = 21

    public static func note(for action: ControllerAction) -> UInt8 {
        switch action {
        case .gearUp: return 60
        case .gearDown: return 61
        case .drs: return 62
        case .pause: return 63
        }
    }

    public static func controlValue7Bit(_ normalized: Double) -> UInt8 {
        let clamped = max(0.0, min(1.0, normalized.isFinite ? normalized : 0.0))
        return UInt8((clamped * 127.0).rounded())
    }
}

/// Wire protocol version matching `@pc/shared` `PROTOCOL_VERSION`.
public enum ControllerProtocolConstants {
    public static let version = 1
}

// MARK: - Typed WebSocket Wire Messages

public enum ClientWireMessage: Encodable, Sendable {
    case hello(protocolVersion: Int = ControllerProtocolConstants.version)
    case pair(pairingCode: String)
    case resume(sessionToken: String)
    case controls(sequence: Int, state: ControlsSnapshot)
    case action(actionId: String, action: ControllerAction)

    private enum CodingKeys: String, CodingKey {
        case type
        case protocolVersion
        case pairingCode
        case sessionToken
        case sequence
        case state
        case actionId
        case action
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .hello(protocolVersion):
            try container.encode("hello", forKey: .type)
            try container.encode(protocolVersion, forKey: .protocolVersion)
        case let .pair(pairingCode):
            try container.encode("pair", forKey: .type)
            try container.encode(pairingCode, forKey: .pairingCode)
        case let .resume(sessionToken):
            try container.encode("resume", forKey: .type)
            try container.encode(sessionToken, forKey: .sessionToken)
        case let .controls(sequence, state):
            try container.encode("controls", forKey: .type)
            try container.encode(sequence, forKey: .sequence)
            try container.encode(state, forKey: .state)
        case let .action(actionId, action):
            try container.encode("action", forKey: .type)
            try container.encode(actionId, forKey: .actionId)
            try container.encode(action, forKey: .action)
        }
    }
}

public enum ServerWireMessage: Decodable, Equatable, Sendable {
    case helloResult(accepted: Bool, protocolVersion: Int?, reason: String?)
    case pairResult(accepted: Bool, sessionToken: String?, reason: String?)
    case resumeResult(accepted: Bool, reason: String?)
    case status(connected: Bool, message: String)
    case error(code: String, message: String)

    private enum CodingKeys: String, CodingKey {
        case type
        case accepted
        case protocolVersion
        case sessionToken
        case reason
        case connected
        case message
        case code
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)

        switch type {
        case "helloResult":
            self = .helloResult(
                accepted: try container.decode(Bool.self, forKey: .accepted),
                protocolVersion: try container.decodeIfPresent(Int.self, forKey: .protocolVersion),
                reason: try container.decodeIfPresent(String.self, forKey: .reason)
            )
        case "pairResult":
            self = .pairResult(
                accepted: try container.decode(Bool.self, forKey: .accepted),
                sessionToken: try container.decodeIfPresent(String.self, forKey: .sessionToken),
                reason: try container.decodeIfPresent(String.self, forKey: .reason)
            )
        case "resumeResult":
            self = .resumeResult(
                accepted: try container.decode(Bool.self, forKey: .accepted),
                reason: try container.decodeIfPresent(String.self, forKey: .reason)
            )
        case "status":
            self = .status(
                connected: try container.decode(Bool.self, forKey: .connected),
                message: try container.decode(String.self, forKey: .message)
            )
        case "error":
            self = .error(
                code: try container.decode(String.self, forKey: .code),
                message: try container.decode(String.self, forKey: .message)
            )
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: container,
                debugDescription: "Unknown server message type: \(type)"
            )
        }
    }
}
