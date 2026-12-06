import CoreGraphics

/// Live-stitching queue; frames are added one at a time, in capture order.
actor LivePreviewSession {
    private var stitcher: LivePreviewStitcher?

    func reset() {
        stitcher = nil
    }

    /// Adds a frame thumbnail; returns the updated mosaic and the parallax factor
    /// (image shift relative to the gyro prediction; nil until measured).
    func add(_ thumbnail: RGBAImage, focalLength: Float, frameHeight: Int,
             yaw: Double?) -> (mosaic: CGImage?, parallaxScale: Float?) {
        let stitcher = self.stitcher ?? LivePreviewStitcher(focalLength: focalLength, frameHeight: frameHeight)
        self.stitcher = stitcher
        let mosaic = stitcher.add(thumbnail, yaw: yaw)?.makeCGImage()
        return (mosaic, stitcher.parallaxScale)
    }
}
