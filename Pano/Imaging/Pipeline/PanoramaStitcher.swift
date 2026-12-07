// Panorama pipeline.
// Analysis (once per capture): cylindrical projection → pairwise alignment (gyro prior → Harris + BRIEF + RANSAC
// → Gauss–Newton with Huber loss on a pyramid) → canvas placement: three-angle rotation model with reprojection
// onto a level cylinder, or shift + roll with horizon straightening when that model is off or unreliable.
// Render (after every edit): exposure compensation → optimal seams (DP or graph cut, motion mask) → alignment
// along seams → blending → per-fragment corrections.

import Foundation
import simd

nonisolated enum PanoramaStitcher {

    /// Alignment runs at half resolution; Gauss–Newton's sub-pixel accuracy still gives ~0.1–0.2 px error at full
    /// size. Frames larger than 2K are aligned at quarter resolution, so that the alignment level stays in the
    /// size range the tuning below was chosen for and analysis time does not grow with the frame size.
    static func alignmentScale(for image: RGBAImage) -> Float {
        min(image.width, image.height) >= largeFrameSide ? 4 : 2
    }
    private static let largeFrameSide = 1800

    /// Size of the captured frames relative to 1080p, for frames larger than that (1 otherwise). Pixel-based
    /// render tuning (blending decay length, seam alignment search) is scaled by it, so that it covers the same
    /// part of the scene as at 1080p.
    static func detail(frameWidth: Int, frameHeight: Int) -> Float {
        max(1, Float(max(frameWidth, frameHeight)) / 1920)
    }
    /// Screening coefficient for blending at full resolution (decay length 1/√λ ≈ 220 px).
    static let defaultLambda: Float = 2e-5
    /// Pre-blur of the alignment pyramid base, pixels; shared with the live preview.
    static let pyramidSigma: Float = 0.7

    private enum Tuning {
        static let keypointsPerFrame = 600
        /// Minimum side of the coarsest alignment pyramid level.
        static let pyramidMinSide = 32
        /// Match search window around the gyro prior: fraction of frame size plus padding.
        static let gyroWindowFraction = SIMD2<Float>(0.2, 0.12)
        static let gyroWindowPadding: Float = 10
        /// RANSAC threshold (alignment-level pixels) and minimum inliers with/without a gyro prior.
        static let ransacThreshold: Float = 2
        static let minInliersWithPrior = 10
        static let minInliersWithoutPrior = 12
        /// Refinement is rejected if it moves the estimate by more than this fraction of frame width.
        static let maxRefinementJump: Float = 0.08
        /// Largest horizon tilt that is corrected (tangent of the angle).
        static let maxShear: Float = 0.3
    }

    // MARK: - Analysis

    static func analyze(frames: [CapturedFrame], options: StitchOptions = StitchOptions(),
                        progress: StitchProgress) throws -> AnalysisResult {
        guard frames.count >= 2 else { throw StitchError.notEnoughFrames }
        let focalLength = frames[0].focalLength
        var clock = StageClock()

        progress(.projection, .frames(frames.count))
        var warped = try warpAll(frames.map(\.image), focalLength: focalLength)
        clock.lap(.projection)

        progress(.alignment, .preparingFeatures)
        var (pairs, features) = try alignAll(frames: frames, warped: warped, options: options, progress: progress,
                                             clock: &clock)

        // Chained transforms T_{k+1} = T_k ∘ T_rel:
        //   φ_{k+1} = φ_k + Δφ_k,   o_{k+1} = o_k + R(φ_k)·t_k.
        var positions: [SIMD2<Float>] = []
        var angles: [Float] = []
        var origin = SIMD2<Float>.zero
        var phi: Float = 0
        for i in 0..<warped.count {
            if i > 0 {
                let t = pairs[i - 1].shift
                origin += SIMD2(cos(phi) * t.x - sin(phi) * t.y, sin(phi) * t.x + cos(phi) * t.y)
                phi += pairs[i - 1].angle
            }
            positions.append(origin)
            angles.append(phi)
        }
        // Three-angle model: frames are reprojected onto a common cylinder with a vertical world axis,
        // so the horizon is already level and frames are placed by translation only.
        if options.rotationModel,
           let rotations = RotationModel.estimate(warped: warped, keypoints: features.map(\.keypoints),
                                                  descriptors: features.map(\.descriptors), positions: positions,
                                                  angles: angles, focal: focalLength,
                                                  scale: alignmentScale(for: warped[0].image)) {
            // The cylindrical frames and alignment pyramids are released first: a second full set of frames is
            // about to be made. If reprojection fails, the cylindrical frames are simply projected again.
            warped = []
            features = []
            if let reprojected = RotationModel.reprojectAll(frames.map(\.image), rotations: rotations, focal: focalLength) {
                clock.lap(.rotationModel)
                return AnalysisResult(warped: reprojected.frames, pairs: pairs, positions: reprojected.positions,
                                      angles: [Float](repeating: 0, count: frames.count), shear: 0,
                                      timings: clock.timings, rotations: rotations.map(RotationModel.encode))
            }
            warped = try warpAll(frames.map(\.image), focalLength: focalLength)
        }
        let shear = options.straighten ? straighten(positions: positions, frameWidth: warped[0].image.width) : 0
        return AnalysisResult(warped: warped, pairs: pairs, positions: positions, angles: angles,
                              shear: shear, timings: clock.timings)
    }

    /// Reprojects with stored rotations (three-angle model), otherwise falls back to cylindrical projection.
    static func prepareFrames(_ images: [RGBAImage], focalLength: Float, rotations: [[Double]?]) throws -> [WarpedFrame] {
        let decoded = rotations.compactMap { $0.flatMap(RotationModel.decode) }
        if decoded.count == images.count, !images.isEmpty,
           let reprojected = RotationModel.reprojectAll(images, rotations: decoded, focal: focalLength) {
            return reprojected.frames
        }
        return try warpAll(images, focalLength: focalLength)
    }

    static func warpAll(_ images: [RGBAImage], focalLength: Float) throws -> [WarpedFrame] {
        let results = LockedArray<WarpedFrame>(count: images.count)
        DispatchQueue.concurrentPerform(iterations: images.count) { i in
            results[i] = CylindricalProjection.warp(images[i], focal: focalLength)
        }
        guard let warped = results.completeValues else { throw StitchError.emptyResult }
        return warped
    }

    /// Half-size row Y averages rows 2Y and 2Y+1, so it is full only if both are.
    static func halved(_ frame: WarpedFrame) -> WarpedFrame {
        let image = ImageOps.halfSize(frame.image)
        let lower = (frame.fullRows.lowerBound + 1) / 2
        let upper = min((frame.fullRows.upperBound - 1) / 2, image.height - 1)
        return WarpedFrame(image: image, fullRows: lower...max(lower, upper))
    }

    // MARK: - Render

    /// `frames` are cylindrical frames at `scale` relative to full size; `layouts` are in the same order.
    /// `detail` is the full frame size relative to 1080p (see `detail(frameWidth:frameHeight:)`).
    /// With `keepsSources` off the result has no `placements`, and the frames are released as soon as seam
    /// alignment has made its own copies, so blending runs with one set of frames in memory instead of two
    /// (provided the caller gives its frames away too).
    static func render(frames: consuming [WarpedFrame], layouts: [FrameLayout], shear: Float, lambda: Float,
                       scale: Float, detail: Float = 1, options: StitchOptions = StitchOptions(),
                       keepsSources: Bool = true, progress: StitchProgress? = nil) throws -> RenderResult {
        // Scale of pixel-based tuning relative to a full-size 1080p render.
        let tuningScale = scale * detail
        var clock = StageClock()

        var items: [(index: Int, placement: FramePlacement)] = []
        for (i, layout) in layouts.enumerated() where layout.included {
            let position = layout.position * scale
            items.append((i, FramePlacement(frame: frames[i], ox: position.x, oy: position.y,
                                            angle: layout.angle, shear: shear)))
        }
        guard !items.isEmpty else { throw StitchError.emptyResult }
        items.sort { $0.placement.ox < $1.placement.ox }
        let crop = try cropRect(items.map(\.placement), frameHeight: frames[0].image.height)
        frames = []

        progress?(.exposure, .includedFrames(items.count, total: layouts.count))
        let autoGains = items.count >= 2 && options.exposureCompensation
            ? ExposureCompensator.computeGains(items.map(\.placement), rows: crop.y0...(crop.y0 + crop.height - 1))
            : [SIMD3<Float>](repeating: SIMD3(1, 1, 1), count: items.count)
        // Seams and blending use uncorrected frames; per-fragment corrections are applied after
        // blending as a smooth layer (applyFragmentCorrections).
        var placements = items.enumerated().map { k, item in
            var placement = item.placement
            placement.gain = autoGains[k]
            return placement
        }
        let order = items.map(\.index)
        var rects = [FragmentRect?](repeating: nil, count: layouts.count)
        var gains = [SIMD3<Float>?](repeating: nil, count: layouts.count)
        for (k, item) in items.enumerated() {
            let p = item.placement
            let w = Float(p.frame.image.width), h = Float(p.frame.image.height)
            let yShift = -shear * (p.ox + w / 2)
            rects[item.index] = FragmentRect(x: (p.ox - Float(crop.x0)) / Float(crop.width),
                                             y: (p.oy + yShift - Float(crop.y0)) / Float(crop.height),
                                             width: w / Float(crop.width), height: h / Float(crop.height))
            gains[item.index] = autoGains[k]
        }
        items = []
        clock.lap(.exposure)

        progress?(.seams, .seams(max(0, placements.count - 1)))
        let seams = findSeams(placements, priorities: order.map { layouts[$0].priority },
                              crop: crop, method: options.seam, removeGhosts: options.removeGhosts,
                              needsCanvasMotion: options.blend == .feather)
        let regions = seams.regions
        clock.lap(.seams)

        // Frames are warped slightly near seams so that lines crossing a seam meet.
        var composed = placements
        if options.seamAlignment {
            composed = SeamAlignment.apply(placements, seams: regions, x0: crop.x0, y0: crop.y0,
                                           width: crop.width, height: crop.height, scale: tuningScale)
            clock.lap(.seamAlignment)
        }
        // From here on only geometry and gains of the placements are needed, and `composed` has the same.
        if !keepsSources { placements = [] }

        progress?(.blending, .blending(options.blend))
        let blended = PanoramaCompositor.compose(composed, seams: regions, x0: crop.x0, y0: crop.y0,
                                                 width: crop.width, height: crop.height,
                                                 lambda: lambda / max(tuningScale * tuningScale, 1e-6),
                                                 blend: options.blend, motion: seams.motion)
        let image = FragmentCorrections.apply(blended, placements: composed,
                                              layouts: order.map { layouts[$0] }, originX: crop.x0)
        clock.lap(.blending)

        return RenderResult(image: image, seamColumns: regions.map(\.firstRight), rects: rects, gains: gains,
                            timings: clock.timings, placements: placements,
                            originX: crop.x0, originY: crop.y0)
    }

    private struct CropRect {
        let x0: Int, y0: Int, width: Int, height: Int
    }

    /// Rows fully covered by all frames; if too few (strong tilt or vertical offset), the union of all frames' rows.
    private static func cropRect(_ placements: [FramePlacement], frameHeight: Int) throws -> CropRect {
        var top = -Float.infinity, bottom = Float.infinity
        var unionTop = Float.infinity, unionBottom = -Float.infinity
        for p in placements {
            let rows = p.fullCanvasRows
            top = max(top, rows.top)
            bottom = min(bottom, rows.bottom)
            unionTop = min(unionTop, rows.top)
            unionBottom = max(unionBottom, rows.bottom)
        }
        var y0 = Int(ceil(top)), y1 = Int(floor(bottom))
        if y1 - y0 < frameHeight / 2 {
            y0 = Int(ceil(unionTop))
            y1 = Int(floor(unionBottom))
        }
        let x0 = Int(ceil(placements.map(\.minX).min() ?? 0))
        let x1 = Int(floor(placements.map(\.maxX).max() ?? 0))
        let width = x1 - x0 + 1, height = y1 - y0 + 1
        guard width > 10, height > 10 else { throw StitchError.emptyResult }
        return CropRect(x0: x0, y0: y0, width: width, height: height)
    }

    /// Each seam is nested in the right part of the previous one. With `needsCanvasMotion` (feather blending)
    /// a canvas-wide motion mask (1 byte per pixel) is also returned so frames are not averaged there.
    private static func findSeams(_ placements: [FramePlacement], priorities: [Bool], crop: CropRect,
                                  method: SeamMethod, removeGhosts: Bool,
                                  needsCanvasMotion: Bool) -> (regions: [SeamRegion], motion: [UInt8]?) {
        var regions: [SeamRegion] = []
        let detectMotion = removeGhosts && placements.count > 1
        var canvasMotion = [UInt8](repeating: 0, count: detectMotion && needsCanvasMotion ? crop.width * crop.height : 0)
        for j in 0..<max(0, placements.count - 1) {
            let left = placements[j], right = placements[j + 1]
            let previous = regions.last
            var motion: MotionMask?
            if detectMotion {
                let start = max(Int(ceil(right.minX)) - crop.x0, 0)
                let end = min(Int(floor(left.maxX)) - crop.x0, crop.width - 1)
                if start < end {
                    let mask = GhostDetector.motionMask(left: left, right: right, canvasX0: crop.x0, canvasY0: crop.y0,
                                                        start: start, cols: end - start + 1, height: crop.height)
                    if !canvasMotion.isEmpty {
                        for y in 0..<crop.height {
                            for c in 0..<mask.width where mask.isSet(c, y) { canvasMotion[y * crop.width + start + c] = 1 }
                        }
                    }
                    motion = mask
                }
            }
            let region: SeamRegion
            if priorities[j] != priorities[j + 1] {
                // The whole overlap goes to the priority frame (e.g. to remove a person passing through one frame).
                let start = max(Int(ceil(right.minX)) - crop.x0, 0)
                let end = min(Int(floor(left.maxX)) - crop.x0 + 1, crop.width)
                let forced = priorities[j] ? end : start
                let lowerBound = previous?.firstRight.map { $0 + 1 }
                let column = (0..<crop.height).map { min(max(forced, lowerBound?[$0] ?? 0), crop.width) }
                let forcedRegion = SeamRegion.fromColumns(column, canvasWidth: crop.width)
                region = previous.map { forcedRegion.nested(inside: $0) } ?? forcedRegion
            } else if method == .graphCut {
                region = GraphCutSeamFinder.findSeam(left: left, right: right, canvasX0: crop.x0, canvasY0: crop.y0,
                                                     width: crop.width, height: crop.height, previous: previous,
                                                     motion: motion)
            } else {
                region = DynamicProgrammingSeamFinder.findSeam(left: left, right: right, canvasX0: crop.x0,
                                                               canvasY0: crop.y0, width: crop.width,
                                                               height: crop.height, previous: previous, motion: motion)
            }
            regions.append(region)
        }
        return (regions, canvasMotion.isEmpty ? nil : canvasMotion)
    }

    // MARK: - Single-pair refinement (editor)

    /// `initialShift` is in full-size pixels, in the reference frame's coordinates.
    static func refinePair(reference: WarpedFrame, moving: WarpedFrame, initialShift: SIMD2<Float>,
                           initialAngle: Float = 0, estimateRoll: Bool = true,
                           method: AlignmentMethod = .gaussNewton) -> AlignmentResult? {
        let s = alignmentScale(for: reference.image)
        let a = pyramid(for: reference), b = pyramid(for: moving)
        let result = method == .ecc
            ? DirectAligner.refineECC(reference: a, moving: b, initialShift: initialShift / s,
                                      initialAngle: initialAngle, startLevel: 1, estimateRoll: estimateRoll)
            : DirectAligner.refine(reference: a, moving: b, initialShift: initialShift / s,
                                   initialAngle: initialAngle, startLevel: 1, estimateRoll: estimateRoll)
        guard var refined = result else { return nil }
        refined.shift *= s
        return refined
    }

    private static func pyramid(for frame: WarpedFrame) -> ImagePyramid {
        var small = ImageOps.halfSize(frame.image)
        if alignmentScale(for: frame.image) > 2 { small = ImageOps.halfSize(small) }
        let (gray, mask) = ImageOps.grayAndMask(small)
        return ImagePyramid(gray: ImageOps.gaussianBlur(gray, sigma: pyramidSigma), mask: mask,
                            minSide: Tuning.pyramidMinSide)
    }

    // MARK: - Alignment

    /// Per-frame inputs of pairwise alignment, computed on the frame reduced by `alignmentScale`.
    struct FrameFeatures: Sendable {
        let pyramid: ImagePyramid
        let keypoints: [Keypoint]
        let descriptors: [BinaryDescriptor]
    }

    static func features(for frame: WarpedFrame) -> FrameFeatures {
        let pyramid = pyramid(for: frame)
        let base = pyramid.levels[0]
        let keypoints = FeatureDetector.detect(gray: base.gray, mask: base.mask, maxPoints: Tuning.keypointsPerFrame)
        return FrameFeatures(pyramid: pyramid, keypoints: keypoints,
                             descriptors: FeatureDetector.describe(gray: base.gray, keypoints: keypoints))
    }

    /// Shifts tₖ between frames k and k+1 in full-size pixels (ox_{k+1} = ox_k + tₖ),
    /// plus per-frame features for the three-angle model.
    private static func alignAll(frames: [CapturedFrame], warped: [WarpedFrame], options: StitchOptions,
                                 progress: StitchProgress,
                                 clock: inout StageClock) throws -> ([PairAlignment], [FrameFeatures]) {
        let s = alignmentScale(for: warped[0].image)
        let computed = LockedArray<FrameFeatures>(count: warped.count)
        DispatchQueue.concurrentPerform(iterations: warped.count) { i in
            computed[i] = features(for: warped[i])
        }
        guard let all = computed.completeValues else { throw StitchError.emptyResult }
        clock.lap(.features)

        var result: [PairAlignment] = []
        for k in 0..<(warped.count - 1) {
            progress(.alignment, .pair(index: k, count: warped.count - 1, source: nil))
            let a = all[k], b = all[k + 1]
            // Gyro prior: a yaw change Δψ shifts the frame by f·Δψ along the cylinder.
            var prior: SIMD2<Float>?
            if let yawA = frames[k].yaw, let yawB = frames[k + 1].yaw {
                prior = SIMD2(-frames[k].focalLength * Float(yawB - yawA) / s, 0)
            }
            guard let estimate = initialEstimate(a, b, prior: prior) else { throw StitchError.alignmentFailed(k) }

            let refined = refine(a, b, from: estimate.shift, startLevel: estimate.startLevel,
                                 method: options.alignment, estimateRoll: options.estimateRoll)
            let source = AlignmentSource(initial: estimate.source, refinement: refined == nil ? nil : options.alignment)
            let shift = refined?.shift ?? estimate.shift
            let angle = refined?.angle ?? 0
            let rms = refined?.rms
                ?? DirectAligner.residualRMS(reference: a.pyramid, moving: b.pyramid, shift: shift, angle: angle)
            progress(.alignment, .pair(index: k, count: warped.count - 1, source: source))
            result.append(PairAlignment(shift: shift * s, angle: angle, source: source, rms: rms))
        }
        clock.lap(.pairAlignment)
        return (result, all)
    }

    /// Variational refinement of an initial shift (alignment-level pixels) with the chosen method. nil when the
    /// method does no refinement, the solver fails, or the result strays too far from the estimate (divergence);
    /// the caller then keeps the estimate.
    static func refine(_ a: FrameFeatures, _ b: FrameFeatures, from estimate: SIMD2<Float>, startLevel: Int,
                       method: AlignmentMethod, estimateRoll: Bool) -> AlignmentResult? {
        let refined: AlignmentResult?
        switch method {
        case .gaussNewton:
            refined = DirectAligner.refine(reference: a.pyramid, moving: b.pyramid, initialShift: estimate,
                                           startLevel: startLevel, estimateRoll: estimateRoll)
        case .ecc:
            refined = DirectAligner.refineECC(reference: a.pyramid, moving: b.pyramid, initialShift: estimate,
                                              startLevel: startLevel, estimateRoll: estimateRoll)
        case .featuresOnly:
            refined = nil
        }
        let frameWidth = Float(a.pyramid.levels[0].gray.width)
        guard let refined, simd_length(refined.shift - estimate) < Tuning.maxRefinementJump * frameWidth else { return nil }
        return refined
    }

    /// Initial estimate in alignment-level pixels, in order of reliability: keypoints in a window around the gyro
    /// prior → keypoints over the whole frame → global correlation search → the gyro prior itself.
    static func initialEstimate(_ a: FrameFeatures, _ b: FrameFeatures, prior: SIMD2<Float>?)
        -> (shift: SIMD2<Float>, source: InitialEstimate, startLevel: Int)? {
        let base = a.pyramid.levels[0].gray
        let size = SIMD2<Float>(Float(base.width), Float(base.height))
        let levels = a.pyramid.levels.count
        if let prior {
            let window = Tuning.gyroWindowFraction * size + Tuning.gyroWindowPadding
            let matches = FeatureDetector.match(query: a.keypoints, queryDescriptors: a.descriptors,
                                                train: b.keypoints, trainDescriptors: b.descriptors,
                                                expectedShift: prior, window: window)
            if let t = RobustEstimator.translation(query: a.keypoints, train: b.keypoints, matches: matches,
                                                   threshold: Tuning.ransacThreshold,
                                                   minInliers: Tuning.minInliersWithPrior) {
                return (t.shift, .features, 2)
            }
        }
        let matches = FeatureDetector.match(query: a.keypoints, queryDescriptors: a.descriptors,
                                            train: b.keypoints, trainDescriptors: b.descriptors, expectedShift: nil)
        if let t = RobustEstimator.translation(query: a.keypoints, train: b.keypoints, matches: matches,
                                               threshold: Tuning.ransacThreshold,
                                               minInliers: Tuning.minInliersWithoutPrior) {
            return (t.shift, .features, 2)
        }
        if let shift = DirectAligner.coarseSearch(reference: a.pyramid, moving: b.pyramid) {
            return (shift, .correlation, max(levels - 2, 0))
        }
        if let prior {
            return (prior, .gyroscope, max(levels - 1, 0))
        }
        return nil
    }

    /// Least-squares line oy = k·x + c through frame centers. Canvas rows are then shifted by −k·X, equally for
    /// all frames in a column, so relative alignment in overlaps is unchanged.
    static func straighten(positions: [SIMD2<Float>], frameWidth: Int) -> Float {
        guard positions.count >= 3 else { return 0 }
        let xs = positions.map { Double($0.x + Float(frameWidth) / 2) }
        let ys = positions.map { Double($0.y) }
        let line = LinearAlgebra.fitLine(x: xs, y: ys)
        return min(max(Float(line.slope), -Tuning.maxShear), Tuning.maxShear)
    }
}
