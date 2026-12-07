// Loaders of the photo sets the model is checked on: open sets with a reference turn angle (PASSTA,
// Mendeley, TUM RGB-D), ordered photos without a reference (OpenPano and any folder) and projects exported
// from the app. The sets are not part of the repository: Tools/fetch-datasets.sh downloads the public ones
// into Datasets/.
//
// Shared by the tests (PanoTests) and the bench (Tools/RealBench).

import Foundation
import simd
#if canImport(Pano)
@testable import Pano
#endif

/// Where the photo sets live: Datasets/ in the repository root, found from this file's path.
enum DatasetFolder {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Datasets")

    static func path(_ relative: String) -> String { root.appendingPathComponent(relative).path }

    static func exists(_ relative: String) -> Bool { FileManager.default.fileExists(atPath: path(relative)) }
}

/// Undistortion (Brown–Conrady model: k1, k2, k3 radial, p1, p2 tangential). With `recentre` the result
/// has its principal point at the frame centre and one focal length fx on both axes, as the pipeline assumes.
func undistort(_ img: RGBAImage, fx: Float, fy: Float, cx: Float, cy: Float, k1: Float, k2: Float, p1: Float, p2: Float,
               k3: Float = 0, recentre: Bool = false) -> RGBAImage {
    let w = img.width, h = img.height
    let outCx = recentre ? Float(w - 1) / 2 : cx, outCy = recentre ? Float(h - 1) / 2 : cy, outFy = recentre ? fx : fy
    var out = [UInt8](repeating: 0, count: w * h * 4)
    for y in 0..<h {
        for x in 0..<w {
            let xn = (Float(x) - outCx) / fx, yn = (Float(y) - outCy) / outFy
            let r2 = xn * xn + yn * yn
            let radial = 1 + k1 * r2 + k2 * r2 * r2 + k3 * r2 * r2 * r2
            let xd = xn * radial + 2 * p1 * xn * yn + p2 * (r2 + 2 * xn * xn)
            let yd = yn * radial + p1 * (r2 + 2 * yn * yn) + 2 * p2 * xn * yn
            let sx = xd * fx + cx, sy = yd * fy + cy
            let o = (y * w + x) * 4
            guard sx >= 0, sy >= 0, sx <= Float(w - 1), sy <= Float(h - 1) else { continue }
            let x0 = Int(sx), y0 = Int(sy), x1 = min(x0 + 1, w - 1), y1 = min(y0 + 1, h - 1)
            let tx = sx - Float(x0), ty = sy - Float(y0)
            for c in 0..<3 {
                let a = Float(img.pixels[(y0 * w + x0) * 4 + c]), b = Float(img.pixels[(y0 * w + x1) * 4 + c])
                let d = Float(img.pixels[(y1 * w + x0) * 4 + c]), e = Float(img.pixels[(y1 * w + x1) * 4 + c])
                out[o + c] = UInt8(min(max((a + (b - a) * tx) * (1 - ty) + (d + (e - d) * tx) * ty + 0.5, 0), 255))
            }
            out[o + 3] = 255
        }
    }
    return RGBAImage(width: w, height: h, pixels: out)
}


/// Longer frame side the bench works at (the app's default capture size).
let benchMaxSide = 1280
/// PASSTA sequences start at every second image within one step, giving several sequences per set.
let passtaStartStride = 2

struct BenchSequence {
    let name: String
    var frames: [CapturedFrame]
    /// Reference angles between adjacent frames (rad), if known.
    let referenceAngles: [Double]?
    let referenceLabel: String
}

/// Downscale so the longer side is ≤ maxSide (the app uses 1280 px iPhone frames).
func fit(_ img: RGBAImage, maxSide: Int) -> (RGBAImage, Float) {
    var im = img, s: Float = 1
    while max(im.width, im.height) > maxSide { im = ImageOps.halfSize(im); s *= 0.5 }
    for i in 0..<(im.width * im.height) { im.pixels[i * 4 + 3] = 255 }
    return (im, s)
}

