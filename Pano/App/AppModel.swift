import SwiftUI
import Observation
import AVFoundation
import PhotosUI
import os

/// Everything that belongs to one capture. A new capture starts from a fresh value, so nothing can be
/// left over from the previous one.
struct CaptureState {
    var frames: [CapturedFrame] = []
    var thumbnails: [UIImage] = []
    /// Low-resolution mosaic of the frames captured so far (live stitching).
    var livePreview: UIImage?
    var guidance = CaptureGuidance()
    var grabInFlight = false
    /// First frame waits until the position is valid.
    var firstShotPending = false
    var turnFurtherHint = false
    var log = CaptureLog()
}

@Observable
final class AppModel {

    enum Phase: Equatable {
        case ready, capturing, processing
    }

    /// Kept apart from `Phase`: the library and photo import work without a camera.
    enum CameraAvailability: Equatable {
        case starting, available, accessDenied, missing
    }

    /// Outcome of the last save to Photos; the viewer of that project shows and clears it.
    struct PhotoSaveOutcome: Equatable {
        let projectID: UUID
        /// nil on success.
        let errorText: String?
    }

    /// Delay after locking exposure before the first frame, seconds.
    private static let exposureSettleDelay = 0.3
    private static let captureThumbnailHeight = 160
    private static let turnFurtherHintDuration = 2.0
    /// How long an error stays on the camera screen, seconds.
    private static let errorDisplayDuration = 6.0
    private nonisolated static let logger = Logger(subsystem: "Pano", category: "AppModel")

    // MARK: - State
    private(set) var phase: Phase = .ready
    private(set) var cameraAvailability: CameraAvailability = .starting
    private(set) var errorMessage: String? {
        didSet { scheduleErrorDismissal() }
    }
    var showHelp = false
    private(set) var photoSaveOutcome: PhotoSaveOutcome?

    // MARK: - Capture state
    private var capture = CaptureState()

    var frameCount: Int { capture.frames.count }
    var captureThumbnails: [UIImage] { capture.thumbnails }
    var livePreview: UIImage? { capture.livePreview }
    var turnFurtherHint: Bool { capture.turnFurtherHint }
    var sweptDegrees: Int { capture.guidance.sweptDegrees }
    var nextShotProgress: Double { capture.guidance.nextShotProgress }
    var turnSign: Double { capture.guidance.turnSign }
    var turnDirectionKnown: Bool { capture.guidance.turnDirectionKnown }
    var closeRange: Bool { capture.guidance.closeRange }
    var levelDeviation: DeviceTilt? { capture.guidance.levelDeviation }
    var captureIssue: CaptureIssue? { capture.guidance.issue }

    // MARK: - Navigation
    var showLibrary = false {
        didSet {
            updateCameraActivity()
            // Nobody is left to show it; a later viewer must not report an old save.
            if !showLibrary { photoSaveOutcome = nil }
        }
    }
    var libraryPath: [UUID] = []
    /// The editor is always dark, regardless of the app theme.
    var editorVisible = false
    /// Project whose technical info is shown right after processing.
    var pendingInfoProject: UUID?

    let camera = CameraController()
    let settings = AppSettings()
    let library = ProjectLibrary()
    let processing = ProcessingProgress()

    var maxFrames: Int { settings.values.frameLimit }
    var autoCapture: Bool {
        get { settings.values.autoCapture }
        set { settings.values.autoCapture = newValue }
    }
    var motionAvailable: Bool { motion.isAvailable }
    var cameraReady: Bool { cameraAvailability == .available }

    /// Why there is no camera picture; nil while it is starting or working.
    var cameraUnavailableText: String? {
        switch cameraAvailability {
        case .accessDenied: return String(localized: "No camera access. Allow it in Settings.")
        case .missing: return String(localized: "The camera is not available on this device.")
        case .starting, .available: return nil
        }
    }

