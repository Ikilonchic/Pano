import Foundation

nonisolated struct PyramidLevel: Sendable {
    let gray: FloatImage
    let gx: FloatImage
    let gy: FloatImage
    let mask: BinaryMask

    /// Value and both derivatives sharing one set of bilinear weights.
    @inline(__always)
    func sampleWithGradient(_ x: Float, _ y: Float) -> (value: Float, dx: Float, dy: Float) {
        let tap = BilinearTap(x: x, y: y, width: gray.width, height: gray.height)
        return (tap.interpolate(gray.data[tap.i00], gray.data[tap.i10], gray.data[tap.i01], gray.data[tap.i11]),
                tap.interpolate(gx.data[tap.i00], gx.data[tap.i10], gx.data[tap.i01], gx.data[tap.i11]),
                tap.interpolate(gy.data[tap.i00], gy.data[tap.i10], gy.data[tap.i01], gy.data[tap.i11]))
    }
}

nonisolated struct ImagePyramid: Sendable {
    let levels: [PyramidLevel]

    init(gray: FloatImage, mask: BinaryMask, minSide: Int) {
        var g = gray
        var m = ImageOps.erode(mask, radius: 2)
        var result: [PyramidLevel] = []
        while true {
            let (gx, gy) = ImageOps.gradients(g)
            result.append(PyramidLevel(gray: g, gx: gx, gy: gy, mask: m))
            if g.width / 2 < minSide || g.height / 2 < minSide { break }
            g = ImageOps.downsample(g)
            m = ImageOps.erode(ImageOps.downsample(m), radius: 1)
        }
        levels = result
    }
}