func loadPASSTA(_ dir: String, fx: Float, dist: [Float], step: Int, count: Int, start: Int) -> BenchSequence {
    var frames: [CapturedFrame] = []
    for k in 0..<count {
        let idx = start + k * step + 1
        let exts = ["jpg", "bmp", "png"]
        guard let path = exts.map({ String(format: "%@/img%02d.%@", dir, idx, $0) }).first(where: { FileManager.default.fileExists(atPath: $0) }),
              let raw = try? ImageFile.read(URL(fileURLWithPath: path)) else { break }
        let und = dist.allSatisfy({ $0 == 0 }) ? raw
            : undistort(raw, fx: fx, fy: fx, cx: Float(raw.width) / 2, cy: Float(raw.height) / 2, k1: dist[0], k2: dist[1], p1: dist[2], p2: dist[3])
        let (img, s) = fit(und, maxSide: benchMaxSide)
        // Turn angle is known from the panoramic head: 5° between adjacent shots.
        let yaw = -Double(k * step) * 5 * .pi / 180
        frames.append(CapturedFrame(image: img, focalLength: fx * s, yaw: yaw))
    }
    let ref = [Double](repeating: Double(step) * 5 * .pi / 180, count: max(0, frames.count - 1))
    return BenchSequence(name: "\((dir as NSString).lastPathComponent)#\(start)", frames: frames, referenceAngles: ref,
                    referenceLabel: "panoramic head, \(step * 5)°")
}

func loadMendeley(_ dir: String, step: Int, count: Int, start: Int) -> BenchSequence {
    let text = (try? String(contentsOfFile: dir + "/cameras.sfm", encoding: .utf8)) ?? ""
    let lines = text.split(separator: "\n").map(String.init).dropFirst()
    var entries: [(String, [Double])] = []
    for l in lines {
        let parts = l.split(separator: " ").map(String.init)
        guard parts.count >= 17 else { continue }
        // 9 rotation values, then translation and intrinsics; a row with an unreadable number is skipped.
        let values = parts[1...16].compactMap { Double($0) }
        guard values.count == 16 else { continue }
        entries.append((parts[0].replacingOccurrences(of: "\"", with: ""), values))
    }
    var frames: [CapturedFrame] = []
    var rots: [[Double]] = []
    for k in 0..<count {
        let i = start + k * step
        guard i < entries.count, let raw = try? ImageFile.read(URL(fileURLWithPath: dir + "/" + entries[i].0)) else { break }
        let v = entries[i].1
        let (img, s) = fit(raw, maxSide: benchMaxSide)
        rots.append(Array(v[0..<9]))
        frames.append(CapturedFrame(image: img, focalLength: Float(v[12]) * s, yaw: nil))
    }
    // Angle between frames from IMU poses: angle of the relative rotation R_rel = R₂·R₁ᵀ.
    var ref: [Double] = []
    for k in 1..<max(1, rots.count) {
        let a = rots[k - 1], b = rots[k]
        var tr = 0.0
        for r in 0..<3 { for c in 0..<3 { tr += b[r * 3 + c] * a[r * 3 + c] } }
        ref.append(acos(max(-1, min(1, (tr - 1) / 2))))
    }
    return BenchSequence(name: "\((dir as NSString).lastPathComponent)#\(start)", frames: frames, referenceAngles: ref,
                    referenceLabel: "IMU and servo")
}

func loadProject(_ dir: String) -> BenchSequence? {
    let directory = URL(fileURLWithPath: dir)
    guard let data = try? Data(contentsOf: directory.appendingPathComponent("project.json")),
          let project = try? ProjectStore.makeDecoder().decode(PanoProject.self, from: data) else { return nil }
    let frames = project.frames.compactMap { record -> CapturedFrame? in
        let url = directory.appendingPathComponent("frames").appendingPathComponent(record.fileName)
        return (try? ImageFile.read(url)).map { CapturedFrame(image: $0, focalLength: project.focalLength, yaw: record.yaw) }
    }
    let yaws = project.frames.compactMap(\.yaw)
    var reference: [Double]?
    if yaws.count >= 2 && yaws.count == frames.count {
        reference = (1..<yaws.count).map { abs(yaws[$0] - yaws[$0 - 1]) }
    }
    return BenchSequence(name: project.title, frames: frames, referenceAngles: reference, referenceLabel: "iPhone gyroscope")
}

