// Synthetic sequences with known geometry. A wide image is treated as a cylindrical panorama of known
// radius, and perspective frames are rendered from it for a camera that turns about the vertical axis,
// optionally with a tilt drift, a roll, a different exposure per frame and sensor noise. The exact
// shift, roll and exposure ratio between adjacent frames are therefore known.
//
// Shared by the tests (PanoTests) and the bench (Tools/RealBench).

import Foundation
import simd
#if canImport(Pano)
@testable import Pano
#endif

enum SyntheticScene {
    static let frameWidth = 720, frameHeight = 1280
    /// 63° field of view along the longer side, as the phone camera has.
    static let focalLength: Float = 640 / tan(31.5 * .pi / 180)
    static let frameCount = 6
    /// Turn between adjacent frames, radians (about 24°, 37 % overlap).
    static let step: Float = 0.42
    /// Offset between adjacent frames on the cylinder, pixels.
    static var trueShift: Float { focalLength * step }

    static let sceneWidth = 6000, sceneHeight = 6000
    /// Radius of the scene cylinder, scene pixels.
    static var sceneRadius: Float { Float(sceneWidth) / (2 * .pi) * 2.2 }

    /// Many contrasting details: random rectangles of random colours.
    static let textured: RGBAImage = {
        let w = sceneWidth, h = sceneHeight
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        var state: UInt64 = 42
        func random(_ n: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1
            return Int((state >> 33) % UInt64(n))
        }
        for i in 0..<(w * h) {
            pixels[i * 4] = 90; pixels[i * 4 + 1] = 110; pixels[i * 4 + 2] = 130; pixels[i * 4 + 3] = 255
        }
        for _ in 0..<9000 {
            let x0 = random(w), y0 = random(h), rw = 8 + random(160), rh = 8 + random(160)
            let colour = (UInt8(random(256)), UInt8(random(256)), UInt8(random(256)))
            for y in y0..<min(h, y0 + rh) {
                for x in x0..<min(w, x0 + rw) {
                    let i = (y * w + x) * 4
                    pixels[i] = colour.0; pixels[i + 1] = colour.1; pixels[i + 2] = colour.2
                }
            }
        }
        return RGBAImage(width: w, height: h, pixels: pixels)
    }()

    /// Smooth colour transitions and no corners (a sky or a plain wall): value noise, i.e. random values
    /// on coarse lattices interpolated with a smooth weight, summed over several octaves.
    static let smooth: RGBAImage = {
        let w = sceneWidth, h = sceneHeight
        var state: UInt64 = 2026
        func lattice(cell: Int) -> (values: [Float], columns: Int) {
            let columns = w / cell + 2, rows = h / cell + 2
            var values = [Float](repeating: 0, count: columns * rows)
            for i in values.indices {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                values[i] = Float(state >> 40) / Float(1 << 24) - 0.5
            }
            return (values, columns)
        }
        // Brightness octaves, then one coarse lattice per colour channel for a slow change of hue.
        let octaves: [(cell: Int, amplitude: Float)] = [(900, 110), (450, 60), (220, 30), (110, 12)]
        let brightness = octaves.map { lattice(cell: $0.cell) }
        let hue = (0..<3).map { _ in lattice(cell: 1200) }
        let base: [Float] = [120, 140, 170]

        func value(_ lattice: (values: [Float], columns: Int), cell: Int, _ x: Int, _ y: Int) -> Float {
            let fx = Float(x) / Float(cell), fy = Float(y) / Float(cell)
            let x0 = Int(fx), y0 = Int(fy)
            var tx = fx - Float(x0), ty = fy - Float(y0)
            tx = tx * tx * (3 - 2 * tx); ty = ty * ty * (3 - 2 * ty)
            let i = y0 * lattice.columns + x0
            let top = lattice.values[i] + (lattice.values[i + 1] - lattice.values[i]) * tx
            let bottom = lattice.values[i + lattice.columns] + (lattice.values[i + lattice.columns + 1] - lattice.values[i + lattice.columns]) * tx
            return top + (bottom - top) * ty
        }

        var pixels = [UInt8](repeating: 255, count: w * h * 4)
        pixels.withUnsafeMutableBufferPointer { out in
            DispatchQueue.concurrentPerform(iterations: h) { y in
                for x in 0..<w {
                    var light: Float = 0
                    for (k, octave) in octaves.enumerated() {
                        light += octave.amplitude * value(brightness[k], cell: octave.cell, x, y)
                    }
                    let i = (y * w + x) * 4
                    for c in 0..<3 {
                        let v = base[c] + light + 40 * value(hue[c], cell: 1200, x, y)
                        out[i + c] = UInt8(min(255, max(0, v + 0.5)))
                    }
                }
            }
        }
        return RGBAImage(width: w, height: h, pixels: pixels)
    }()
}

