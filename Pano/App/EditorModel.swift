import SwiftUI
import Observation
import simd

@Observable
final class EditorModel: Identifiable {

    enum Mode: Int, CaseIterable, Identifiable {
        case fragments, seams
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .fragments: return String(localized: "Fragments")
            case .seams: return String(localized: "Seams")
            }
        }
    }

    enum AdjustScope: Int, CaseIterable, Identifiable {
        case panorama, fragment
        var id: Int { rawValue }
    }

    enum FragmentParameter: Int, CaseIterable, Identifiable {
        case horizontal, vertical, roll, exposure
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .horizontal: return String(localized: "Horizontal")
            case .vertical: return String(localized: "Vertical")
            case .roll: return String(localized: "Roll")
            case .exposure: return String(localized: "Exposure")
            }
        }
        /// Slider range: full-resolution pixels, degrees, or log₂ of the exposure multiplier.
        var limit: Float {
            switch self {
            case .horizontal, .vertical: return 60
            case .roll: return 3
            case .exposure: return 1
            }
        }
        var step: Float {
            switch self {
            case .horizontal, .vertical: return 0.5
            case .roll, .exposure: return 0.01
            }
        }
    }

    /// Preview renders use half-size frames; quarter-size for frames of 4K and above, so that an edit is
    /// still shown quickly.
    nonisolated static func previewScale(for project: PanoProject) -> Float { project.detail >= 2 ? 0.25 : 0.5 }
    static let thumbnailHeight = 128
    static let geometryDebounce = Duration.milliseconds(120)
    private static let adjustmentDebounce = Duration.milliseconds(60)
    private static let fragmentAdjustmentDebounce = Duration.milliseconds(150)

    let id = UUID()
    private(set) var project: PanoProject
    private(set) var previewImage: UIImage?
    private(set) var baselineImage: UIImage?
    private(set) var previewSeams: [[Int]] = []
    private(set) var previewSize = CGSize(width: 1, height: 1)
    /// In capture order; nil where a thumbnail couldn't be created.
    private(set) var thumbnails: [UIImage?] = []
    private(set) var isLoading = true
    /// The source frames couldn't be read: nothing can be rendered or saved, so editing stays locked.
    private(set) var loadFailed = false
    private(set) var isRendering = false
    private(set) var isSaving = false
    private(set) var isRefining = false
    private(set) var hasUnsavedChanges = false
    var selected = 0
    var mode: Mode = .fragments
    var parameter: FragmentParameter = .horizontal
    var message: String?

    private(set) var adjustScope: AdjustScope = .panorama
    private(set) var adjustTool: AdjustmentTool = .contrast
    @ObservationIgnored private var adjustSnapshot: (project: PanoProject, hadUnsavedChanges: Bool)?

    @ObservationIgnored private var warped: [WarpedFrame] = []
    @ObservationIgnored private var previewWarped: [WarpedFrame] = []
    /// Preview before panorama-wide adjustments; only the adjustments are recomputed from it.
    @ObservationIgnored private var composite: RGBAImage?
    private var compositeImage: UIImage?
    @ObservationIgnored private var needsFullRender = false
    @ObservationIgnored private var needsAdjustment = false
    @ObservationIgnored private var renderInFlight = false
    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    /// Bumped on every edit so a save can tell whether the project changed while it ran.
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private let onSaved: (PanoProject) -> Void

    init(project: PanoProject, onSaved: @escaping (PanoProject) -> Void) {
        self.project = project
        self.onSaved = onSaved
    }

    var canEdit: Bool { !isLoading && !loadFailed }

    // MARK: - Loading

    func load() {
        let project = self.project
        let thumbnailHeight = Self.thumbnailHeight
        Task.detached(priority: .userInitiated) { [self] in
            let baseline = UIImage(contentsOfFile: ProjectStore.resultURL(for: project.id).path)
            await MainActor.run {
                self.baselineImage = baseline
                if self.previewImage == nil { self.previewImage = baseline }
            }
            do {
                let frames = try ProjectStore.loadFrames(project)
                let warped = try PanoramaStitcher.prepareFrames(frames, focalLength: project.focalLength,
                                                                rotations: project.frames.map(\.rotation))
                let halves = warped.map(PanoramaStitcher.halved)
                let preview = Self.previewScale(for: project) < 0.5 ? halves.map(PanoramaStitcher.halved) : halves
                let thumbnails = frames.map {
                    ImageOps.resized($0, height: thumbnailHeight).makeCGImage().map(UIImage.init(cgImage:))
                }
                await MainActor.run {
                    self.warped = warped
                    self.previewWarped = preview
                    self.thumbnails = thumbnails
                    self.isLoading = false
                    self.requestRender(after: .zero)
                }
            } catch {
                await MainActor.run {
                    self.message = error.localizedDescription
                    self.loadFailed = true
                    self.isLoading = false
                }
            }
        }
    }

    // MARK: - Preview

    /// Full preview re-render (geometry, exposure, fragment adjustments).
    func requestRender(after delay: Duration = EditorModel.geometryDebounce) {
        guard !previewWarped.isEmpty else { return }
        needsFullRender = true
        schedule(after: delay)
    }

    /// Panorama-wide adjustments only: reuses the cached composite without restitching.
    func requestAdjustmentPreview() {
        guard !previewWarped.isEmpty else { return }
        needsAdjustment = true
        schedule(after: Self.adjustmentDebounce)
    }

    private func schedule(after delay: Duration) {
        isRendering = true
        debounceTask?.cancel()
        debounceTask = Task { [self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await processRenderQueue()
        }
    }

    /// At most one render runs at a time; requests arriving meanwhile are coalesced into the next one.
    private func processRenderQueue() async {
        guard !renderInFlight else { return }
        renderInFlight = true
        while needsFullRender || needsAdjustment {
            if needsFullRender || composite == nil {
                needsFullRender = false
                needsAdjustment = false
                await renderPreview()
            } else if let composite {
                needsAdjustment = false
                let adjustments = project.adjustments
                let image = await Task.detached(priority: .userInitiated) {
                    ImageAdjuster.apply(composite, adjustments).makeCGImage()
                }.value
                previewImage = image.map(UIImage.init(cgImage:))
            }
        }
        renderInFlight = false
        isRendering = false
    }

    private func renderPreview() async {
        let frames = previewWarped, project = self.project, scale = Self.previewScale(for: project)
        let result = await Task.detached(priority: .userInitiated) { () -> (RenderResult, RGBAImage)? in
            guard let render = try? PanoramaStitcher.render(frames: frames, layouts: project.frames.map(\.layout),
                                                            shear: project.shear, lambda: project.lambda,
                                                            scale: scale, detail: project.detail,
                                                            options: project.options) else { return nil }
            return (render, ImageAdjuster.apply(render.image, project.adjustments))
        }.value
        guard let (render, adjusted) = result else {
            message = String(localized: "Couldn’t stitch the panorama with the current settings.")
            return
        }
        composite = render.image
        compositeImage = render.image.makeCGImage().map(UIImage.init(cgImage:))
        previewImage = adjusted.makeCGImage().map(UIImage.init(cgImage:))
        previewSeams = render.seamColumns
        previewSize = CGSize(width: render.image.width, height: render.image.height)
        for i in self.project.frames.indices {
            self.project.frames[i].rect = render.rects[i]
            if let gain = render.gains[i] { self.project.frames[i].autoGain = gain }
        }
    }

    /// "Before" image in the editor: the last saved result.
    var savedImage: UIImage? { baselineImage ?? previewImage }

    /// "Before" image on the adjust screen: the panorama without panorama-wide adjustments.
    var imageBeforeAdjustments: UIImage? { compositeImage ?? previewImage }

    // MARK: - Fragment edits

    var selectedRecord: FrameRecord { project.frames[selected] }

    func select(_ index: Int) {
        guard project.frames.indices.contains(index) else { return }
        selected = index
    }

    /// In slider units.
    func value(of parameter: FragmentParameter) -> Float {
        let record = selectedRecord
        switch parameter {
        case .horizontal: return record.manualDX
        case .vertical: return record.manualDY
        case .roll: return record.manualAngle * 180 / .pi
        case .exposure: return log2(record.exposureGain)
        }
    }

    func setValue(_ value: Float, of parameter: FragmentParameter) {
        let v = (value / parameter.step).rounded() * parameter.step
        guard v != self.value(of: parameter) else { return }
        switch parameter {
        case .horizontal: project.frames[selected].manualDX = v
        case .vertical: project.frames[selected].manualDY = v
        case .roll: project.frames[selected].manualAngle = v * .pi / 180
        case .exposure: project.frames[selected].exposureGain = pow(2, v)
        }
        // A position moved by hand is no longer the one the refinement measured.
        if parameter != .exposure { project.frames[selected].manualRefinement = nil }
        didEdit()
    }

    func resetPosition() {
        project.frames[selected].manualDX = 0
        project.frames[selected].manualDY = 0
        project.frames[selected].manualAngle = 0
        project.frames[selected].manualRefinement = nil
        didEdit()
    }

    var selectedHasManualPosition: Bool { selectedRecord.hasManualPosition }

    func toggleIncluded() {
        let record = project.frames[selected]
        if record.included && project.includedCount <= 1 {
            message = String(localized: "At least one fragment must stay in the panorama.")
            return
        }
        project.frames[selected].included.toggle()
        didEdit()
    }

    func togglePriority() {
        project.frames[selected].priority.toggle()
        didEdit()
    }

    private func didEdit(geometry: Bool = true) {
        hasUnsavedChanges = true
        revision += 1
        if geometry { requestRender() }
    }

    /// Variational refinement from the current (manual) position against the nearest neighbour.
    func refineSelected() {
        guard !warped.isEmpty, !isRefining else { return }
        let movingIndex = selected
        let moving = project.frames[movingIndex]
        let candidates = project.frames.indices.filter { $0 != movingIndex && project.frames[$0].included }
        guard let referenceIndex = candidates.min(by: {
            abs(project.frames[$0].x - moving.x) < abs(project.frames[$1].x - moving.x)
        }) else {
            message = String(localized: "There is no neighbouring fragment to refine against.")
            return
        }
        let reference = project.frames[referenceIndex]
        // Initial guess in the reference frame's coordinates: t = R(−φ_ref)·(o_mov − o_ref).
        let phiRef = reference.angle
        let offset = SIMD2(moving.x - reference.x, moving.y - reference.y)
        let initialShift = SIMD2(cos(phiRef) * offset.x + sin(phiRef) * offset.y,
                                 -sin(phiRef) * offset.x + cos(phiRef) * offset.y)
        let initialAngle = moving.angle - phiRef
        let referenceFrame = warped[referenceIndex], movingFrame = warped[movingIndex]
        let estimateRoll = project.options.estimateRoll
        let method: AlignmentMethod = project.options.alignment == .ecc ? .ecc : .gaussNewton
        isRefining = true
        Task.detached(priority: .userInitiated) { [self] in
            let result = PanoramaStitcher.refinePair(reference: referenceFrame, moving: movingFrame,
                                                     initialShift: initialShift, initialAngle: initialAngle,
                                                     estimateRoll: estimateRoll, method: method)
            await MainActor.run {
                self.isRefining = false
                guard let result else {
                    self.message = String(localized: "Refinement didn’t converge: the overlap is too small or the position is too far off.")
                    return
                }
                // o_mov = o_ref + R(φ_ref)·t,   φ_mov = φ_ref + Δφ
                let t = result.shift
                let ox = reference.x + cos(phiRef) * t.x - sin(phiRef) * t.y
                let oy = reference.y + sin(phiRef) * t.x + cos(phiRef) * t.y
                self.project.frames[movingIndex].manualDX = ox - moving.autoX
                self.project.frames[movingIndex].manualDY = oy - moving.autoY
                self.project.frames[movingIndex].manualAngle = phiRef + result.angle - moving.autoAngle
                // The automatic pair alignment stays untouched: it is what the measurements report.
                self.project.frames[movingIndex].manualRefinement = ManualRefinement(
                    method: method, referenceIndex: referenceIndex, angle: result.angle, rms: result.rms)
                self.didEdit()
            }
        }
    }

    // MARK: - Adjustments

    func beginAdjusting() {
        adjustSnapshot = (project, hasUnsavedChanges)
        if !selectedRecord.included || !adjustTool.allowsFragmentScope { adjustScope = .panorama }
    }

    /// Changes stay in the project, unsaved.
    func finishAdjusting() {
        adjustSnapshot = nil
    }

    /// A panorama-only tool moves the target back to the whole panorama.
    func selectAdjustTool(_ tool: AdjustmentTool) {
        adjustTool = tool
        if !tool.allowsFragmentScope { adjustScope = .panorama }
    }

    /// nil selects the whole panorama. Panorama-only tools switch to Exposure when a fragment is selected.
    func selectAdjustTarget(fragment index: Int?) {
        guard let index else {
            adjustScope = .panorama
            return
        }
        guard project.frames.indices.contains(index), project.frames[index].included else { return }
        selected = index
        adjustScope = .fragment
        if !adjustTool.allowsFragmentScope { adjustTool = .exposure }
    }

    func cancelAdjusting() {
        if let snapshot = adjustSnapshot {
            let fragmentChanged = zip(snapshot.project.frames, project.frames).contains { $0.adjustments != $1.adjustments }
            project = snapshot.project
            hasUnsavedChanges = snapshot.hadUnsavedChanges
            revision += 1
            if fragmentChanged { requestRender(after: .zero) } else { requestAdjustmentPreview() }
        }
        adjustSnapshot = nil
    }

    func adjustmentValue(_ tool: AdjustmentTool) -> Float {
        adjustScope == .panorama ? project.adjustments[tool] : project.frames[selected].adjustments[tool]
    }

    func setAdjustment(_ tool: AdjustmentTool, _ value: Float) {
        if adjustScope == .panorama {
            project.adjustments[tool] = value
            didEdit(geometry: false)
            requestAdjustmentPreview()
        } else {
            project.frames[selected].adjustments[tool] = value
            didEdit(geometry: false)
            requestRender(after: Self.fragmentAdjustmentDebounce)
        }
    }

    // MARK: - Saving

    /// Renders at full resolution and saves. Edits made during the save stay unsaved and are not
    /// overwritten by the saved version.
    func save(completion: (() -> Void)? = nil) {
        guard !warped.isEmpty, !isSaving else { completion?(); return }
        isSaving = true
        let frames = warped, snapshot = project, savedRevision = revision
        Task.detached(priority: .userInitiated) { [self] in
            do {
                let render = try PanoramaStitcher.render(frames: frames, layouts: snapshot.frames.map(\.layout),
                                                         shear: snapshot.shear, lambda: snapshot.lambda, scale: 1,
                                                         detail: snapshot.detail, options: snapshot.options)
                let image = ImageAdjuster.apply(render.image, snapshot.adjustments)
                var updated = snapshot
                updated.apply(render)
                updated.modificationDate = Date()
                updated.edited = true
                try ProjectStore.saveEdited(updated, result: image)
                let preview = image.makeCGImage().map(UIImage.init(cgImage:))
                let saved = updated
                await MainActor.run {
                    self.baselineImage = preview
                    self.isSaving = false
                    if self.revision == savedRevision {
                        self.project = saved
                        self.hasUnsavedChanges = false
                    }
                    self.onSaved(saved)
                    completion?()
                }
            } catch {
                await MainActor.run {
                    self.isSaving = false
                    self.message = error.localizedDescription
                }
            }
        }
    }
}
