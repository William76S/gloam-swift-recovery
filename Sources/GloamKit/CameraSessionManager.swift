@preconcurrency import AVFoundation
import CoreImage
import Foundation

public struct CaptureOptions: Equatable, Sendable {
    public var front = false
    public var ultrawide = false
    public var mirror = true
    public var video = false
    public var sound = false
    public var raw = false
    public var highQuality = false
    public var flash = false
    public init() {}
}
public enum CameraEvent {
    case capabilities(wide: Bool, maximum: Double, choices: [Float], actual: Float, silent: Bool)
    case started(raw: Bool, flash: Bool)
    case frame(CGImage)
    case photo(Data, raw: Data?)
    case recording(Bool)
    case movie(URL)
    case problem(String)
    case unavailable(String)
}

/// Session mutations are serialized on control. Filtering has a separate queue and drops late frames.
public final class CameraSessionManager: NSObject, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let control = DispatchQueue(label: "Gloam.Camera", qos: .userInitiated)
    private let frames = DispatchQueue(label: "Gloam.Frames", qos: .userInitiated)
    private let videoFrames = AVCaptureVideoDataOutput()
    private let photos = AVCapturePhotoOutput()
    private let movies = AVCaptureMovieFileOutput()
    private var device: AVCaptureDevice?
    private var selected: CaptureOptions?
    private var recipe = Recipe()
    private var pending: PhotoReceiver?
    private var movieInProgress = false
    private var lastPreviewTime = -Double.infinity
    private let receive: (CameraEvent) -> Void

    public init(receive: @escaping (CameraEvent) -> Void) {
        self.receive = receive
        super.init()
        videoFrames.alwaysDiscardsLateVideoFrames = true
        videoFrames.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        videoFrames.setSampleBufferDelegate(self, queue: frames)
        NotificationCenter.default.addObserver(
            self, selector: #selector(interrupted), name: AVCaptureSession.wasInterruptedNotification,
            object: session)
        NotificationCenter.default.addObserver(
            self, selector: #selector(interruptionEnded), name: AVCaptureSession.interruptionEndedNotification,
            object: session)
    }

    deinit { NotificationCenter.default.removeObserver(self) }
    private func emit(_ event: CameraEvent) { DispatchQueue.main.async { [receive] in receive(event) } }
    @objc private func interrupted() { emit(.unavailable("相机被占用，等待恢复。")) }
    @objc private func interruptionEnded() {
        control.async { [self] in
            guard let chosen = selected, session.isRunning else { return }
            emitReady(chosen)
        }
    }
    public func update(_ recipe: Recipe) { frames.async { [self] in self.recipe = recipe } }
    public func stop() {
        control.async { [self] in
            if movies.isRecording { movies.stopRecording() }
            if session.isRunning { session.stopRunning() }
        }
    }
    public func start(_ options: CaptureOptions) {
        control.async { [self] in
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
                emit(.unavailable(CameraProblem.noPermission.localizedDescription)); return
            }
            guard pending == nil, !movieInProgress else {
                emit(.problem(CameraProblem.busy.localizedDescription)); return
            }
            do {
                if selected != options || device == nil {
                    try configure(options)
                    selected = options
                }
                if !session.isRunning { session.startRunning() }
                guard session.isRunning else { throw CameraProblem.noCamera }
                emitReady(options)
            } catch {
                selected = nil
                emit(.unavailable(error.localizedDescription))
            }
        }
    }
    private func emitReady(_ options: CaptureOptions) {
        #if os(iOS)
            var values: [Float] = []
            var silent = false
            if #available(iOS 18.0, *) { silent = !options.video && photos.isShutterSoundSuppressionSupported }
            #if compiler(>=6.4)
                if #available(iOS 27.0, *), let device, device.deviceType == .builtInWideAngleCamera {
                    values = device.activeFormat.recommendedLensApertureStops.map {
                        Float(truncating: $0 as NSNumber)
                    }
                }
            #endif
            let wide =
                !options.front
                && AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back) != nil
            emit(
                .capabilities(
                    wide: wide,
                    maximum: options.ultrawide ? 6 : min(8, Double(device?.maxAvailableVideoZoomFactor ?? 1)),
                    choices: values, actual: device?.lensAperture ?? 0, silent: silent))
        #endif
        #if os(iOS)
            emit(
                .started(
                    raw: !options.video && !photos.availableRawPhotoPixelFormatTypes.isEmpty,
                    flash: device?.hasFlash == true))
        #else
            emit(.started(raw: false, flash: false))
        #endif
    }

    private func configure(_ o: CaptureOptions) throws {
        #if os(iOS)
            let source = AVCaptureDevice.default(
                (o.ultrawide && !o.front) ? .builtInUltraWideCamera : .builtInWideAngleCamera, for: .video,
                position: o.front ? .front : .back)
        #else
            let source = AVCaptureDevice.default(for: .video)
        #endif
        guard let source else { throw CameraProblem.noCamera }
        let input = try AVCaptureDeviceInput(device: source)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        for output in session.outputs { session.removeOutput(output) }
        for item in session.inputs { session.removeInput(item) }
        guard session.canAddInput(input) else { throw CameraProblem.noCamera }
        session.addInput(input)
        device = source
        let preset: AVCaptureSession.Preset =
            o.video
            ? (o.highQuality && session.canSetSessionPreset(.hd4K3840x2160) ? .hd4K3840x2160 : .hd1920x1080)
            : .photo
        session.sessionPreset = session.canSetSessionPreset(preset) ? preset : .high
        if o.video && o.sound && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
            let mic = AVCaptureDevice.default(for: .audio), let audio = try? AVCaptureDeviceInput(device: mic),
            session.canAddInput(audio)
        {
            session.addInput(audio)
        }
        guard session.canAddOutput(videoFrames) else { throw CameraProblem.noCamera }
        session.addOutput(videoFrames)
        let target: AVCaptureOutput = o.video ? movies : photos
        guard session.canAddOutput(target) else { throw CameraProblem.noCamera }
        session.addOutput(target)
        #if os(iOS)
            if !o.video {
                photos.maxPhotoQualityPrioritization = .quality
                if let dims = source.activeFormat.supportedMaxPhotoDimensions.max(by: {
                    Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height)
                }) {
                    photos.maxPhotoDimensions = dims
                }
            }
        #endif
        for output in [videoFrames as AVCaptureOutput, target] {
            guard let link = output.connection(with: .video) else { continue }
            #if os(iOS)
                if link.isVideoOrientationSupported { link.videoOrientation = .portrait }
            #endif
            if link.isVideoMirroringSupported {
                link.automaticallyAdjustsVideoMirroring = false
                link.isVideoMirrored = o.front && o.mirror
            }
        }
        frames.async { [self] in lastPreviewTime = -Double.infinity }
    }
    private func setDevice(_ body: @escaping (AVCaptureDevice) -> Void) {
        control.async { [self] in
            guard let device else { return }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                body(device)
            } catch { emit(.problem(error.localizedDescription)) }
        }
    }
    public func focus(at point: CGPoint) {
        setDevice { d in
            let location = CGPoint(x: max(0, min(1, point.x)), y: max(0, min(1, point.y)))
            if d.isFocusPointOfInterestSupported && d.isFocusModeSupported(.autoFocus) {
                d.focusPointOfInterest = location; d.focusMode = .autoFocus
            }
            if d.isExposurePointOfInterestSupported && d.isExposureModeSupported(.continuousAutoExposure) {
                d.exposurePointOfInterest = location; d.exposureMode = .continuousAutoExposure
            }
        }
    }
    public func setZoom(_ value: CGFloat) {
        #if os(iOS)
            setDevice { d in
                let adjusted = d.deviceType == .builtInUltraWideCamera ? value * 2 : value
                d.videoZoomFactor = max(d.minAvailableVideoZoomFactor, min(d.maxAvailableVideoZoomFactor, adjusted))
            }
        #endif
    }
    public func aperture(_ value: Float?) {
        #if os(iOS) && compiler(>=6.4)
            if #available(iOS 27.0, *) {
                setDevice { d in
                    let f = value ?? AVCaptureDevice.autoLensAperture
                    let t = AVCaptureDevice.autoExposureDuration
                    let iso = AVCaptureDevice.autoISO
                    guard d.isExposureModeSupported(.custom),
                        d.activeFormat.supportsExposureModeCustom(lensAperture: f, duration: t, iso: iso)
                    else { return }
                    d.setExposureModeCustom(lensAperture: f, duration: t, iso: iso, completionHandler: nil)
                }
            }
        #endif
    }
    public func bias(_ value: Float) {
        #if os(iOS)
            setDevice { d in
                let bias = max(d.minExposureTargetBias, min(d.maxExposureTargetBias, value))
                d.setExposureTargetBias(bias, completionHandler: nil)
            }
        #endif
    }
    public func shutter(raw: Bool, flash: Bool, highQuality: Bool, silent: Bool = false) {
        control.async { [self] in
            guard session.isRunning, selected?.video == false, pending == nil,
                photos.connection(with: .video) != nil
            else {
                emit(.problem(CameraProblem.busy.localizedDescription)); return
            }
            let settings: AVCapturePhotoSettings
            #if os(iOS)
                if raw, let format = photos.availableRawPhotoPixelFormatTypes.first {
                    settings = AVCapturePhotoSettings(
                        rawPixelFormatType: format, processedFormat: [AVVideoCodecKey: AVVideoCodecType.jpeg])
                } else {
                    settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
                }
                if flash, !raw, device?.hasFlash == true, photos.supportedFlashModes.contains(.on) {
                    settings.flashMode = .on
                }
                if #available(iOS 18.0, *), silent, photos.isShutterSoundSuppressionSupported {
                    settings.isShutterSoundSuppressionEnabled = true
                }
                settings.photoQualityPrioritization = raw ? .speed : (highQuality ? .quality : .balanced)
                let format = device?.activeFormat.supportedMaxPhotoDimensions ?? []
                let ordinary = format.filter { Int($0.width) * Int($0.height) <= 13_000_000 }.max {
                    Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height)
                }
                settings.maxPhotoDimensions =
                    highQuality || raw ? photos.maxPhotoDimensions : (ordinary ?? photos.maxPhotoDimensions)
            #else
                settings = AVCapturePhotoSettings()
            #endif
            let receiver = PhotoReceiver { [weak self] result in
                guard let self else { return }
                self.control.async {
                    self.pending = nil
                    switch result {
                    case .success(let data): self.emit(.photo(data.0, raw: data.1))
                    case .failure(let error): self.emit(.problem(error.localizedDescription))
                    }
                }
            }
            pending = receiver
            photos.capturePhoto(with: settings, delegate: receiver)
        }
    }
    public func record() {
        control.async { [self] in
            if movies.isRecording { movies.stopRecording(); return }
            guard !movieInProgress, session.isRunning, selected?.video == true,
                movies.connection(with: .video) != nil
            else { emit(.problem(CameraProblem.busy.localizedDescription)); return }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
            movieInProgress = true
            movies.startRecording(to: url, recordingDelegate: self)
        }
    }
}

