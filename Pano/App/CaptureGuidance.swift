import CoreMotion

/// Why a frame can't be taken now; blocks the shutter in both auto and manual mode.
nonisolated enum CaptureIssue: Equatable, Sendable {
    /// Tilted from true vertical: frames rotate and drift on the cylinder and the panorama skews.
    case tilted
    /// Tilt changed relative to the first frame.
    case offLevel
    case tooFast
    /// Overlap with the previous frame would be too small.
    case tooFar
    case wrongDirection
}

/// Capture guidance for one panorama: from gyro samples and the frames taken so far it decides what
/// the screen shows (level line, turn target, warnings) and when the next frame is due.
/// Pure maths with no camera or UI access; the thresholds are quoted in the thesis.
nonisolated struct CaptureGuidance: Sendable {

    /// Angular speed (rad/s) above which no frame is taken at any exposure.
    static let maxRotationSpeed = 0.9
    /// Max motion blur during the exposure, frame pixels: |ω|·f·t.
    static let maxBlurPixels = 4.0
    /// Pitch or roll from true vertical at which capture waits; `tiltRecovery` adds hysteresis.
    static let tiltTolerance = 4 * Double.pi / 180
    static let tiltRecovery = 3 * Double.pi / 180
    /// Pitch or roll deviation from the first frame's level at which capture waits;
    /// recovery has a small hysteresis so the warning doesn't flicker.
    static let levelTolerance = 4 * Double.pi / 180
    static let levelRecovery = 3 * Double.pi / 180
    /// Minimum overlap with the previous frame, as a fraction of the frame.
    static let minOverlap = 0.2
    /// Backward rotation from the last frame beyond which the direction counts as wrong.
    static let reverseTolerance = 3 * Double.pi / 180
    /// A manual shot is taken only after turning at least this fraction of the step.
    static let minManualTurn = 0.25
    /// Cap on the parallax factor by which the auto-capture step is reduced.
    static let maxParallaxScale = 2.5
    /// Parallax factor above which the rotate-around-the-camera hint is shown.
    static let closeRangeScale = 1.3
    /// Rotation from the last frame (3°) that determines the direction, so hand jitter doesn't flip the hint.
    static let turnDirectionThreshold = 3 * Double.pi / 180

    /// The first frame is the reference for level, sweep, field of view and exposure.
    struct FirstFrame: Sendable {
        /// nil without a gyroscope.
        let tilt: DeviceTilt?
        let yaw: Double?
        /// In frame pixels.
        let focalLength: Double
        let width: Int
        let height: Int
        /// Locked for the whole capture, seconds.
        let exposureSeconds: Double?

        /// Horizontal field of view of the portrait frame, radians.
        var fieldOfView: Double { 2 * atan(Double(width) / 2 / focalLength) }
    }

    private(set) var firstFrame: FirstFrame?
    /// Deviation from the first frame's level, or from true level before the first frame;
    /// nil while there is nothing to show.
    private(set) var levelDeviation: DeviceTilt?
    private(set) var issue: CaptureIssue?
    private(set) var sweptDegrees = 0
    /// 0 right after a shot, 1 when the next one is due.
    private(set) var nextShotProgress: Double = 0
    /// +1 turning right, −1 left.
    private(set) var turnSign: Double = 1
    private(set) var turnDirectionKnown = false
    /// Close scene: the image shifts noticeably more than the phone rotates (parallax).
    private(set) var closeRange = false

    private var lastShotYaw: Double?
    /// Sign of the ψ change from the first to the second frame: capture direction.
    private var turnDirection: Double?
    /// Ratio of the measured image shift between frames to the gyro prediction (from live stitching).
    private var parallaxScale = 1.0
    private var offLevel = false

    /// Tilt from true vertical with hysteresis; it outlives a capture, so the caller keeps the flag.
    static func isTilted(_ tilt: DeviceTilt, wasTilted: Bool) -> Bool {
        let worst = max(abs(tilt.pitch), abs(tilt.roll))
        return wasTilted ? worst > tiltRecovery : worst > tiltTolerance
    }

    // MARK: - Motion

    /// Outside a capture. `ready` is false while the camera screen can't start one (e.g. processing).
    mutating func updateBeforeCapture(tilt: DeviceTilt, tilted: Bool, ready: Bool) {
        // The line shows true level so the phone can be levelled before starting.
        levelDeviation = ready ? tilt : nil
        issue = ready && tilted ? .tilted : nil
    }

    /// During a capture. `overlap` is the configured frame overlap; `awaitingFirstShot` is true while
    /// the first frame waits for a valid position. Returns true when the next automatic frame is due.
    mutating func update(_ sample: MotionSample, tilt: DeviceTilt, tilted: Bool, overlap: Double,
                         autoCapture: Bool, awaitingFirstShot: Bool) -> Bool {
        if let reference = firstFrame?.tilt {
            let deviation = tilt.deviation(from: reference)
            levelDeviation = deviation
            let worst = max(abs(deviation.pitch), abs(deviation.roll))
            offLevel = offLevel ? worst > Self.levelRecovery : worst > Self.levelTolerance
        } else {
            levelDeviation = tilt
        }
        if let first = firstFrame?.yaw {
            sweptDegrees = Int(abs(sample.yaw - first) * 180 / .pi)
        }

        var shotDue = false
        var tooFar = false, wrongDirection = false
        if let lastShot = lastShotYaw, let step = stepAngle(overlap: overlap), let fov = firstFrame?.fieldOfView {
            let delta = sample.yaw - lastShot
            if let direction = turnDirection {
                // Direction is fixed by the second frame: the arrow doesn't flip when turning back.
                turnSign = direction < 0 ? 1 : -1
                turnDirectionKnown = true
                let forward = delta * direction
                wrongDirection = forward < -Self.reverseTolerance
                nextShotProgress = min(1, max(0, forward) / step)
            } else {
                if abs(delta) > Self.turnDirectionThreshold {
                    turnSign = delta < 0 ? 1 : -1
                    turnDirectionKnown = true
                }
                nextShotProgress = min(1, abs(delta) / step)
            }
            // Overlap with the previous frame if shot now: 1 − k·|Δψ|/φ.
            tooFar = !wrongDirection && 1 - parallaxScale * abs(delta) / fov < Self.minOverlap
            shotDue = nextShotProgress >= 1
        }
        let rate = sample.rotationRate
        let speed = (rate.x * rate.x + rate.y * rate.y + rate.z * rate.z).squareRoot()
        // The blur limit applies when a shot is due (always in manual mode).
        let tooFast = speed > Self.maxRotationSpeed
            || (speed > blurSpeedLimit && (!autoCapture || shotDue || awaitingFirstShot))

        issue = tilted ? .tilted
            : offLevel ? .offLevel
            : wrongDirection ? .wrongDirection
            : tooFar ? .tooFar
            : tooFast ? .tooFast
            : nil
        return shotDue
    }

    // MARK: - Frames

    /// `shotYaw` is the yaw the next step is measured from: the frame's own, or the tracker's current
    /// value when the frame has none.
    mutating func recordFirstFrame(_ frame: FirstFrame, shotYaw: Double) {
        firstFrame = frame
        levelDeviation = frame.tilt.map { _ in DeviceTilt(pitch: 0, roll: 0) }
        lastShotYaw = shotYaw
        nextShotProgress = 0
    }

    /// Every frame after the first; the second one fixes the capture direction.
    mutating func recordFrame(isSecond: Bool, yaw: Double?, shotYaw: Double) {
        if isSecond, let first = firstFrame?.yaw, let second = yaw, second != first {
            turnDirection = second > first ? 1 : -1
        }
        lastShotYaw = shotYaw
        nextShotProgress = 0
    }

    /// `scale` is the parallax factor measured by live stitching.
    mutating func setMeasuredParallax(_ scale: Double) {
        parallaxScale = min(max(scale, 1), Self.maxParallaxScale)
        closeRange = parallaxScale > Self.closeRangeScale
    }

    /// A manual shot this close to the previous one would add almost nothing new.
    func isManualTurnTooSmall(currentYaw: Double, overlap: Double) -> Bool {
        guard let lastShot = lastShotYaw, let step = stepAngle(overlap: overlap) else { return false }
        return abs(currentYaw - lastShot) < Self.minManualTurn * step
    }

    // MARK: - Geometry

    /// Angle between shots: (1 − overlap) · horizontal FOV of the portrait frame, divided by the measured
    /// parallax factor so the overlap in the image stays as configured.
    private func stepAngle(overlap: Double) -> Double? {
        firstFrame.map { $0.fieldOfView * (1 - overlap) / parallaxScale }
    }

    /// Rotation speed at which blur during the exposure equals `maxBlurPixels`.
    private var blurSpeedLimit: Double {
        guard let frame = firstFrame, let exposure = frame.exposureSeconds, exposure > 0 else {
            return Self.maxRotationSpeed
        }
        return min(Self.maxRotationSpeed, Self.maxBlurPixels / (frame.focalLength * exposure))
    }
}