/// Ordered photos without any reference (file names sorted numerically). Frames are prepared by the
/// app's own photo import; `equivalentFocal` replaces the EXIF 35 mm focal length when given.
func loadFolder(_ dir: String, equivalentFocal: Float?, count: Int?, first: Int) -> BenchSequence {
    let directory = URL(fileURLWithPath: dir)
    let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
        .filter { ["jpg", "jpeg", "png", "heic"].contains(($0 as NSString).pathExtension.lowercased()) }
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        .dropFirst(first - 1).prefix(count ?? Int.max)
    let photos = names.compactMap { try? Data(contentsOf: directory.appendingPathComponent($0)) }
    var frames: [CapturedFrame] = []
    do { frames = try PhotoImport.frames(from: photos, maxPixelSize: benchMaxSide) } catch { print("\(directory.lastPathComponent): \(error.localizedDescription)") }
    if let equivalentFocal {
        // f_px = f₃₅ / 43.27 mm · frame diagonal in pixels (43.27 mm is the 35 mm film frame diagonal).
        frames = frames.map {
            let diagonal = Float($0.image.width * $0.image.width + $0.image.height * $0.image.height).squareRoot()
            return CapturedFrame(image: $0.image, focalLength: equivalentFocal / 43.27 * diagonal, yaw: nil)
        }
    }
    return BenchSequence(name: directory.lastPathComponent, frames: frames, referenceAngles: nil, referenceLabel: "none")
}

/// Colour camera calibration published with the TUM RGB-D benchmark: fx, fy, cx, cy, k1, k2, p1, p2, k3.
let tumCalibration: [String: [Float]] = [
    "freiburg1": [517.3, 516.5, 318.6, 255.3, 0.2624, -0.9531, -0.0054, 0.0026, 1.1633],
    "freiburg2": [520.9, 521.0, 325.1, 249.7, 0.2312, -0.7849, -0.0033, -0.0001, 0.9172],
]
/// A pair leaves the model's scope (turn about the vertical axis with a small hand tremor) when the frame
/// centre moves vertically or the camera rolls about its optical axis by more than this, degrees.
let tumMaxTilt = 3.0, tumMaxRoll = 3.0

/// Rotation matrix (camera → world) of a unit quaternion (x, y, z, w).
func rotation(_ q: SIMD4<Double>) -> simd_double3x3 {
    let x = q.x, y = q.y, z = q.z, w = q.w
    return simd_double3x3(rows: [
        SIMD3(1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)),
        SIMD3(2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)),
        SIMD3(2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)),
    ])
}

/// Motion of frame b seen from frame a (x right, y down, z along the optical axis): position of b's centre
/// on a's cylinder (turn θ and height h, both in units of the focal length) and b's roll about its axis.
func cylinderMotion(_ a: simd_double3x3, _ b: simd_double3x3) -> (turn: Double, height: Double, roll: Double) {
    let relative = a.transpose * b
    let axis = relative.columns.2, right = relative.columns.0
    return (atan2(axis.x, axis.z), axis.y / (axis.x * axis.x + axis.z * axis.z).squareRoot(), atan2(right.y, right.x))
}