/// One synthetic shooting: scene, camera motion beyond the turn, exposure of the frames and noise.
struct Scenario {
    var name: String
    var scene: RGBAImage
    /// Constant tilt of the camera (positive = down), radians.
    var tilt: Float = 0
    /// Tilt additionally changes from −0.05 to 0.05 rad over the sequence.
    var pitchDrift = false
    /// Every second frame is rolled by this angle about the optical axis, radians.
    var roll: Float = 0
    /// Exposure gains, repeated cyclically over the frames.
    var gains: [Float] = [0.92, 1, 1.08]
    /// Standard deviation of Gaussian noise, brightness levels.
    var noise: Float = 0

    // Alignment scenarios.
    static var a1: Scenario { Scenario(name: "A1 textured, pure turn", scene: SyntheticScene.textured) }
    static var a2: Scenario { Scenario(name: "A2 textured, roll 0.57°", scene: SyntheticScene.textured, roll: 0.01) }
    static var a3: Scenario { Scenario(name: "A3 smooth, pure turn", scene: SyntheticScene.smooth) }
    static var a4: Scenario {
        Scenario(name: "A4 textured, noise σ=10, exposure ±25 %", scene: SyntheticScene.textured, gains: [0.75, 1, 1.25], noise: 10)
    }
    static var a5: Scenario {
        Scenario(name: "A5 textured, roll 0.57° and tilt", scene: SyntheticScene.textured, pitchDrift: true, roll: 0.01)
    }
    // Seam and blending scenarios (pure turn, so a reference panorama exists).
    static var b1: Scenario { Scenario(name: "B1 textured, exposure ±8 %", scene: SyntheticScene.textured) }
    static var b2: Scenario { Scenario(name: "B2 smooth, exposure ±8 %", scene: SyntheticScene.smooth) }
    /// Camera tilted down by a constant angle: on the cylinder the frames turn more and more.
    static func tilted(_ degrees: Float) -> Scenario {
        Scenario(name: "textured, tilt \(degrees)°", scene: SyntheticScene.textured, tilt: degrees * .pi / 180)
    }
    /// Moving-object scenario: equal exposure, an object is added to one frame afterwards.
    static func b5(_ scene: RGBAImage, name: String) -> Scenario { Scenario(name: "B5 \(name)", scene: scene, gains: [1]) }

    /// Exposure gain of frame `i`.
    func gain(_ i: Int) -> Float { gains[i % gains.count] }
    /// Roll of frame `i`, radians.
    func roll(_ i: Int) -> Float { roll * Float(i % 2) }
    /// Tilt of frame `i`, radians.
    func pitch(_ i: Int) -> Float { tilt + (pitchDrift ? 0.02 * Float(i) - 0.05 : 0) }
    /// Turn of frame `i`, radians (the sequence is centred on the scene).
    func yaw(_ i: Int) -> Float { (Float(i) - Float(SyntheticScene.frameCount - 1) / 2) * SyntheticScene.step }

    /// True camera-to-scene rotation of frame `i` (x right, y down, z forward): turn · tilt · roll.
    func rotation(_ i: Int) -> simd_double3x3 {
        let yaw = Double(yaw(i)), pitch = Double(pitch(i)), roll = Double(roll(i))
        let turn = simd_double3x3(rows: [SIMD3(cos(yaw), 0, sin(yaw)), SIMD3(0, 1, 0), SIMD3(-sin(yaw), 0, cos(yaw))])
        let tilt = simd_double3x3(rows: [SIMD3(1, 0, 0), SIMD3(0, cos(pitch), -sin(pitch)), SIMD3(0, sin(pitch), cos(pitch))])
        let spin = simd_double3x3(rows: [SIMD3(cos(roll), -sin(roll), 0), SIMD3(sin(roll), cos(roll), 0), SIMD3(0, 0, 1)])
        return turn * tilt * spin
    }

