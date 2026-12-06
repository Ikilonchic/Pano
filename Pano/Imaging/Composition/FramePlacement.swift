import Foundation

/// Frame point p maps to canvas point X = R(φ)·(p − c) + c + o, after which rows are shifted by −shear·X.
nonisolated struct FramePlacement: Sendable {
    let frame: WarpedFrame
    let ox: Float
    let oy: Float
    /// Roll, radians.
    let angle: Float
    /// Global row shift (Y_canvas = y_frame + oy − shear·X), the same for all frames: levels a slightly tilted
    /// horizon without breaking relative alignment.
    let shear: Float
    var gain: SIMD3<Float>
    private let cosA: Float
    private let sinA: Float

    init(frame: WarpedFrame, ox: Float, oy: Float, angle: Float = 0, shear: Float = 0,
         gain: SIMD3<Float> = SIMD3(1, 1, 1)) {
        self.frame = frame
        self.ox = ox
        self.oy = oy
        self.angle = angle
        self.shear = shear
        self.gain = gain
        cosA = cos(angle)
        sinA = sin(angle)
    }

    func replacingFrame(_ newFrame: WarpedFrame) -> FramePlacement {
        FramePlacement(frame: newFrame, ox: ox, oy: oy, angle: angle, shear: shear, gain: gain)
    }

    private var center: SIMD2<Float> {
        SIMD2(Float(frame.image.width - 1) / 2, Float(frame.image.height - 1) / 2)
    }

    /// How far (pixels) the corners of the rotated frame move off the axes.
    private var rotationMarginX: Float { abs(sinA) * Float(frame.image.height) / 2 }
    private var rotationMarginY: Float { abs(sinA) * Float(frame.image.width) / 2 }

    /// Columns where the frame is guaranteed to be defined despite rotation.
    var minX: Float { ox + rotationMarginX }
    var maxX: Float { ox + Float(frame.image.width - 1) - rotationMarginX }

    /// Canvas rows where the frame is defined across its full width.
    var fullCanvasRows: (top: Float, bottom: Float) {
        let a = shear * minX, b = shear * maxX
        return (Float(frame.fullRows.lowerBound) + oy - min(a, b) + rotationMarginY,
                Float(frame.fullRows.upperBound) + oy - max(a, b) - rotationMarginY)
    }

    /// Bounding box of the rotated and sheared frame corners.
    var canvasBounds: (minX: Float, maxX: Float, minY: Float, maxY: Float) {
        let c = center
        let w = Float(frame.image.width - 1), h = Float(frame.image.height - 1)
        var bounds = (minX: Float.infinity, maxX: -Float.infinity, minY: Float.infinity, maxY: -Float.infinity)
        for corner in [SIMD2<Float>(0, 0), SIMD2(w, 0), SIMD2(0, h), SIMD2(w, h)] {
            let u = corner - c
            let x = cosA * u.x - sinA * u.y + c.x + ox
            let y = sinA * u.x + cosA * u.y + c.y + oy - shear * x
            bounds.minX = min(bounds.minX, x); bounds.maxX = max(bounds.maxX, x)
            bounds.minY = min(bounds.minY, y); bounds.maxY = max(bounds.maxY, y)
        }
        return bounds
    }

    func canvasPoint(local p: SIMD2<Float>) -> SIMD2<Float> {
        let c = center, u = p - c
        let x = cosA * u.x - sinA * u.y + c.x + ox
        return SIMD2(x, sinA * u.x + cosA * u.y + c.y + oy - shear * x)
    }

    /// Inverse of `canvasPoint`.
    func localPoint(canvas q: SIMD2<Float>) -> SIMD2<Float> {
        let c = center
        let u = q.x - ox - c.x, v = q.y + shear * q.x - oy - c.y
        return SIMD2(cosA * u + sinA * v + c.x, -sinA * u + cosA * v + c.y)
    }

    @inline(__always)
    func sample(x canvasX: Float, y canvasY: Float) -> SIMD3<Float>? {
        // No local copy of frame.image: it would retain the pixel array, and refcounting from parallel
        // strips causes contention between cores.
        let width = frame.image.width, height = frame.image.height
        let cx = Float(width - 1) / 2, cy = Float(height - 1) / 2
        let u = canvasX - ox - cx, v = canvasY + shear * canvasX - oy - cy
        let x = cosA * u + sinA * v + cx
        let y = -sinA * u + cosA * v + cy
        guard x >= 0, y >= 0, x <= Float(width - 1), y <= Float(height - 1) else { return nil }
        let tap = BilinearTap(x: x, y: y, width: width, height: height)
        guard tap.isOpaque(frame.image.pixels) else { return nil }
        return tap.sampleRGB(frame.image.pixels) * gain
    }
}

/// Raw pixel view for parallel loops: FramePlacement retains its pixel array, and refcounting it from
/// several threads causes contention between cores.
nonisolated struct PlacementView {
    let pixels: UnsafeBufferPointer<UInt8>
    let width: Int
    let height: Int
    let ox: Float
    let oy: Float
    let shear: Float
    let gain: SIMD3<Float>
    fileprivate let cosA: Float
    fileprivate let sinA: Float

    /// Last column of the unrotated frame. Unlike `FramePlacement.maxX` it has no rotation margin.
    var rightEdge: Float { ox + Float(width - 1) }

    /// Must match `FramePlacement.sample(x:y:)`.
    @inline(__always)
    func sample(x canvasX: Float, y canvasY: Float) -> SIMD3<Float>? {
        let cx = Float(width - 1) / 2, cy = Float(height - 1) / 2
        let u = canvasX - ox - cx, v = canvasY + shear * canvasX - oy - cy
        let x = cosA * u + sinA * v + cx
        let y = -sinA * u + cosA * v + cy
        guard x >= 0, y >= 0, x <= Float(width - 1), y <= Float(height - 1) else { return nil }
        let tap = BilinearTap(x: x, y: y, width: width, height: height)
        return tap.isOpaque(pixels) ? tap.sampleRGB(pixels) * gain : nil
    }
}

nonisolated extension FramePlacement {
    /// Pointers are valid only inside `body`.
    static func withViews<R>(_ placements: [FramePlacement], _ body: (UnsafeBufferPointer<PlacementView>) -> R) -> R {
        func nest(_ index: Int, _ views: [PlacementView]) -> R {
            guard index < placements.count else { return views.withUnsafeBufferPointer(body) }
            let p = placements[index]
            return p.frame.image.pixels.withUnsafeBufferPointer { pixels in
                nest(index + 1, views + [PlacementView(pixels: pixels, width: p.frame.image.width,
                                                       height: p.frame.image.height, ox: p.ox, oy: p.oy,
                                                       shear: p.shear, gain: p.gain, cosA: p.cosA, sinA: p.sinA)])
            }
        }
        return nest(0, [])
    }
}

