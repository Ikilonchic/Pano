// Method comparison bench on real photos.
//
// Build (from the repository root):
//   swiftc -O -o /tmp/realbench Pano/Imaging/*/*.swift Pano/Project/*.swift Pano/Developer/*.swift Tools/RealBench/main.swift
// Run:
//   /tmp/realbench passta <folder with img01…> <fx> <k1> <k2> <p1> <p2> [frame step] [frame count]
//   /tmp/realbench mendeley <folder with cameras.sfm and imagem_*.png> [step] [count]
//   /tmp/realbench project <Pano project folder with project.json and frames/>
//
// For each sequence: alignment with three methods (error vs. reference angle, photometric residual, time)
// and rendering with every seam + blending combination (excess seam gradient, time). Pair alignment calls
// the app's own code (PanoramaStitcher.features / initialEstimate / refine), so the numbers describe the
// shipped pipeline. No gyro prior is used: every method starts from keypoints or the correlation search.
// Results are written as CSV (CSVTable format) to the current directory.

import Foundation
import simd

// MARK: - Loading

/// Undistortion (Brown–Conrady model: k1, k2 radial, p1, p2 tangential).
func undistort(_ img: RGBAImage, fx: Float, fy: Float, cx: Float, cy: Float, k1: Float, k2: Float, p1: Float, p2: Float) -> RGBAImage {
    let w = img.width, h = img.height
    var out = [UInt8](repeating: 0, count: w * h * 4)
    for y in 0..<h {
        for x in 0..<w {
            let xn = (Float(x) - cx) / fx, yn = (Float(y) - cy) / fy
            let r2 = xn * xn + yn * yn
            let radial = 1 + k1 * r2 + k2 * r2 * r2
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

// MARK: - Metrics

/// Excess seam gradient: |O(x+1) − O(x−1)| minus the mean of the same gradient in the source frames
/// at that point (≈ 0 for an invisible seam). Needs no reference panorama.
func seamExcess(_ out: RGBAImage, seams: [[Int]], placements: [FramePlacement], originX: Int, originY: Int) -> Double {
    var total = 0.0, count = 0.0
    let w = out.width
    for (j, seam) in seams.enumerated() where j + 1 < placements.count {
        let a = placements[j], b = placements[j + 1]
        for y in stride(from: 0, to: min(out.height, seam.count), by: 2) {
            let x = seam[y]
            guard x >= 2, x < w - 2 else { continue }
            let canvasX = Float(originX + x), canvasY = Float(originY + y)
            guard let a0 = a.sample(x: canvasX - 1, y: canvasY), let a1 = a.sample(x: canvasX + 1, y: canvasY),
                  let b0 = b.sample(x: canvasX - 1, y: canvasY), let b1 = b.sample(x: canvasX + 1, y: canvasY) else { continue }
            for c in 0..<3 {
                let o = abs(Double(out.pixels[(y * w + x + 1) * 4 + c]) - Double(out.pixels[(y * w + x - 1) * 4 + c]))
                let source = (abs(Double(a1[c] - a0[c])) + abs(Double(b1[c] - b0[c]))) / 2
                total += max(0, o - source); count += 1
            }
        }
    }
    return total / max(count, 1)
}

func seconds(since start: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9 }

// MARK: - Comparison

var alignmentTable = CSVTable(header: ["sequence", "reference", "method", "pair", "ref_deg", "est_deg", "err_deg",
                                       "err_px", "roll_deg", "rms", "time_ms"])
var renderTable = CSVTable(header: ["sequence", "seam", "blend", "seam_excess", "seam_s", "blend_s", "total_s"])

func evaluate(_ sequence: BenchSequence, savePrefix: String?) throws {
    guard sequence.frames.count >= 2 else { print("skipped \(sequence.name)"); return }
    let focal = sequence.frames[0].focalLength
    let warped = try PanoramaStitcher.warpAll(sequence.frames.map(\.image), focalLength: focal)
    let features = warped.map(PanoramaStitcher.features)
    let size = sequence.frames[0].image
    print("\(sequence.name): \(sequence.frames.count) frames \(size.width)×\(size.height), f = \(CSVTable.number(focal, digits: 1)) px")
    var sums: [AlignmentMethod: (error: Double, references: Int, roll: Double, rms: Double, ms: Double, count: Int)] = [:]
    for k in 0..<(sequence.frames.count - 1) {
        let a = features[k], b = features[k + 1]
        guard let start = PanoramaStitcher.initialEstimate(a, b, prior: nil) else {
            print("  pair \(k + 1): no initial estimate")
            continue
        }
        for method in AlignmentMethod.allCases {
            let t0 = DispatchTime.now().uptimeNanoseconds
            let refined = PanoramaStitcher.refine(a, b, from: start.shift, startLevel: start.startLevel,
                                                  method: method, estimateRoll: true)
            let shift = refined?.shift ?? start.shift, angle = refined?.angle ?? 0
            let ms = seconds(since: t0) * 1000
            let rms = DirectAligner.residualRMS(reference: a.pyramid, moving: b.pyramid, shift: shift, angle: angle)
            // Estimated turn angle between frames: cylinder offset / f (offset in half-size pixels).
            let estimate = Double(simd_length(shift) * PanoramaStitcher.alignmentScale / focal)
            let referenceAngle = sequence.referenceAngles.map { $0[k] }
            let errorDegrees = referenceAngle.map { abs(estimate - $0) * 180 / .pi }
            let errorPixels = referenceAngle.map { abs(estimate - $0) * Double(focal) }
            alignmentTable.append([sequence.name, sequence.referenceLabel, method.rawValue, "\(k + 1)",
                                   CSVTable.number(referenceAngle.map { $0 * 180 / .pi }, digits: 3),
                                   CSVTable.number(estimate * 180 / .pi, digits: 3),
                                   CSVTable.number(errorDegrees, digits: 3), CSVTable.number(errorPixels, digits: 2),
                                   CSVTable.number(Double(angle) * 180 / .pi, digits: 3),
                                   CSVTable.number(rms, digits: 4), CSVTable.number(ms, digits: 1)])
            var sum = sums[method] ?? (0, 0, 0, 0, 0, 0)
            if let errorPixels { sum.error += errorPixels; sum.references += 1 }
            sum.roll += abs(Double(angle) * 180 / .pi)
            sum.rms += Double(rms ?? 0)
            sum.ms += ms
            sum.count += 1
            sums[method] = sum
        }
    }
    for method in AlignmentMethod.allCases {
        guard let sum = sums[method], sum.count > 0 else { continue }
        let n = Double(sum.count)
        let error = sum.references > 0 ? "\(CSVTable.number(sum.error / Double(sum.references), digits: 2)) px" : "n/a"
        print("  \(method.rawValue): error \(error), " +
              "|roll| \(CSVTable.number(sum.roll / n, digits: 3))°, RMS \(CSVTable.number(sum.rms / n, digits: 4)), " +
              "\(CSVTable.number(sum.ms / n, digits: 1)) ms")
    }

    // Render every combination on the same alignment (Gauss–Newton).
    let analysis = try PanoramaStitcher.analyze(frames: sequence.frames, options: StitchOptions(removeGhosts: false, rotationModel: false)) { _, _ in }
    let layouts = FrameRecord.makeRecords(from: analysis, yaws: sequence.frames.map(\.yaw)).map(\.layout)
    for seam in SeamMethod.allCases {
        for blend in BlendMethod.allCases {
            // Motion mask is evaluated separately; only seam and blending methods are compared here.
            let options = StitchOptions(seam: seam, blend: blend, removeGhosts: false, seamAlignment: false)
            let t0 = DispatchTime.now().uptimeNanoseconds
            let result = try PanoramaStitcher.render(frames: analysis.warped, layouts: layouts, shear: analysis.shear,
                                                     lambda: PanoramaStitcher.defaultLambda, scale: 1, options: options)
            let total = seconds(since: t0)
            let excess = seamExcess(result.image, seams: result.seamColumns, placements: result.placements,
                                    originX: result.originX, originY: result.originY)
            let seamTime = result.timings.first { $0.stage == .seams }?.seconds ?? 0
            let blendTime = result.timings.first { $0.stage == .blending }?.seconds ?? 0
            renderTable.append([sequence.name, seam.rawValue, blend.rawValue, CSVTable.number(excess, digits: 3),
                                CSVTable.number(seamTime, digits: 3), CSVTable.number(blendTime, digits: 3),
                                CSVTable.number(total, digits: 3)])
            print("  \(seam.rawValue)+\(blend.rawValue): seam excess \(CSVTable.number(excess, digits: 2)), " +
                  "\(CSVTable.number(total, digits: 2)) s")
            if let savePrefix {
                try ImageFile.write(result.image, to: URL(fileURLWithPath: "\(savePrefix)_\(seam.rawValue)_\(blend.rawValue).png"),
                                    format: .png)
            }
        }
    }
}

func usage() -> Never {
    print("""
    Usage:
      realbench passta <folder> <fx> <k1> <k2> <p1> <p2> [frame step] [frame count]
      realbench mendeley <folder> [step] [count]
      realbench project <project folder>
    """)
    exit(1)
}

func integer(_ index: Int, default value: Int) -> Int {
    guard CommandLine.arguments.count > index else { return value }
    guard let parsed = Int(CommandLine.arguments[index]), parsed > 0 else { usage() }
    return parsed
}

let args = CommandLine.arguments
guard args.count >= 3 else { usage() }
switch args[1] {
case "passta":
    guard args.count >= 8, let fx = Float(args[3]) else { usage() }
    let distortion = (4...7).compactMap { Float(args[$0]) }
    guard distortion.count == 4 else { usage() }
    let step = integer(8, default: 6)
    let count = integer(9, default: 6)
    for start in stride(from: 0, to: step, by: passtaStartStride) {
        try evaluate(loadPASSTA(args[2], fx: fx, dist: distortion, step: step, count: count, start: start),
                     savePrefix: start == 0 ? "out_\((args[2] as NSString).lastPathComponent)" : nil)
    }
case "mendeley":
    try evaluate(loadMendeley(args[2], step: integer(3, default: 1), count: integer(4, default: 6), start: 0),
                 savePrefix: "out_\((args[2] as NSString).lastPathComponent)")
case "project":
    guard let sequence = loadProject(args[2]) else { print("cannot read the project"); exit(1) }
    try evaluate(sequence, savePrefix: "out_project")
default:
    usage()
}
let tag = (args[2] as NSString).lastPathComponent
try alignmentTable.write(to: URL(fileURLWithPath: "alignment_\(tag).csv"))
try renderTable.write(to: URL(fileURLWithPath: "render_\(tag).csv"))
