import AVFoundation
import CoreMedia

nonisolated final class CameraController: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {

    typealias GrabHandler = @Sendable (CapturedCameraFrame?) -> Void

    let session = AVCaptureSession()
    /// nil on devices without a camera (e.g. the simulator).
    private let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)

    /// Horizontal field of view used when the format doesn't report one, degrees.
    private static let fallbackFieldOfView: Float = 63

    private let sessionQueue = DispatchQueue(label: "pano.camera.session")
    private let videoQueue = DispatchQueue(label: "pano.camera.video")
    private let videoOutput = AVCaptureVideoDataOutput()
    private let lock = NSLock()
    /// Mutated only on `sessionQueue`.
    private var configured = false
    /// Guarded by `lock`.
    private var pendingGrab: GrabHandler?

    func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .video)
        default:
            return false
        }
    }

    /// Configures the session on first use without starting it. Returns false if the camera is unavailable.
    func prepare(resolution: CaptureResolution) async -> Bool {
        await withCheckedContinuation { continuation in
            sessionQueue.async { [self] in
                if !configured { configured = configure(resolution: resolution) }
                continuation.resume(returning: configured)
            }
        }
    }

    /// Starts or stops the frame stream; stopped while the camera is off-screen to save power and keep
    /// the phone cool. Requests run on one serial queue in call order, so a stop issued after a start
    /// always wins.
    func setRunning(_ running: Bool) {
        if !running { cancelGrab() }
        sessionQueue.async { [self] in
            guard configured, session.isRunning != running else { return }
            if running { session.startRunning() } else { session.stopRunning() }
        }
    }

    func setResolution(_ resolution: CaptureResolution) {
        sessionQueue.async { [self] in
            guard configured else { return }
            session.beginConfiguration()
            if session.canSetSessionPreset(resolution.preset) { session.sessionPreset = resolution.preset }
            session.commitConfiguration()
        }
    }

    /// If anything fails the session is left empty, so a later attempt can configure it again.
    private func configure(resolution: CaptureResolution) -> Bool {
        guard let device, let input = try? AVCaptureDeviceInput(device: device) else { return false }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if session.canSetSessionPreset(resolution.preset) {
            session.sessionPreset = resolution.preset
        }
        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
        guard session.canAddInput(input) else { return false }
        session.addInput(input)
        guard session.canAddOutput(videoOutput) else {
            session.removeInput(input)
            return false
        }
        session.addOutput(videoOutput)
        // Stabilization crops and shifts the frame, which breaks the geometry.
        if let connection = videoOutput.connection(with: .video), connection.isVideoStabilizationSupported {
            connection.preferredVideoStabilizationMode = .off
        }
        return true
    }

    /// Locks exposure, white balance and focus so all panorama frames share the same settings.
    func lockCaptureSettings() {
        configureDevice { device in
            if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
            if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
            if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
        }
    }

    func unlockCaptureSettings() {
        configureDevice { device in
            if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { device.whiteBalanceMode = .continuousAutoWhiteBalance }
            if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
        }
    }

    private func configureDevice(_ change: @escaping @Sendable (AVCaptureDevice) -> Void) {
        sessionQueue.async { [self] in
            guard let device, (try? device.lockForConfiguration()) != nil else { return }
            change(device)
            device.unlockForConfiguration()
        }
    }

    /// Requests the next stream frame. The handler runs on the video queue with the frame, or with nil
    /// if the request was cancelled (`cancelGrab`, `setRunning(false)`) or the frame couldn't be read.
    func grabFrame(_ completion: @escaping GrabHandler) {
        lock.lock()
        let previous = pendingGrab
        pendingGrab = completion
        lock.unlock()
        previous?(nil)
    }

    func cancelGrab() {
        lock.lock()
        let pending = pendingGrab
        pendingGrab = nil
        lock.unlock()
        pending?(nil)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        lock.lock()
        let handler = pendingGrab
        pendingGrab = nil
        lock.unlock()
        guard let handler else { return }
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let image = RGBAImage.fromCameraBuffer(buffer) else {
            handler(nil)
            return
        }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        var info = cameraInfo()
        info["bufferSize"] = "\(width)x\(height)"
        info["presentationTime"] = String(format: "%.4f", CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds)
        handler(CapturedCameraFrame(image: image, focalLength: focalLength(longSide: max(width, height)),
                                    exposureDuration: device?.exposureDuration.seconds, info: info))
    }

    private func cameraInfo() -> [String: String] {
        guard let device else { return [:] }
        let dims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        return [
            "deviceType": device.deviceType.rawValue,
            "formatSize": "\(dims.width)x\(dims.height)",
            "fieldOfView": String(format: "%.3f", device.activeFormat.videoFieldOfView),
            "exposureDuration": String(format: "%.6f", device.exposureDuration.seconds),
            "iso": String(format: "%.1f", device.iso),
            "lensPosition": String(format: "%.4f", device.lensPosition),
            "exposureMode": "\(device.exposureMode.rawValue)",
            "whiteBalanceMode": "\(device.whiteBalanceMode.rawValue)",
        ]
    }

    /// f = (W/2) / tan(FOV/2), pixels; FOV is the format's horizontal field of view (along the long side).
    func focalLength(longSide: Int) -> Float {
        let fovDegrees = device.map { $0.activeFormat.videoFieldOfView } ?? Self.fallbackFieldOfView
        let fov = fovDegrees * .pi / 180
        return Float(longSide) / 2 / tan(fov / 2)
    }
}

nonisolated struct CapturedCameraFrame: Sendable {
    let image: RGBAImage
    let focalLength: Float
    /// Seconds; nil without a camera device.
    let exposureDuration: Double?
    /// Camera parameters for the developer capture log only.
    let info: [String: String]
}

/// Frame size of the capture stream. The sensor delivers landscape frames, which are rotated to portrait.
nonisolated enum CaptureResolution: Sendable {
    case hd720, hd1080

    init(fullHD: Bool) {
        self = fullHD ? .hd1080 : .hd720
    }

    var longSide: Int { self == .hd1080 ? 1920 : 1280 }
    var shortSide: Int { self == .hd1080 ? 1080 : 720 }

    var preset: AVCaptureSession.Preset { self == .hd1080 ? .hd1920x1080 : .hd1280x720 }
}