    @ObservationIgnored private let motion = MotionTracker()
    /// Live sensor state; it outlives a capture, unlike `capture`.
    @ObservationIgnored private var currentTilt: DeviceTilt?
    @ObservationIgnored private var tilted = false
    @ObservationIgnored private var turnFurtherTask: Task<Void, Never>?
    @ObservationIgnored private let livePreviewSession = LivePreviewSession()
    /// Tail of the live-stitching queue; each task awaits the previous one.
    @ObservationIgnored private var livePreviewTask: Task<Void, Never>?
    /// Bumped whenever `capture` is replaced, so frames, timers and preview results that were still
    /// in flight for the previous capture are dropped.
    @ObservationIgnored private var captureGeneration = 0
    @ObservationIgnored private var scenePhase: ScenePhase = .active
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?
    @ObservationIgnored private var errorDismissTask: Task<Void, Never>?
    @ObservationIgnored private var processingBackgroundTask = UIBackgroundTaskIdentifier.invalid

    // MARK: - Lifecycle

    func start() async {
        library.reload()
        motion.onSample = { [weak self] sample in self?.handleMotion(sample) }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.wasInterruptedNotification, object: camera.session, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.cameraWasInterrupted() }
        }
        await startCamera()
    }

    private func startCamera() async {
        guard await camera.requestAccess() else {
            cameraAvailability = .accessDenied
            return
        }
        guard await camera.prepare(resolution: settings.values.resolution) else {
            cameraAvailability = .missing
            return
        }
        cameraAvailability = .available
        updateCameraActivity()
    }

    func scenePhaseChanged(_ newPhase: ScenePhase) {
        scenePhase = newPhase
        if newPhase == .background && phase == .capturing {
            cancelCapture()
            errorMessage = String(localized: "Capture was interrupted.")
        }
        if newPhase == .active && cameraUnavailableText != nil {
            // Camera permission may have just been granted in Settings.
            Task { await startCamera() }
        } else {
            updateCameraActivity()
        }
        scheduleErrorDismissal()
    }

    /// Camera and gyro run only while the capture screen is visible, to save power and stay out of
    /// the way of processing and the editor.
    private func updateCameraActivity() {
        guard cameraReady else { return }
        // A capture in progress keeps its sensors through a short inactive state (Control Center,
        // a system alert): a stopped gyro would miss the rotation made meanwhile.
        let sceneAllows = scenePhase == .active || (scenePhase == .inactive && phase == .capturing)
        let cameraVisible = sceneAllows && !showLibrary && (phase == .ready || phase == .capturing)
        camera.setRunning(cameraVisible)
        if cameraVisible { motion.start() } else { motion.stop() }
    }

    private func cameraWasInterrupted() {
        camera.cancelGrab()
        if phase == .capturing {
            cancelCapture()
            errorMessage = String(localized: "Capture was interrupted.")
        }
    }

    /// The countdown runs only while the app is active, so an error set in the background is still
    /// there when the user returns.
    private func scheduleErrorDismissal() {
        errorDismissTask?.cancel()
        guard errorMessage != nil, scenePhase == .active else { return }
        errorDismissTask = Task {
            try? await Task.sleep(for: .seconds(Self.errorDisplayDuration))
            guard !Task.isCancelled else { return }
            errorMessage = nil
        }
    }

    func openLatest() {
        guard let latest = library.projects.first else { return }
        libraryPath = [latest.id]
        showLibrary = true
    }

    func openLibrary() {
        libraryPath = []
        showLibrary = true
    }

    func deleteAllProjects() {
        libraryPath = []
        Task { await library.deleteAll() }
    }

    func setResolution(_ resolution: CaptureResolution) {
        settings.values.resolution = resolution
        camera.setResolution(resolution)
    }

    func resetSettings() {
        settings.reset()
        camera.setResolution(settings.values.resolution)
    }

    // MARK: - Motion

    private func handleMotion(_ sample: MotionSample) {
        let tilt = DeviceTilt(gravity: sample.gravity)
        currentTilt = tilt
        tilted = CaptureGuidance.isTilted(tilt, wasTilted: tilted)
        guard phase == .capturing else {
            capture.guidance.updateBeforeCapture(tilt: tilt, tilted: tilted, ready: phase == .ready)
            return
        }
        if settings.values.developerMode && settings.values.developerMotionLog {
            capture.log.record(sample)
        }
        let shotDue = capture.guidance.update(sample, tilt: tilt, tilted: tilted, overlap: settings.values.overlap,
                                              autoCapture: autoCapture, awaitingFirstShot: capture.firstShotPending)
        guard captureIssue == nil, !capture.grabInFlight else { return }
        if capture.firstShotPending {
            capture.firstShotPending = false
            grab()
        } else if autoCapture && shotDue {
            grab()
        }
    }

    /// Frame geometry for the level line: the first frame's once captured, otherwise from the camera format.
    var levelGeometry: (focalLength: Double, width: Int, height: Int) {
        if let first = capture.guidance.firstFrame { return (first.focalLength, first.width, first.height) }
        let resolution = settings.values.resolution
        return (Double(camera.focalLength(longSide: resolution.longSide)), resolution.shortSide, resolution.longSide)
    }

    // MARK: - Capture

    private func resetCaptureState() {
        turnFurtherTask?.cancel()
        camera.cancelGrab()
        captureGeneration += 1
        capture = CaptureState()
        enqueueLivePreview { session in await session.reset() }
    }

    private func enqueueLivePreview(_ work: @escaping @Sendable (LivePreviewSession) async -> Void) {
        let previous = livePreviewTask, session = livePreviewSession
        livePreviewTask = Task.detached(priority: .utility) {
            await previous?.value
            await work(session)
        }
    }

    func startCapture() {
        guard phase == .ready, cameraReady else { return }
        resetCaptureState()
        errorMessage = nil
        camera.lockCaptureSettings()
        phase = .capturing
        let generation = captureGeneration
        Task {
            try? await Task.sleep(for: .seconds(Self.exposureSettleDelay))
            guard generation == captureGeneration, capture.frames.isEmpty else { return }
            // The first frame is taken once the position is valid (see handleMotion).
            if captureIssue == nil { grab() } else { capture.firstShotPending = true }
        }
    }

    func shoot() {
        guard phase == .capturing, !capture.grabInFlight, capture.frames.count < maxFrames else { return }
        if captureIssue != nil {
            if settings.values.haptics { UINotificationFeedbackGenerator().notificationOccurred(.error) }
            return
        }
        if motion.isAvailable,
           capture.guidance.isManualTurnTooSmall(currentYaw: motion.yaw, overlap: settings.values.overlap) {
            if settings.values.haptics { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
            capture.turnFurtherHint = true
            turnFurtherTask?.cancel()
            turnFurtherTask = Task {
                try? await Task.sleep(for: .seconds(Self.turnFurtherHintDuration))
                guard !Task.isCancelled else { return }
                capture.turnFurtherHint = false
            }
            return
        }
        grab()
    }

    private func grab() {
        guard phase == .capturing, !capture.grabInFlight, capture.frames.count < maxFrames else { return }
        capture.grabInFlight = true
        let generation = captureGeneration
        camera.grabFrame { [self] frame in
            Task { @MainActor in await self.frameArrived(frame, generation: generation) }
        }
    }

    private func frameArrived(_ frame: CapturedCameraFrame?, generation: Int) async {
        guard generation == captureGeneration else { return }
        guard let frame else {
            capture.grabInFlight = false
            return
        }
        // Read as soon as the frame arrives, before the thumbnail is made: the gyro keeps turning.
        let yaw: Double? = motion.isAvailable ? motion.yaw : nil
        let thumbnailHeight = Self.captureThumbnailHeight
        let (small, thumbnail) = await Task.detached(priority: .userInitiated) {
            let small = ImageOps.resized(frame.image, height: thumbnailHeight)
            return (small, small.makeCGImage().map(UIImage.init(cgImage:)))
        }.value
        guard generation == captureGeneration else { return }
        didGrab(frame, small: small, thumbnail: thumbnail, yaw: yaw)
    }

    private func didGrab(_ frame: CapturedCameraFrame, small: RGBAImage, thumbnail: UIImage?, yaw: Double?) {
        capture.grabInFlight = false
        capture.frames.append(CapturedFrame(image: frame.image, focalLength: frame.focalLength, yaw: yaw))
        let shotYaw = yaw ?? motion.yaw
        if capture.frames.count == 1 {
            let first = CaptureGuidance.FirstFrame(tilt: currentTilt, yaw: yaw, focalLength: Double(frame.focalLength),
                                                   width: frame.image.width, height: frame.image.height,
                                                   exposureSeconds: frame.exposureDuration)
            capture.guidance.recordFirstFrame(first, shotYaw: shotYaw)
        } else {
            capture.guidance.recordFrame(isSecond: capture.frames.count == 2, yaw: yaw, shotYaw: shotYaw)
        }
        capture.turnFurtherHint = false
        if settings.values.developerMode {
            capture.log.recordFrame(frame, index: capture.frames.count - 1, yaw: yaw, autoCapture: autoCapture)
        }
        if let thumbnail { capture.thumbnails.append(thumbnail) }
        updateLivePreview(with: small, frame: frame, yaw: yaw)
        if settings.values.haptics {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        if capture.frames.count >= maxFrames {
            finishCapture()
        }
    }

    private func updateLivePreview(with small: RGBAImage, frame: CapturedCameraFrame, yaw: Double?) {
        let generation = captureGeneration
        let focalLength = frame.focalLength, frameHeight = frame.image.height
        enqueueLivePreview { [self] session in
            let result = await session.add(small, focalLength: focalLength, frameHeight: frameHeight, yaw: yaw)
            await MainActor.run {
                guard captureGeneration == generation else { return }
                if let mosaic = result.mosaic { capture.livePreview = UIImage(cgImage: mosaic) }
                if let scale = result.parallaxScale { capture.guidance.setMeasuredParallax(Double(scale)) }
            }
        }
    }

    func cancelCapture() {
        guard phase == .capturing else { return }
        camera.unlockCaptureSettings()
        resetCaptureState()
        phase = .ready
    }

    func finishCapture() {
        guard phase == .capturing else { return }
        camera.unlockCaptureSettings()
        guard capture.frames.count >= 2 else {
            resetCaptureState()
            phase = .ready
            errorMessage = String(localized: "At least two frames are needed.")
            return
        }
        let finished = capture
        let sweep = finished.guidance.sweptDegrees
        let values = settings.values
        let metadata = values.developerMode
            ? finished.log.metadata(frameCount: finished.frames.count, sweepDegrees: sweep, settings: values) : nil
        let motionLog = values.developerMode && values.developerMotionLog ? finished.log.motion : nil
        resetCaptureState()
        startProcessing(frames: finished.frames, sweepDegrees: Double(sweep), thumbnails: finished.thumbnails,
                        preview: finished.livePreview,
                        subtitle: String(localized: "\(String.frameCount(finished.frames.count)) · \(sweep)° · you can leave the app"),
                        captureMetadata: metadata, motionLog: motionLog)
    }

    // MARK: - Import from Photos

    /// Frames are used in the order the photos were picked.
    func importPhotos(_ items: [PhotosPickerItem]) {
        guard phase == .ready, !items.isEmpty else { return }
        errorMessage = nil
        processing.begin(thumbnails: [], subtitle: String(localized: "Loading photos…"))
        // Before the library closes, so the camera is not started for a moment in between.
        phase = .processing
        showLibrary = false
        // More photos than the frame limit of the chosen size are loaded smaller, so they still fit in memory.
        let resolution = settings.values.resolution
        let maxPixelSize = items.count <= resolution.frameLimit ? resolution.longSide
            : min(resolution.longSide, CaptureResolution.qhd1440.longSide)
        let thumbnailHeight = Self.captureThumbnailHeight
        Task {
            do {
                var photos: [Data] = []
                for item in items {
                    guard let data = try await item.loadTransferable(type: Data.self) else {
                        throw PhotoImport.ImportError.cannotRead(photos.count)
                    }
                    photos.append(data)
                }
                let (frames, thumbnails) = try await Task.detached(priority: .userInitiated) {
                    let frames = try PhotoImport.frames(from: photos, maxPixelSize: maxPixelSize)
                    let thumbnails = frames.compactMap {
                        ImageOps.resized($0.image, height: thumbnailHeight).makeCGImage().map(UIImage.init(cgImage:))
                    }
                    return (frames, thumbnails)
                }.value
                startProcessing(frames: frames, sweepDegrees: nil, thumbnails: thumbnails, preview: nil,
                                subtitle: String(localized: "\(String.frameCount(frames.count)) · imported from Photos"),
                                captureMetadata: nil, motionLog: nil)
            } catch {
                errorMessage = error.localizedDescription
                phase = .ready
                updateCameraActivity()
            }
        }
    }

    // MARK: - Processing

    private func startProcessing(frames captured: [CapturedFrame], sweepDegrees: Double?, thumbnails: [UIImage],
                                 preview: UIImage?, subtitle: String, captureMetadata metadata: CaptureMetadata?, motionLog: CSVTable?) {
        let values = settings.values
        let number = library.nextNumber
        processing.begin(thumbnails: thumbnails, subtitle: subtitle, preview: preview)
        phase = .processing
        updateCameraActivity()

        beginProcessingBackgroundTask()
        let progress = processing
        let handoff = FrameHandoff(captured)
        Task.detached(priority: .userInitiated) { [self] in
            do {
                // Developer mode always keeps frames: they are needed for research.
                let project = try ProjectBuilder.create(frames: handoff.take(), number: number, sweepDegrees: sweepDegrees,
                                                        options: values.stitch, lambda: values.lambda,
                                                        keepFrames: values.keepFrames || values.developerMode) { stage, detail in
                    Task { @MainActor in progress.update(stage, detail) }
                }
                if let metadata {
                    do {
                        try DeveloperExport.writeCaptureData(projectID: project.id, metadata: metadata, motionLog: motionLog)
                    } catch {
                        Self.logger.error("Cannot write capture data: \(error.localizedDescription, privacy: .public)")
                    }
                }
                await MainActor.run { self.didFinish(project) }
            } catch {
                await MainActor.run {
                    self.errorMessage = error.localizedDescription
                    self.phase = .ready
                    self.updateCameraActivity()
                }
            }
            await MainActor.run { self.endProcessingBackgroundTask() }
        }
    }

    /// Stitching may outlast the background time iOS grants. Without an expiration handler the app would
    /// be killed at that point; ending the task lets it be suspended instead, and stitching continues
    /// when the app returns.
    private func beginProcessingBackgroundTask() {
        endProcessingBackgroundTask()
        processingBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Pano processing") { [weak self] in
            self?.endProcessingBackgroundTask()
        }
    }

    /// Called on completion and on expiration; the identifier guards against ending the task twice.
    private func endProcessingBackgroundTask() {
        guard processingBackgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(processingBackgroundTask)
        processingBackgroundTask = .invalid
    }

    private func didFinish(_ project: PanoProject) {
        library.insert(project)
        if settings.values.autoSaveToPhotos {
            saveToPhotos(project.id)
        }
        if settings.values.showInfoAfterProcessing {
            pendingInfoProject = project.id
        }
        processing.finish()
        phase = .ready
        libraryPath = [project.id]
        showLibrary = true
    }

    // MARK: - Photos

    func saveToPhotos(_ projectID: UUID) {
        Task {
            do {
                try await PhotoLibrarySaver.save(fileAt: ProjectStore.resultURL(for: projectID))
                photoSaveOutcome = PhotoSaveOutcome(projectID: projectID, errorText: nil)
            } catch {
                photoSaveOutcome = PhotoSaveOutcome(projectID: projectID, errorText: error.localizedDescription)
            }
        }
    }

    func clearPhotoSaveOutcome() {
        photoSaveOutcome = nil
    }
}
