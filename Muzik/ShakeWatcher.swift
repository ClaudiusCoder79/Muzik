import CoreMotion
import Foundation

/// Notices when the phone is shaken, even with the screen locked, as long as Muzik is playing.
@MainActor
final class ShakeWatcher {
    private let motion = CMMotionManager()
    private var hits: [Date] = []

    func start(_ onShake: @escaping @MainActor () -> Void) {
        guard motion.isAccelerometerAvailable, !motion.isAccelerometerActive else { return }
        hits = []
        motion.accelerometerUpdateInterval = 0.1
        motion.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
            guard let force = data?.acceleration else { return }
            let strength = (force.x * force.x + force.y * force.y + force.z * force.z).squareRoot()
            // Lying still is 1. A bump gives one peak, a shake gives several.
            guard strength > 2 else { return }
            Task { @MainActor [weak self] in
                guard let self, self.motion.isAccelerometerActive else { return }
                self.hits = self.hits.filter { $0.timeIntervalSinceNow > -1.5 } + [Date()]
                if self.hits.count >= 3 {
                    self.stop()
                    onShake()
                }
            }
        }
    }

    func stop() {
        if motion.isAccelerometerActive { motion.stopAccelerometerUpdates() }
        hits = []
    }
}
