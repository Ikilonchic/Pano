import Foundation

/// Seam as a region, shared by all seam finders. Inside the overlap `mask` marks right-frame pixels;
/// left of it everything belongs to the left frame, right of it to the right frame.
nonisolated struct SeamRegion: Sendable {
    let start: Int
    let width: Int
    let height: Int
    /// 1 = right frame.
    var mask: [UInt8]

    @inline(__always)
    func isRight(_ x: Int, _ y: Int) -> Bool {
        if x < start { return false }
        if x >= start + width { return true }
        return mask[y * width + x - start] != 0
    }

    var firstRight: [Int] {
        (0..<height).map { y in
            for x in 0..<width where mask[y * width + x] != 0 { return start + x }
            return start + width
        }
    }

    /// Right frame covers x ≥ s(y).
    static func fromColumns(_ seam: [Int], canvasWidth: Int) -> SeamRegion {
        let height = seam.count
        let lo = max(0, min(seam.min() ?? 0, canvasWidth))
        let hi = max(lo, min(seam.max() ?? 0, canvasWidth))
        let width = max(1, hi - lo + 1)
        var mask = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width where lo + x >= seam[y] { mask[y * width + x] = 1 }
        }
        return SeamRegion(start: lo, width: width, height: height, mask: mask)
    }

    /// Restricts the right side to the right side of `previous`. This keeps the invariant
    /// frame index = number of seams the pixel lies right of.
    func nested(inside previous: SeamRegion) -> SeamRegion {
        let end = max(start + width, previous.start + previous.width)
        let newWidth = end - start
        var newMask = [UInt8](repeating: 0, count: newWidth * height)
        for y in 0..<height {
            for x in 0..<newWidth where isRight(start + x, y) && previous.isRight(start + x, y) {
                newMask[y * newWidth + x] = 1
            }
        }
        return SeamRegion(start: start, width: newWidth, height: height, mask: newMask)
    }
}

/// Raw-pointer view for parallel loops, avoiding refcount contention (see `PlacementView`).
nonisolated struct SeamRegionView {
    let start: Int
    let width: Int
    let mask: UnsafeBufferPointer<UInt8>

    @inline(__always)
    func isRight(_ x: Int, _ y: Int) -> Bool {
        if x < start { return false }
        if x >= start + width { return true }
        return mask[y * width + x - start] != 0
    }
}

nonisolated extension SeamRegion {
    /// Pointers are valid only inside `body`.
    static func withViews<R>(_ regions: [SeamRegion], _ body: (UnsafeBufferPointer<SeamRegionView>) -> R) -> R {
        func nest(_ index: Int, _ views: [SeamRegionView]) -> R {
            guard index < regions.count else { return views.withUnsafeBufferPointer(body) }
            let r = regions[index]
            return r.mask.withUnsafeBufferPointer { mask in
                nest(index + 1, views + [SeamRegionView(start: r.start, width: r.width, mask: mask)])
            }
        }
        return nest(0, [])
    }
}

