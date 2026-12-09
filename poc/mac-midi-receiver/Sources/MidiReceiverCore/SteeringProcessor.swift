import Foundation

/// Tuning parameters for converting phone tilt pitch (radians) into normalized steering (-1...1).
public struct TiltSteeringConfig: Equatable, Sendable {
    /// Angular deadzone around the calibrated neutral angle (radians).
    public var deadzoneRadians: Double
    /// Angle beyond deadzone that maps to full steering lock (radians).
    public var fullLockRadians: Double
    /// Exponential moving average smoothing factor in (0...1]; 1.0 disables smoothing.
    public var smoothingAlpha: Double

    public static let `default` = TiltSteeringConfig(
        deadzoneRadians: 0.018,
        fullLockRadians: 0.30,
        smoothingAlpha: 0.72
    )

    public init(
        deadzoneRadians: Double = 0.018,
        fullLockRadians: Double = 0.30,
        smoothingAlpha: Double = 0.72
    ) {
        self.deadzoneRadians = max(0, deadzoneRadians)
        self.fullLockRadians = max(0.01, fullLockRadians)
        self.smoothingAlpha = min(1.0, max(0.01, smoothingAlpha))
    }
}

/// Stateful, pure-Swift tilt-steering processor suitable for unit testing without CoreMotion.
public struct TiltSteeringProcessor: Sendable {
    public var config: TiltSteeringConfig
    public private(set) var baselineRadians: Double?
    public private(set) var filteredSteering: Double = 0.0

    public init(config: TiltSteeringConfig = .default) {
        self.config = config
    }

    public mutating func reset() {
        baselineRadians = nil
        filteredSteering = 0.0
    }

    public mutating func recalibrate() {
        baselineRadians = nil
    }

    /// Processes a raw pitch sample (radians) and returns normalized steering in -1.0...1.0.
    /// The first sample after init/recalibrate captures the baseline neutral angle and returns 0.0.
    public mutating func process(pitchRadians: Double) -> Double {
        guard pitchRadians.isFinite else { return filteredSteering }

        guard let baseline = baselineRadians else {
            baselineRadians = pitchRadians
            filteredSteering = 0.0
            return 0.0
        }

        // Wrap angle difference across +/- pi so orientation wrap-around never jumps.
        let difference = atan2(
            sin(pitchRadians - baseline),
            cos(pitchRadians - baseline)
        )

        let magnitude = abs(difference)
        let adjusted: Double
        if magnitude > config.deadzoneRadians {
            adjusted = (magnitude - config.deadzoneRadians) * (difference < 0 ? -1.0 : 1.0)
        } else {
            adjusted = 0.0
        }

        let target = min(1.0, max(-1.0, adjusted / config.fullLockRadians))
        filteredSteering += (target - filteredSteering) * config.smoothingAlpha
        return filteredSteering
    }
}