    /// Frames of the sequence. Scene pixels are taken without interpolation, so the frames keep sharp edges.
    func render() -> [CapturedFrame] {
        let w = SyntheticScene.frameWidth, h = SyntheticScene.frameHeight, f = SyntheticScene.focalLength
        let radius = SyntheticScene.sceneRadius
        var state: UInt64 = 7
        func gaussian() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let u1 = max(Float(state >> 40) / Float(1 << 24), 1e-7)
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let u2 = Float(state >> 40) / Float(1 << 24)
            return (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
        }
        var frames: [CapturedFrame] = []
        for i in 0..<SyntheticScene.frameCount {
            let yaw = yaw(i), gain = gain(i)
            let cosRoll = cos(roll(i)), sinRoll = sin(roll(i)), cosPitch = cos(pitch(i)), sinPitch = sin(pitch(i))
            var out = [UInt8](repeating: 255, count: w * h * 4)
            let cx = Float(w - 1) / 2, cy = Float(h - 1) / 2
            for y in 0..<h {
                for x in 0..<w {
                    // Pixel → ray: roll about the optical axis, then tilt, then the turn.
                    let px = Float(x) - cx, py = Float(y) - cy
                    let dx = cosRoll * px - sinRoll * py, dy = sinRoll * px + cosRoll * py
                    let rayY = cosPitch * dy - sinPitch * f, rayZ = sinPitch * dy + cosPitch * f
                    let theta = yaw + atan2(dx, rayZ)
                    let height = rayY / (dx * dx + rayZ * rayZ).squareRoot()
                    let u = theta * radius + Float(scene.width) / 2, v = height * radius + Float(scene.height) / 2
                    let ui = min(max(Int(u), 0), scene.width - 1), vi = min(max(Int(v), 0), scene.height - 1)
                    let source = (vi * scene.width + ui) * 4, target = (y * w + x) * 4
                    for c in 0..<3 {
                        let added = noise > 0 ? gaussian() * noise : 0
                        out[target + c] = UInt8(min(255, max(0, Float(scene.pixels[source + c]) * gain + added)))
                    }
                }
            }
            frames.append(CapturedFrame(image: RGBAImage(width: w, height: h, pixels: out), focalLength: f, yaw: Double(-yaw)))
        }
        return frames
    }

    /// Reference panorama for a pure turn: the same scene in the coordinates of a rendered result, without
    /// seams and with one exposure. Valid for the shift-and-roll placement (frame 0 at the canvas origin).
    func reference(for result: RenderResult, analysis: AnalysisResult) -> RGBAImage {
        let f = SyntheticScene.focalLength, radius = SyntheticScene.sceneRadius
        let w = result.image.width, h = result.image.height
        let centreU = Float((analysis.warped[0].image.width - 1) / 2)
        let centreV = Float(SyntheticScene.frameHeight - 1) / 2
        let firstYaw = yaw(0)
        var out = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let canvasX = Float(result.originX + x), canvasY = Float(result.originY + y)
                let theta = firstYaw + (canvasX - centreU) / f
                let height = (canvasY + analysis.shear * canvasX - centreV) / f
                let u = theta * radius + Float(scene.width) / 2, v = height * radius + Float(scene.height) / 2
                let ui = min(max(Int(u), 0), scene.width - 1), vi = min(max(Int(v), 0), scene.height - 1)
                let source = (vi * scene.width + ui) * 4, target = (y * w + x) * 4
                for c in 0..<3 { out[target + c] = scene.pixels[source + c] }
            }
        }
        return RGBAImage(width: w, height: h, pixels: out)
    }
}

/// A figure standing in one frame only, inside its overlap with the next frame: bright red bands alternate
/// with bands that differ from the background by 4 % (there the frames barely differ, so an ordinary seam
/// may pass through the figure).
enum MovingObject {
    static let frame = 2
    static let columns = 560..<650, rows = 300..<1000, band = 40
    static let red: [Float] = [220, 40, 40]

    /// The frame with the figure and a mask image (red channel = 255 on the red bands, which are what the
    /// result is checked for).
    static func insert(into frame: CapturedFrame) -> (frame: CapturedFrame, mask: RGBAImage) {
        let w = frame.image.width, h = frame.image.height
        var pixels = frame.image.pixels
        var mask = [UInt8](repeating: 0, count: w * h * 4)
        for i in stride(from: 3, to: mask.count, by: 4) { mask[i] = 255 }
        for y in rows {
            for x in columns {
                let i = (y * w + x) * 4
                if ((y - rows.lowerBound) / band) % 2 == 0 {
                    for c in 0..<3 { pixels[i + c] = UInt8(red[c]) }
                    mask[i] = 255
                } else {
                    for c in 0..<3 { pixels[i + c] = UInt8(min(255, Float(pixels[i + c]) * 1.04)) }
                }
            }
        }
        return (CapturedFrame(image: RGBAImage(width: w, height: h, pixels: pixels), focalLength: frame.focalLength, yaw: frame.yaw),
                RGBAImage(width: w, height: h, pixels: mask))
    }
}