extension CameraSessionManager: AVCaptureVideoDataOutputSampleBufferDelegate {
    public func captureOutput(
        _ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        let t = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
        guard t - lastPreviewTime >= 1 / 24.0 || t < lastPreviewTime,
            let pixel = CMSampleBufferGetImageBuffer(buffer)
        else { return }
        lastPreviewTime = t
        autoreleasepool {
            let source = CIImage(cvPixelBuffer: pixel)
            let scale = min(1, 1080 / max(source.extent.width, source.extent.height))
            let input = source.transformed(by: .init(scaleX: scale, y: scale))
            let r = FilmRenderer.shared
            let preview = (try? r.process(input, recipe: recipe, preview: true, time: t)) ?? input
            if let image = try? r.cgImage(preview) { emit(.frame(image)) }
        }
    }
}

extension CameraSessionManager: AVCaptureFileOutputRecordingDelegate {
    public func fileOutput(
        _ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL, from connections: [AVCaptureConnection]
    ) {
        emit(.recording(true))
    }
    public func fileOutput(
        _ output: AVCaptureFileOutput, didFinishRecordingTo fileURL: URL, from connections: [AVCaptureConnection],
        error: Error?
    ) {
        control.async { [self] in
            movieInProgress = false
            if let error, (error as NSError).userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool != true {
                try? FileManager.default.removeItem(at: fileURL)
                emit(.recording(false)); emit(.problem(error.localizedDescription))
            } else {
                emit(.movie(fileURL))
            }
        }
    }
}

private final class PhotoReceiver: NSObject, AVCapturePhotoCaptureDelegate {
    let finish: (Result<(Data, Data?), Error>) -> Void
    private var image: Data?
    private var raw: Data?
    private var failure: Error?
    init(_ finish: @escaping (Result<(Data, Data?), Error>) -> Void) { self.finish = finish; super.init() }
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?)
    {
        if let error { failure = error; return }
        #if os(iOS)
            if photo.isRawPhoto { raw = photo.fileDataRepresentation(); return }
        #endif
        image = photo.fileDataRepresentation()
    }
    func photoOutput(
        _ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: Error?
    ) {
        if let error {
            finish(.failure(error))
        } else if let image {
            finish(.success((image, raw)))
        } else {
            finish(.failure(failure ?? CameraProblem.cannotDecode))
        }
    }
}
