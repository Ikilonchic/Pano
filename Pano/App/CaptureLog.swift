import UIKit
import CoreMotion

struct CaptureLog {
    private(set) var motion = CSVTable(header: ["t", "yawRate", "yaw", "gx", "gy", "gz", "wx", "wy", "wz"])
    private(set) var frames: [[String: String]] = []
    private var startTimestamp: TimeInterval?

    mutating func record(_ sample: MotionSample) {
        let start = startTimestamp ?? sample.timestamp
        startTimestamp = start
        let g = sample.gravity, w = sample.rotationRate
        motion.append([CSVTable.number(sample.timestamp - start, digits: 4), CSVTable.number(sample.yawRate, digits: 5),
                       CSVTable.number(sample.yaw, digits: 5)]
                      + [g.x, g.y, g.z, w.x, w.y, w.z].map { CSVTable.number($0, digits: 4) })
    }

    mutating func recordFrame(_ frame: CapturedCameraFrame, index: Int, yaw: Double?, autoCapture: Bool) {
        var entry = frame.info
        entry["index"] = "\(index)"
        entry["focalPx"] = CSVTable.number(frame.focalLength, digits: 2)
        entry["yawRad"] = CSVTable.number(yaw, digits: 6)
        entry["captureMode"] = autoCapture ? "auto" : "manual"
        frames.append(entry)
    }

    func metadata(frameCount: Int, sweepDegrees: Int, settings: SettingsValues) -> CaptureMetadata {
        CaptureMetadata(
            deviceModel: Self.deviceModel,
            systemVersion: UIDevice.current.systemVersion,
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            frameCount: frameCount,
            sweepDegrees: sweepDegrees,
            settings: CaptureMetadata.Settings(overlap: settings.overlap, maxFrames: settings.maxFrames,
                                               fullHD: settings.resolution != .hd720,
                                               resolution: settings.resolution.rawValue, autoCapture: settings.autoCapture,
                                               smoothingLength: settings.smoothingLength, stitch: settings.stitch),
            frames: frames)
    }

    /// Hardware model identifier, e.g. "iPhone15,2".
    private static var deviceModel: String {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
