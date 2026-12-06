import CoreMotion

/// `yawRate` (rad/s) and `yaw` (radians) are about the world vertical; raw vectors are kept for the log.
nonisolated struct MotionSample: Sendable {
    let timestamp: TimeInterval
    let yawRate: Double
    let yaw: Double
    let gravity: CMAcceleration
    let rotationRate: CMRotationRate
}

final class MotionTracker {

    static let updateInterval = 1.0 / 60
    /// Gap between samples, seconds, after which integration restarts (app was in background or updates
    /// paused); otherwise a single sample would make the angle jump.
    private static let maxIntegrationGap = 0.1

    var onSample: ((MotionSample) -> Void)?
    /// Radians.
    private(set) var yaw = 0.0

    private let manager = CMMotionManager()
    private var lastTimestamp: TimeInterval?

    var isAvailable: Bool { manager.isDeviceMotionAvailable }

    func start() {
        guard isAvailable, !manager.isDeviceMotionActive else { return }
        lastTimestamp = nil
        manager.deviceMotionUpdateInterval = Self.updateInterval
        manager.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let data else { return }
            MainActor.assumeIsolated { self?.handle(data) }
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
        lastTimestamp = nil
    }

    /// Yaw rate about the world vertical: angular velocity projected onto the anti-gravity direction
    /// (both vectors in device coordinates).
    private func handle(_ data: CMDeviceMotion) {
        let g = data.gravity
        let w = data.rotationRate
        let gNorm = (g.x * g.x + g.y * g.y + g.z * g.z).squareRoot()
        guard gNorm > 0.1 else { return }
        let yawRate = -(w.x * g.x + w.y * g.y + w.z * g.z) / gNorm
        if let last = lastTimestamp {
            let dt = data.timestamp - last
            if dt > 0 && dt <= Self.maxIntegrationGap { yaw += yawRate * dt }
        }
        lastTimestamp = data.timestamp
        onSample?(MotionSample(timestamp: data.timestamp, yawRate: yawRate, yaw: yaw,
                               gravity: g, rotationRate: w))
    }
}

/// Phone tilt relative to gravity in portrait orientation. Panning about the vertical doesn't change it,
/// so the difference from the first frame shows only the deviation from level.
nonisolated struct DeviceTilt: Equatable, Sendable {
    /// Radians; positive when the camera looks above the horizon.
    var pitch: Double
    /// Roll about the optical axis, radians; positive when the phone turns clockwise.
    var roll: Double

    init(pitch: Double, roll: Double) {
        self.pitch = pitch
        self.roll = roll
    }

    /// `g` is gravity in device coordinates (x right, y up, z out of the screen towards the user).
    init(gravity g: CMAcceleration) {
        let norm = max((g.x * g.x + g.y * g.y + g.z * g.z).squareRoot(), 1e-9)
        pitch = asin(min(max(g.z / norm, -1), 1))
        roll = atan2(g.x, -g.y)
    }

    /// Deviation from `reference`, with roll wrapped to (−π, π].
    func deviation(from reference: DeviceTilt) -> DeviceTilt {
        var roll = self.roll - reference.roll
        if roll > .pi { roll -= 2 * .pi } else if roll <= -.pi { roll += 2 * .pi }
        return DeviceTilt(pitch: pitch - reference.pitch, roll: roll)
    }
}