/// TUM RGB-D sequences shot from the hand: rgb.txt lists the frames, groundtruth.txt holds the pose of the
/// colour camera from the motion-capture system (timestamp tx ty tz qx qy qz qw, about 100 Hz).
/// A sequence is a run of frames in which each next one is turned by at least `step` about the vertical
/// axis in the same direction while staying within the model's scope; runs shorter than three frames are dropped.
func loadTUM(_ dir: String, step: Double, count: Int, limit: Int) -> [BenchSequence] {
    let name = (dir as NSString).lastPathComponent
    guard let calibration = tumCalibration.first(where: { name.contains($0.key) })?.value else {
        print("no calibration for \(name)"); return []
    }
    func rows(_ file: String) -> [[String]] {
        ((try? String(contentsOfFile: dir + "/" + file, encoding: .utf8)) ?? "").split(separator: "\n")
            .filter { !$0.hasPrefix("#") }.map { $0.split(separator: " ").map(String.init) }
    }
    let poses: [(time: Double, position: SIMD3<Double>, q: SIMD4<Double>)] = rows("groundtruth.txt").compactMap { row in
        let v = row.compactMap { Double($0) }
        return v.count == 8 ? (v[0], SIMD3(v[1], v[2], v[3]), SIMD4(v[4], v[5], v[6], v[7])) : nil
    }
    // Camera pose at the frame time: neighbouring poses are 10 ms apart, so a linear blend (normalised for
    // the quaternion) is enough. Frames outside the tracked interval are skipped.
    var cursor = 0
    func pose(at time: Double) -> (r: simd_double3x3, position: SIMD3<Double>)? {
        while cursor + 1 < poses.count, poses[cursor + 1].time < time { cursor += 1 }
        guard cursor + 1 < poses.count, poses[cursor].time <= time else { return nil }
        let p = poses[cursor], n = poses[cursor + 1]
        guard n.time - p.time < 0.05 else { return nil }
        let t = (time - p.time) / (n.time - p.time)
        let q = p.q + ((simd_dot(p.q, n.q) < 0 ? -n.q : n.q) - p.q) * t
        return (rotation(simd_normalize(q)), p.position + (n.position - p.position) * t)
    }
    let shots: [(file: String, r: simd_double3x3, position: SIMD3<Double>)] = rows("rgb.txt").compactMap { row in
        guard row.count >= 2, let time = Double(row[0]), let pose = pose(at: time) else { return nil }
        return (row[1], pose.r, pose.position)
    }

    var runs: [[Int]] = []
    var run: [Int] = [], direction = 0.0
    var i = 0
    while i < shots.count {
        guard let last = run.last else { run = [i]; i += 1; continue }
        let m = cylinderMotion(shots[last].r, shots[i].r)
        let inScope = abs(m.height) <= tan(tumMaxTilt * .pi / 180) && abs(m.roll) <= tumMaxRoll * .pi / 180
        if inScope && abs(m.turn) >= step * .pi / 180 && (run.count == 1 || m.turn * direction > 0) {
            if run.count == 1 { direction = m.turn }
            run.append(i)
            if run.count == count { runs.append(run); run = [i] }
        } else if !inScope || (run.count > 1 && m.turn * direction < -0.25 * step * .pi / 180) {
            // The hand left the scope or turned back: close the run and start again from this frame.
            if run.count >= 3 { runs.append(run) }
            run = [i]
        }
        i += 1
    }
    if run.count >= 3 { runs.append(run) }

    return runs.prefix(limit).enumerated().map { number, run in
        var frames: [CapturedFrame] = []
        for index in run {
            guard let raw = try? ImageFile.read(URL(fileURLWithPath: dir + "/" + shots[index].file)) else { break }
            let c = calibration
            let und = undistort(raw, fx: c[0], fy: c[1], cx: c[2], cy: c[3], k1: c[4], k2: c[5], p1: c[6], p2: c[7],
                                k3: c[8], recentre: true)
            let (img, s) = fit(und, maxSide: benchMaxSide)
            frames.append(CapturedFrame(image: img, focalLength: c[0] * s, yaw: nil))
        }
        // Reference for the estimated offset: distance of the next frame's centre on this frame's cylinder.
        let ref = (1..<frames.count).map { k -> Double in
            let m = cylinderMotion(shots[run[k - 1]].r, shots[run[k]].r)
            return (m.turn * m.turn + m.height * m.height).squareRoot()
        }
        // The hand also moves the camera, and on a near scene that shifts the image like an extra turn
        // (baseline / depth, rad), so the shift between the frames is reported next to the reference.
        let baselines = (1..<frames.count).map { simd_length(shots[run[$0]].position - shots[run[$0 - 1]].position) * 100 }
        print("\(name)#\(number + 1): camera shift between frames " +
              baselines.map { CSVTable.number($0, digits: 1) }.joined(separator: ", ") + " cm")
        return BenchSequence(name: "\(name)#\(number + 1)", frames: frames, referenceAngles: ref, referenceLabel: "motion capture")
    }
}
