import CoreMotion
import Foundation
import MidiReceiverCore

@MainActor
final class TiltSteeringManager {
    private let motionManager = CMMotionManager()
    private var processor = TiltSteeringProcessor()

    var isAvailable: Bool {
        motionManager.isDeviceMotionAvailable
    }

    func start(onSteering: @escaping @MainActor (Double) -> Void) {
        guard motionManager.isDeviceMotionAvailable else {
            return
        }

        processor.reset()
        motionManager.deviceMotionUpdateInterval = 1.0 / 60.0
        motionManager.startDeviceMotionUpdates(
            using: .xArbitraryZVertical,
            to: .main
        ) { [weak self] motion, error in
            guard let motion, error == nil else { return }
            let pitch = motion.attitude.pitch
            MainActor.assumeIsolated {
                guard let self else { return }
                let steering = self.processor.process(pitchRadians: pitch)
                onSteering(steering)
            }
        }
    }

    func recalibrate() {
        processor.recalibrate()
    }

    func stop() {
        motionManager.stopDeviceMotionUpdates()
        processor.reset()
    }
}
